import AppKit
import OmniVoiceCore

/// Routes "ask <keyword> …" (and follow-ups / actions while the bubble is open) to the
/// keyword's bound provider — a local agent CLI or an engine text-LLM provider —
/// streaming/showing the answer in the Ask bubble. Conversation context is
/// OmniCadence-managed: each turn re-sends thread history as a one-shot prompt (no ACP).
@MainActor
final class AskController {
    private let bubble = AskBubbleWindow()
    private let runner: AgentRunning = AgentRunner()
    private let insertion: TextInsertionService
    private let engineClient: EngineClient
    private var preferences = OmniVoicePreferences.defaults
    private var bindings: [AskKeywordBinding] = OmniVoicePreferences.defaultAskKeywordBindings
    private var registry = AgentRegistry(custom: [])
    private var history: [AskTurn] = []
    private var activeTarget: AskTarget?
    private var activeSessionIsEmber = false
    private var activeSessionUsesOmniRouter = false
    private var capturedTarget: TextInsertionService.Target?
    private var lastAnswer = ""
    private var runToken = 0

    /// Fires when the bubble opens (true) or closes (false). AppDelegate uses this to
    /// register/unregister the global Insert/Copy/Dismiss hotkeys only while it's up.
    var onBubbleVisibilityChanged: ((Bool) -> Void)?

    /// Supplies the Keychain/env Ember API token when Ask AI delegates to Ember.
    var emberAPITokenProvider: (() -> String)?

    /// Entitlement gate for Ask AI. When set and returning false, a new ask/follow-up is
    /// blocked and `onAskAIPaywall` is invoked instead. Nil means "not wired yet" (allow).
    var isEntitledToAskAI: (() -> Bool)?
    var onAskAIPaywall: (() -> Void)?

    private(set) var bubbleOpen = false {
        didSet {
            if oldValue != bubbleOpen { onBubbleVisibilityChanged?(bubbleOpen) }
        }
    }

    init(insertion: TextInsertionService, engineClient: EngineClient) {
        self.insertion = insertion
        self.engineClient = engineClient
        bubble.onInsert = { [weak self] in self?.insertAnswer() }
        bubble.onCopy = { [weak self] in self?.copyAnswer() }
        bubble.onDismiss = { [weak self] in self?.dismiss() }
    }

    func updateConfiguration(_ prefs: OmniVoicePreferences) {
        preferences = prefs
        bindings = prefs.askKeywordBindings
        registry = AgentRegistry(custom: prefs.customAgents)
    }

    /// Returns true if the transcript was consumed (caller must NOT type it).
    func handle(transcript: String, captureTarget: TextInsertionService.Target?) -> Bool {
        var keywords = bindings.map(\.keyword)
        if !keywords.contains(where: { $0.lowercased() == "ember" }) {
            keywords.append("ember")
        }
        switch AskAICommandParser.parse(transcript, knownKeywords: keywords, bubbleOpen: bubbleOpen) {
        case .ask(let keyword, let question):
            if let isEntitledToAskAI, !isEntitledToAskAI() {
                onAskAIPaywall?()
                return true // consumed: don't type the "ask …" transcript
            }
            let normalizedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            // Explicit "ask ember …" always delegates to Ember.
            if normalizedKeyword == "ember" {
                history = []
                activeTarget = nil
                activeSessionIsEmber = true
                capturedTarget = captureTarget
                askEmber(question: question)
                return true
            }

            if normalizedKeyword == "ai" {
                // Optional Ember delegation: when the user turned on Ember for Ask AI,
                // Ember owns "ask ai …" while Command Mode / Computer Use stays native to OmniCadence.
                if preferences.emberDelegation.enabled {
                    history = []
                    activeTarget = nil
                    activeSessionIsEmber = true
                    capturedTarget = captureTarget
                    askEmber(question: question)
                    return true
                }
                activeSessionIsEmber = false
                if shouldUseOmniSmartRouter {
                    let fallbackTarget = resolvedHeavyFallbackTarget(forKeyword: keyword)
                    history = []
                    activeTarget = fallbackTarget
                    activeSessionUsesOmniRouter = true
                    capturedTarget = captureTarget
                    askWithOmniSmartRouter(question: question, fallbackTarget: fallbackTarget)
                    return true
                }
                activeSessionUsesOmniRouter = false
                switch preferences.defaultAIRoute {
                case .localMLX:
                    history = []
                    activeTarget = nil
                    capturedTarget = captureTarget
                    askLocalMLX(question: question)
                    return true
                case .agent(let agentID):
                    let target = AskTarget(kind: .agent, id: agentID)
                    history = []
                    activeTarget = target
                    capturedTarget = captureTarget
                    ask(target: target, question: question)
                    return true
                case .textLLM(let provider):
                    let target = AskTarget(kind: .textLLM, id: provider.rawValue)
                    history = []
                    activeTarget = target
                    capturedTarget = captureTarget
                    ask(target: target, question: question)
                    return true
                case .auto:
                    break
                }
            }
            guard let target = AskKeywordResolver.resolve(keyword, in: bindings) else { return false }
            history = []
            activeTarget = target
            activeSessionIsEmber = false
            capturedTarget = captureTarget
            ask(target: target, question: question)
            return true
        case .followUp(let question):
            if let isEntitledToAskAI, !isEntitledToAskAI() {
                onAskAIPaywall?()
                return true
            }
            if activeSessionIsEmber {
                askEmber(question: question)
                return true
            }
            if activeSessionUsesOmniRouter {
                askWithOmniSmartRouter(question: question, fallbackTarget: activeTarget)
                return true
            }
            if let target = activeTarget {
                ask(target: target, question: question)
                return true
            }
            if preferences.defaultAIRoute == .localMLX {
                askLocalMLX(question: question)
                return true
            }
            return false
        case .action(.insert): insertAnswer(); return true
        case .action(.copy): copyAnswer(); return true
        case .action(.dismiss): dismiss(); return true
        case .none:
            return false
        }
    }

    // Entry points for the global Insert/Copy/Dismiss hotkeys (no-op unless the bubble is up).
    func bubbleInsert() { guard bubbleOpen else { return }; insertAnswer() }
    func bubbleCopy() { guard bubbleOpen else { return }; copyAnswer() }
    func bubbleDismiss() { guard bubbleOpen else { return }; dismiss() }

    private var shouldUseOmniSmartRouter: Bool {
        preferences.nextGenVoice.omniSmartRouterEnabled
            && (preferences.asrProvider.isLfm3OmniFamily || preferences.defaultAIRoute == .auto)
    }

    private func resolvedHeavyFallbackTarget(forKeyword keyword: String) -> AskTarget? {
        switch preferences.defaultAIRoute {
        case .localMLX:
            return nil
        case .agent(let agentID):
            return AskTarget(kind: .agent, id: agentID)
        case .textLLM(let provider):
            return AskTarget(kind: .textLLM, id: provider.rawValue)
        case .auto:
            if let resolved = AskKeywordResolver.resolve(keyword, in: bindings) {
                return resolved
            }
            if let firstAgent = registry.all.first {
                return AskTarget(kind: .agent, id: firstAgent.id)
            }
            return nil
        }
    }

    private func askWithOmniSmartRouter(question: String, fallbackTarget: AskTarget?) {
        bubbleOpen = true
        lastAnswer = ""
        OmniVoiceSpeaker.shared.stopSpeaking()
        bubble.show(question: question, agentName: "LFM3 Smart Router")

        let enrichedQuestion = questionWithClipboardContextIfRelevant(question)
        let hasActiveContext = enrichedQuestion != question
        history.append(AskTurn(role: .user, text: enrichedQuestion))
        runToken += 1
        let token = runToken
        let speakReply = preferences.nextGenVoice.omniSpeakSimpleRepliesEnabled
        let vocab = preferences.dictionaryTerms
        let rawQuestion = question

        Task { @MainActor [weak self] in
            guard let self else { return }
            let startedAt = Date()
            let graph = self.preferences.nextGenVoice.modularSystemGraph
            let status = try? await self.engineClient.omniStatus()
            guard self.runToken == token else { return }
            if let status {
                DataPathMonitor.shared.syncStatus(status, memoryCount: DataPathMonitor.shared.memoryCount)
            }

            let imageBase64: String?
            if status?.installed == true, status?.visionCapable == true {
                imageBase64 = await self.resolveOptionalVisualContextBase64(for: rawQuestion)
            } else {
                imageBase64 = nil
            }
            guard self.runToken == token else { return }
            if imageBase64 != nil {
                DataPathMonitor.shared.recordVision(attached: true, detail: "Visual frame sent to LFM3-Omni vision_encoder_q8")
            } else {
                DataPathMonitor.shared.recordVision(attached: false, detail: "No screenshot needed for text/voice query")
            }

            let graphPlan = ModularGraphEvaluator.evaluate(
                text: enrichedQuestion,
                hasImage: imageBase64 != nil,
                graph: graph
            )

            // Handle explicit Logic Router -> Translator branch in Ask AI
            if graphPlan.action == .translate,
               !graphPlan.payloadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let targetLang = graphPlan.targetLanguage ?? "Spanish"
                let langCode = DataPathMonitor.isoLanguageCode(for: targetLang)
                var translated: String?
                let customTransPath = self.preferences.customTranslationModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
                if let result = try? await self.engineClient.translate(
                    TranslationRequest(
                        text: graphPlan.payloadText,
                        provider: self.preferences.translationProvider,
                        sourceLanguage: self.preferences.translationSourceLanguage,
                        targetLanguage: langCode,
                        context: [graphPlan.payloadText],
                        modelPath: customTransPath
                    )
                ) {
                    let cleaned = TextInsertionEdit.sanitizedInsertionText(result.text)
                    if !cleaned.isEmpty { translated = cleaned }
                }
                if translated == nil, status?.installed == true,
                   let omni = try? await self.engineClient.omniRoute(
                       OmniRouteRequest(
                           text: "Translate the following text to \(targetLang). Output ONLY the translation: \(graphPlan.payloadText)",
                           vocabulary: vocab,
                           speak: graphPlan.sendToMouth || speakReply,
                           hasActiveContext: false,
                           recallMemories: false
                       )
                   ) {
                    let cleaned = TextInsertionEdit.sanitizedInsertionText(omni.text)
                    if !cleaned.isEmpty { translated = cleaned }
                }
                if translated == nil {
                    translated = try? await MLXLocalCleanupService.shared.translate(
                        text: graphPlan.payloadText,
                        targetLanguage: targetLang,
                        providerID: self.preferences.llmCleanupLocalModelID
                    )
                }
                guard self.runToken == token else { return }
                if let translated, !translated.isEmpty {
                    let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
                    DataPathMonitor.shared.recordGraphPlan(graphPlan, outputText: translated, latencyMs: elapsed)
                    let text = TextInsertionEdit.sanitizedInsertionText(translated)
                    self.bubble.setStreaming(false)
                    self.bubble.appendAnswer(text)
                    self.lastAnswer = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.history.append(AskTurn(role: .assistant, text: self.lastAnswer))
                    if graphPlan.sendToMouth || speakReply {
                        OmniVoiceSpeaker.shared.speak(
                            self.lastAnswer,
                            engineClient: self.engineClient,
                            preferLfm3: status?.installed == true,
                            language: langCode
                        )
                    }
                    return
                }
            }

            // Handle explicit Logic Router -> Save Memory branch in Ask AI
            if graphPlan.action == .saveMemory,
               !graphPlan.payloadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let fact = graphPlan.payloadText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let saved = try? await self.engineClient.saveOmniMemory(
                    category: "fact",
                    content: fact,
                    tags: ["ask"],
                    source: "user",
                    importance: 4
                ) {
                    guard self.runToken == token else { return }
                    let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
                    let confirmation = "Remembered: \(saved.content)"
                    DataPathMonitor.shared.recordGraphPlan(graphPlan, outputText: confirmation, latencyMs: elapsed)
                    self.bubble.setStreaming(false)
                    self.bubble.appendAnswer(confirmation)
                    self.lastAnswer = confirmation
                    self.history.append(AskTurn(role: .assistant, text: confirmation))
                    if graphPlan.sendToMouth || speakReply {
                        OmniVoiceSpeaker.shared.speak(
                            "Got it, I'll remember \(saved.content).",
                            engineClient: self.engineClient,
                            preferLfm3: status?.installed == true
                        )
                    }
                    return
                }
            }

            let routeAndAnswer: OmniRouteResult?
            if status?.installed == true, !(graphPlan.action == .tier2Escalate && graphPlan.matchedRuleName != nil) {
                routeAndAnswer = try? await self.engineClient.omniRoute(
                    OmniRouteRequest(
                        imageBase64: imageBase64,
                        text: enrichedQuestion,
                        vocabulary: vocab,
                        speak: graphPlan.sendToMouth || speakReply,
                        hasActiveContext: hasActiveContext || imageBase64 != nil,
                        recallMemories: graphPlan.useMemories
                    )
                )
            } else {
                routeAndAnswer = nil
            }
            guard self.runToken == token else { return }

            if let routed = routeAndAnswer {
                DataPathMonitor.shared.recordRouterOutcome(routed)
                DataPathMonitor.shared.recordGraphPlan(graphPlan, outputText: routed.text, latencyMs: routed.latencyMs)
            } else {
                DataPathMonitor.shared.recordGraphPlan(graphPlan)
            }

            if let routed = routeAndAnswer,
               routed.decision == "answered_locally" || routed.decision == "tool_call" {
                let answer = routed.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !answer.isEmpty {
                    let text = TextInsertionEdit.sanitizedInsertionText(answer)
                    self.bubble.setStreaming(false)
                    self.bubble.appendAnswer(text)
                    self.lastAnswer = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.history.append(AskTurn(role: .assistant, text: self.lastAnswer))
                    if let wavBase64 = routed.wavBase64,
                       let wavData = Data(base64Encoded: wavBase64) {
                        OmniVoiceSpeaker.shared.playWavData(wavData)
                    }
                    return
                }
            }

            // Escalate complex queries to the configured frontier agent / LLM / local MLX,
            // carrying forward any long-term memories recalled by Tier 1.
            var escalatedQuestion = question
            if let recalled = routeAndAnswer?.recalledMemories, !recalled.isEmpty {
                let memLines = recalled
                    .map { "- [\($0.category)] \($0.content)" }
                    .joined(separator: "\n")
                escalatedQuestion += "\n\nRelevant saved memories:\n\(memLines)"
            }
            if !self.history.isEmpty {
                self.history.removeLast()
            }
            self.activeSessionUsesOmniRouter = false
            let resolvedFallback: AskTarget? = {
                if let agentID = graphPlan.tier2AgentOverride, !agentID.isEmpty {
                    return AskTarget(kind: .agent, id: agentID)
                }
                return fallbackTarget
            }()
            self.activeTarget = resolvedFallback
            if let resolvedFallback {
                self.ask(target: resolvedFallback, question: escalatedQuestion)
            } else {
                self.askLocalMLX(question: escalatedQuestion)
            }
        }
    }

    private func resolveOptionalVisualContextBase64(for question: String) async -> String? {
        if let pasted = clipboardImagePNGBase64() {
            return pasted
        }
        let lower = question.lowercased()
        let visualCues = [
            "on my screen", "on screen", "my screen", "screenshot",
            "look at this", "what am i looking at", "this error dialog", "this window",
        ]
        guard visualCues.contains(where: { lower.contains($0) }) else {
            return nil
        }
        guard let snapshot = await MeetingScreenCaptureHelper.captureActiveDisplaySnapshot() else {
            return nil
        }
        return extractBase64(fromDataURL: snapshot.attachment.dataURL)
    }

    private func clipboardImagePNGBase64() -> String? {
        let pb = NSPasteboard.general
        if let png = pb.data(forType: .png), !png.isEmpty {
            return png.base64EncodedString()
        }
        if let tiff = pb.data(forType: .tiff),
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            return png.base64EncodedString()
        }
        return nil
    }

    private func extractBase64(fromDataURL dataURL: String) -> String? {
        guard let range = dataURL.range(of: "base64,") else { return nil }
        let b64 = String(dataURL[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return b64.isEmpty ? nil : b64
    }

    private func ask(target: AskTarget, question: String) {
        switch target.kind {
        case .agent:
            guard let agent = registry.all.first(where: { $0.id == target.id }) else {
                bubbleOpen = true
                bubble.show(question: question, agentName: "Agent")
                bubble.showError("Agent \"\(target.id)\" is no longer configured.")
                return
            }
            askAgent(agent, question: question)
        case .textLLM:
            askTextLLM(providerID: target.id, question: question)
        }
    }

    private func askAgent(_ agent: AgentDescriptor, question: String) {
        bubbleOpen = true
        lastAnswer = ""
        bubble.show(question: question, agentName: agent.displayName)

        let enrichedQuestion = questionWithClipboardContextIfRelevant(question)
        let prompt = AskPromptBuilder.build(history: history, question: enrichedQuestion)
        history.append(AskTurn(role: .user, text: enrichedQuestion))

        runToken += 1
        let token = runToken
        Task { @MainActor [weak self] in
            guard let self else { return }
            let onChunk: @Sendable (String) -> Void = { [weak self] chunk in
                Task { @MainActor in
                    guard let self, self.runToken == token else { return }
                    self.bubble.appendAnswer(chunk)
                }
            }
            do {
                let output: String
                if agent.supportsACP {
                    do {
                        output = try await ACPAgentPool.shared.promptWaitingForWarmup(
                            agent,
                            prompt: prompt,
                            purpose: .interactive,
                            onChunk: onChunk
                        )
                    } catch {
                        guard self.runToken == token else { return }
                        output = try await self.runner.run(agent, prompt: prompt, onChunk: onChunk)
                    }
                } else {
                    output = try await self.runner.run(agent, prompt: prompt, onChunk: onChunk)
                }
                guard self.runToken == token else { return }
                self.bubble.setStreaming(false)
                self.lastAnswer = output.trimmingCharacters(in: .whitespacesAndNewlines)
                self.history.append(AskTurn(role: .assistant, text: self.lastAnswer))
                DataPathMonitor.shared.recordTier2Completion(targetLabel: agent.displayName, previewText: self.lastAnswer, latencyMs: nil)
            } catch AgentRunError.notFound {
                guard self.runToken == token else { return }
                self.bubble.showError("\(agent.displayName) CLI not found. Set its path in Settings → AI.")
            } catch AgentRunError.failed(let message) {
                guard self.runToken == token else { return }
                self.bubble.showError("Couldn't reach \(agent.displayName). Run `\(agent.binaryName)` once in a terminal to sign in.\n\(message)")
            } catch {
                guard self.runToken == token else { return }
                self.bubble.showError("\(error)")
            }
        }
    }

    private func askTextLLM(providerID: String, question: String) {
        guard let kind = TextLLMProviderKind(rawValue: providerID) else { return }
        let config = preferences.textLLMConfiguration(for: kind)
        bubbleOpen = true
        lastAnswer = ""
        bubble.show(question: question, agentName: kind.displayName)
        guard config.isConfigured else {
            bubble.showError("Configure \(kind.displayName) in Settings → AI.")
            return
        }
        let enrichedQuestion = questionWithClipboardContextIfRelevant(question)
        let prompt = AskPromptBuilder.build(history: history, question: enrichedQuestion)
        history.append(AskTurn(role: .user, text: enrichedQuestion))
        runToken += 1
        let token = runToken
        Task { @MainActor in
            do {
                let result = try await engineClient.aiHandoff(AIHandoffRequest(
                    prompt: prompt,
                    provider: config.provider.rawValue,
                    baseURL: config.resolvedBaseURL,
                    model: config.trimmedModel,
                    apiKey: config.trimmedAPIKey,
                    transport: config.transport,
                    oauthAccessToken: config.trimmedOAuthAccessToken,
                    headers: config.resolvedHeaders,
                    context: ""))
                guard runToken == token else { return }
                let text = TextInsertionEdit.sanitizedInsertionText(result.text)
                bubble.setStreaming(false)
                bubble.appendAnswer(text)
                lastAnswer = text.trimmingCharacters(in: .whitespacesAndNewlines)
                history.append(AskTurn(role: .assistant, text: lastAnswer))
                DataPathMonitor.shared.recordTier2Completion(targetLabel: kind.displayName, previewText: lastAnswer, latencyMs: nil)
            } catch {
                guard runToken == token else { return }
                bubble.showError("\(kind.displayName) failed: \(error.localizedDescription)")
            }
        }
    }

    private func askEmber(question: String) {
        let config = preferences.emberDelegation
        let localEmberAvailable = EmberClient.detectLocalInstallations().isLocalEmberEngineAvailable
        bubbleOpen = true
        lastAnswer = ""
        bubble.show(question: question, agentName: "Ember")

        guard config.isConfigured || localEmberAvailable else {
            bubble.showError("Install Ember.app or configure Ember in Settings → AI → Ember Integration.")
            return
        }

        let enrichedQuestion = questionWithClipboardContextIfRelevant(question)
        history.append(AskTurn(role: .user, text: enrichedQuestion))
        runToken += 1
        let token = runToken
        let apiToken = emberAPITokenProvider?() ?? ""

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let reply = try await EmberClient.sendMessage(
                    prompt: enrichedQuestion,
                    config: config,
                    apiToken: apiToken
                )
                guard self.runToken == token else { return }
                let text = TextInsertionEdit.sanitizedInsertionText(reply)
                self.bubble.setStreaming(false)
                self.bubble.appendAnswer(text)
                self.lastAnswer = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.history.append(AskTurn(role: .assistant, text: self.lastAnswer))
            } catch {
                guard self.runToken == token else { return }
                self.bubble.showError(error.localizedDescription)
            }
        }
    }

    private func askLocalMLX(question: String) {
        let modelName = CleanupModelRecommendation(providerID: preferences.llmCleanupLocalModelID).displayName
        bubbleOpen = true
        lastAnswer = ""
        bubble.show(question: question, agentName: "Local MLX (\(modelName))")

        let enrichedQuestion = questionWithClipboardContextIfRelevant(question)
        let prompt = AskPromptBuilder.build(history: history, question: enrichedQuestion)
        history.append(AskTurn(role: .user, text: enrichedQuestion))
        runToken += 1
        let token = runToken
        let providerID = preferences.llmCleanupLocalModelID
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let output = try await MLXLocalCleanupService.shared.generateRaw(
                    instructions: AskPromptBuilder.agenticSystemPrompt,
                    prompt: prompt,
                    maxTokens: 768,
                    providerID: providerID
                )
                guard self.runToken == token else { return }
                let text = TextInsertionEdit.sanitizedInsertionText(output)
                self.bubble.setStreaming(false)
                self.bubble.appendAnswer(text)
                self.lastAnswer = text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.history.append(AskTurn(role: .assistant, text: self.lastAnswer))
            } catch {
                guard self.runToken == token else { return }
                self.bubble.showError("Local MLX failed: \(error.localizedDescription)")
            }
        }
    }

    private func insertAnswer() {
        guard !lastAnswer.isEmpty else { return }
        copyAnswer()
        let text = lastAnswer
        let target = capturedTarget
        Task { @MainActor in
            do {
                try await insertion.insert(text, target: target)
                bubble.markInserted()
            } catch {
                // copyAnswer() already put it on the clipboard — tell the user to paste it
                // rather than claiming "Inserted" when the insert actually failed.
                bubble.markInsertFailed()
            }
        }
    }

    private func copyAnswer() {
        guard !lastAnswer.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastAnswer, forType: .string)
    }

    private func dismiss() {
        bubbleOpen = false
        runToken += 1   // cancel any in-flight run
        activeSessionUsesOmniRouter = false
        OmniVoiceSpeaker.shared.stopSpeaking()
        capturedTarget = nil
        history.removeAll()
        bubble.hide()
    }

    private func questionWithClipboardContextIfRelevant(_ question: String) -> String {
        guard preferences.clipboardAskContextEnabled else { return question }
        let lower = question.lowercased()
        let contextCues = [
            "this", "clipboard", "copied", "paste", "error", "crash", "stack trace",
            "log", "code", "above", "summarize", "explain", "fix", "review", "translate",
        ]
        guard contextCues.contains(where: { lower.contains($0) }) else {
            return question
        }
        guard let clipboard = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !clipboard.isEmpty else {
            return question
        }
        let clipped = clipboard.count > 4_000 ? String(clipboard.prefix(4_000)) + "\n…[truncated]" : clipboard
        return "\(question)\n\nClipboard context:\n\(clipped)"
    }
}
