import Foundation
import OmniVoiceCore

/// Service Mode (Cloud / Outbound): streams voice through a cloud speech-to-text vendor
/// (Deepgram or OpenAI) and routes LLM cleanup, translation, Voice Edit, Command Mode,
/// and Meeting Co-Pilot through the user's existing AI subscriptions.
extension AppModel {
    var isServiceModeEnabled: Bool {
        preferences.serviceMode.enabled
    }

    var cloudTranscriptionProvider: CloudTranscriptionProvider {
        preferences.serviceMode.transcriptionProvider
    }

    var effectiveDeepgramAPIKey: String {
        let direct = deepgramAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        return (ProcessInfo.processInfo.environment["DEEPGRAM_API_KEY"] ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Where the OpenAI transcription key came from, for the Settings hint.
    enum OpenAITranscriptionKeySource {
        case dedicated
        case textLLMProvider
        case environment
        case none
    }

    /// Dedicated Service Mode key → the OpenAI (API key) AI provider → `OPENAI_API_KEY`.
    /// ChatGPT / Codex subscription OAuth tokens are never used: they don't cover the audio API.
    var openAITranscriptionKeySource: OpenAITranscriptionKeySource {
        if !openAITranscriptionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .dedicated }
        if !preferences.textLLMConfiguration(for: TextLLMProviderKind.openAI).trimmedAPIKey.isEmpty { return .textLLMProvider }
        if !(ProcessInfo.processInfo.environment["OPENAI_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .environment
        }
        return .none
    }

    var effectiveOpenAITranscriptionAPIKey: String {
        switch openAITranscriptionKeySource {
        case .dedicated:
            return openAITranscriptionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        case .textLLMProvider:
            return preferences.textLLMConfiguration(for: TextLLMProviderKind.openAI).trimmedAPIKey
        case .environment:
            return (ProcessInfo.processInfo.environment["OPENAI_API_KEY"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        case .none:
            return ""
        }
    }

    var effectiveCloudTranscriptionAPIKey: String {
        switch cloudTranscriptionProvider {
        case .deepgram: effectiveDeepgramAPIKey
        case .openAI: effectiveOpenAITranscriptionAPIKey
        }
    }

    var isServiceModeReady: Bool {
        preferences.serviceMode.enabled && !effectiveCloudTranscriptionAPIKey.isEmpty
    }

    /// Short label for overlays / history, e.g. "Deepgram" or "OpenAI".
    var cloudTranscriptionShortLabel: String {
        cloudTranscriptionProvider.displayName
    }

    var cloudTranscriptionModelLabel: String {
        let cfg = preferences.serviceMode
        switch cfg.transcriptionProvider {
        case .deepgram:
            return "Deepgram \(cfg.deepgramModel.displayName)"
        case .openAI:
            return cfg.openAILiveStreaming
                ? "OpenAI \(cfg.resolvedOpenAIRealtimeModel) (live)"
                : "OpenAI \(cfg.openAIModel.rawValue)"
        }
    }

    var serviceModeLLMLabel: String {
        switch preferences.serviceMode.llmRoute {
        case .auto:
            return "AI Config (\(resolvedUnifiedAILabel))"
        case .subscriptionAgent(let agentID):
            return "\(agentDisplayName(for: agentID)) CLI"
        case .configuredTextLLM(let provider):
            return preferences.textLLMConfiguration(for: provider).displayName
        }
    }

    var serviceModeStatusSummary: String {
        "\(cloudTranscriptionModelLabel) · \(serviceModeLLMLabel)"
    }

    // MARK: Vendor-neutral transcription entry points

    /// One-shot cloud transcription of a finished clip (dictation fallback, retro-capture,
    /// Command Mode, walkie-talkie). Only call when `isServiceModeReady`.
    func cloudTranscribe(wavData: Data, keyterms: [String] = []) async throws -> String {
        let cfg = preferences.serviceMode
        switch cfg.transcriptionProvider {
        case .deepgram:
            return try await DeepgramClient.transcribe(
                wavData: wavData,
                config: cfg,
                apiKey: effectiveDeepgramAPIKey,
                keyterms: keyterms
            )
        case .openAI:
            return try await OpenAITranscriptionClient.transcribe(
                wavData: wavData,
                config: cfg,
                apiKey: effectiveOpenAITranscriptionAPIKey,
                keyterms: keyterms
            )
        }
    }

    /// A not-yet-started live stream for the selected vendor, or `nil` when the vendor is set
    /// to transcribe once on release (OpenAI with Live Streaming off).
    func makeCloudStreamingSession() -> (any CloudStreamingTranscriber)? {
        let cfg = preferences.serviceMode
        switch cfg.transcriptionProvider {
        case .deepgram:
            return DeepgramStreamingSession(config: cfg, apiKey: effectiveDeepgramAPIKey)
        case .openAI:
            guard cfg.openAILiveStreaming else { return nil }
            return OpenAIRealtimeTranscriptionSession(config: cfg, apiKey: effectiveOpenAITranscriptionAPIKey)
        }
    }

    /// Conversations always stream; OpenAI with Live Streaming off still uses Realtime here
    /// because a meeting can't wait until the end for its transcript.
    func cloudConversationStreamConfig(diarize: Bool) -> ConversationRecorderService.CloudStreamConfig {
        let cfg = preferences.serviceMode
        let deepgramKey = effectiveDeepgramAPIKey
        let openAIKey = effectiveOpenAITranscriptionAPIKey
        return ConversationRecorderService.CloudStreamConfig(
            makeSession: { () -> any CloudStreamingTranscriber in
                switch cfg.transcriptionProvider {
                case .deepgram:
                    return DeepgramStreamingSession(config: cfg, apiKey: deepgramKey)
                case .openAI:
                    return OpenAIRealtimeTranscriptionSession(config: cfg, apiKey: openAIKey)
                }
            },
            diarize: diarize && cfg.transcriptionProvider.supportsCloudDiarization
        )
    }

    /// On-device CoreML ANE Parakeet conversation stream used whenever Service Mode is off,
    /// enabling offline 2-track (Me / Them) meeting transcription with zero Python.
    func localParakeetConversationStreamConfig() -> ConversationRecorderService.CloudStreamConfig? {
        guard EngineSupervisor.shared.isUsingRustBackend || !preferences.asrProvider.requiresPythonLegacyRuntime else {
            return nil
        }
        let terms = preferences.dictionaryTerms
        return ConversationRecorderService.CloudStreamConfig(
            makeSession: { LocalParakeetConversationSession(keyterms: terms) },
            diarize: false
        )
    }

    // MARK: Setters

    func setServiceModeTranscriptionProvider(_ provider: CloudTranscriptionProvider) {
        guard preferences.serviceMode.transcriptionProvider != provider else { return }
        preferences.serviceMode.transcriptionProvider = provider
        _ = persistPreferences()
        if preferences.serviceMode.enabled {
            statusText = isServiceModeReady
                ? "Service Mode voice → \(cloudTranscriptionModelLabel)"
                : "Service Mode on — add \(provider.displayName) API key in Models"
        }
        Task { await refreshStartupChecks() }
    }

    func setServiceModeOpenAIModel(_ model: OpenAITranscriptionModel) {
        guard preferences.serviceMode.openAIModel != model else { return }
        preferences.serviceMode.openAIModel = model
        openAITranscriptionConnectionStatus = nil
        _ = persistPreferences()
    }

    func setServiceModeOpenAILiveStreaming(_ enabled: Bool) {
        guard preferences.serviceMode.openAILiveStreaming != enabled else { return }
        preferences.serviceMode.openAILiveStreaming = enabled
        openAITranscriptionConnectionStatus = nil
        _ = persistPreferences()
    }

    func setOpenAITranscriptionAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard openAITranscriptionAPIKey != trimmed else { return }
        openAITranscriptionAPIKey = trimmed
        openAITranscriptionConnectionStatus = nil
        _ = llmSecretStore.setValue(trimmed, provider: Self.openAITranscriptionSecretProviderID, field: .apiKey)
    }

    func testOpenAITranscriptionConnection() async {
        let key = effectiveOpenAITranscriptionAPIKey
        guard !key.isEmpty else {
            openAITranscriptionConnectionStatus = "Enter an OpenAI API key first."
            return
        }
        isTestingOpenAITranscriptionConnection = true
        openAITranscriptionConnectionStatus = "Testing OpenAI key…"
        defer { isTestingOpenAITranscriptionConnection = false }

        do {
            openAITranscriptionConnectionStatus = try await OpenAITranscriptionClient.testConnection(
                apiKey: key,
                config: preferences.serviceMode
            )
        } catch {
            openAITranscriptionConnectionStatus = error.localizedDescription
        }
    }

    func setServiceModeEnabled(_ enabled: Bool) {
        guard preferences.serviceMode.enabled != enabled else { return }
        preferences.serviceMode.enabled = enabled
        _ = persistPreferences()
        if enabled {
            if preferences.serviceMode.unloadLocalModelsWhenEnabled {
                Task {
                    await MLXLocalCleanupService.shared.unload()
                }
            }
            statusText = isServiceModeReady
                ? "Service Mode on (\(serviceModeStatusSummary))"
                : "Service Mode on — add \(cloudTranscriptionProvider.displayName) API key in Models"
        } else {
            statusText = "Local mode active (\(label(for: preferences.asrProvider)))"
        }
        warmUpConfiguredACPAgents()
        Task { await refreshStartupChecks() }
    }

    func setServiceModeDeepgramModel(_ model: DeepgramModel) {
        guard preferences.serviceMode.deepgramModel != model else { return }
        preferences.serviceMode.deepgramModel = model
        _ = persistPreferences()
    }

    func setServiceModeDeepgramLanguage(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? "multi" : trimmed
        guard preferences.serviceMode.deepgramLanguage != resolved else { return }
        preferences.serviceMode.deepgramLanguage = resolved
        _ = persistPreferences()
    }

    func setServiceModeDeepgramSmartFormat(_ enabled: Bool) {
        guard preferences.serviceMode.deepgramSmartFormat != enabled else { return }
        preferences.serviceMode.deepgramSmartFormat = enabled
        _ = persistPreferences()
    }

    func setServiceModeDeepgramDiarize(_ enabled: Bool) {
        guard preferences.serviceMode.deepgramDiarize != enabled else { return }
        preferences.serviceMode.deepgramDiarize = enabled
        _ = persistPreferences()
        Task { await refreshStartupChecks() }
    }

    func setServiceModeLLMRoute(_ route: ServiceModeLLMRoute) {
        guard preferences.serviceMode.llmRoute != route else { return }
        preferences.serviceMode.llmRoute = route
        _ = persistPreferences()
        if preferences.serviceMode.enabled {
            statusText = "Service Mode LLM → \(serviceModeLLMLabel)"
        }
        warmUpConfiguredACPAgents()
        Task { await refreshStartupChecks() }
    }

    func setServiceModeUnloadLocalModels(_ enabled: Bool) {
        guard preferences.serviceMode.unloadLocalModelsWhenEnabled != enabled else { return }
        preferences.serviceMode.unloadLocalModelsWhenEnabled = enabled
        _ = persistPreferences()
        if enabled && preferences.serviceMode.enabled {
            Task {
                await MLXLocalCleanupService.shared.unload()
            }
        }
    }

    func setDeepgramAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard deepgramAPIKey != trimmed else { return }
        deepgramAPIKey = trimmed
        deepgramConnectionStatus = nil
        _ = llmSecretStore.setValue(trimmed, provider: Self.deepgramSecretProviderID, field: .apiKey)
    }

    func testDeepgramConnection() async {
        let key = effectiveDeepgramAPIKey
        guard !key.isEmpty else {
            deepgramConnectionStatus = "Enter a Deepgram API key first."
            return
        }
        isTestingDeepgramConnection = true
        deepgramConnectionStatus = "Testing Deepgram key…"
        defer { isTestingDeepgramConnection = false }

        do {
            deepgramConnectionStatus = try await DeepgramClient.testConnection(apiKey: key)
        } catch {
            deepgramConnectionStatus = error.localizedDescription
        }
    }

    /// Executes an LLM prompt through the user's configured Service Mode subscription
    /// (OAuth/API Text LLM provider OR installed subscription CLI such as Gemini Antigravity/Claude/Codex).
    func runServiceModeLLM(
        systemPrompt: String,
        userPrompt: String,
        attachments: [AIChatAttachment] = [],
        isCleanup: Bool = false,
        sanitize: Bool = true,
        agentTimeoutSeconds: Double? = nil
    ) async -> String? {
        switch preferences.serviceMode.llmRoute {
        case .configuredTextLLM(let provider):
            let cfg = preferences.textLLMConfiguration(for: provider)
            if let text = await callTextLLMConfiguration(cfg, systemPrompt: systemPrompt, userPrompt: userPrompt, attachments: attachments, sanitize: sanitize) {
                return text
            }
            if let fallbackCfg = configuredConversationTextLLMConfiguration(), fallbackCfg.provider != provider {
                return await callTextLLMConfiguration(fallbackCfg, systemPrompt: systemPrompt, userPrompt: userPrompt, attachments: attachments, sanitize: sanitize)
            }
            return nil

        case .subscriptionAgent(let agentID):
            guard attachments.isEmpty else {
                if let cfg = configuredConversationTextLLMConfiguration() {
                    return await callTextLLMConfiguration(cfg, systemPrompt: systemPrompt, userPrompt: userPrompt, attachments: attachments, sanitize: sanitize)
                }
                return nil
            }
            let registry = AgentRegistry(custom: preferences.customAgents)
            if let descriptor = registry.all.first(where: { $0.id == agentID }) ?? discoveredAgents.first?.descriptor {
                let combinedPrompt = "\(systemPrompt)\n\n\(userPrompt)"
                if descriptor.supportsACP {
                    if isCleanup {
                        // Zero-wait cold start for dictation cleanup: if ACP is warming, skip
                        // editing and return nil immediately so raw/Deepgram text pastes right away.
                        if let output = await ACPAgentPool.shared.promptIfReady(
                            descriptor,
                            prompt: combinedPrompt,
                            purpose: .cleanup,
                            timeoutSeconds: 8.5
                        ) {
                            let formatted = sanitize ? MLXLocalCleanupService.sanitizeOutput(output) : output.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !formatted.isEmpty { return formatted }
                        }
                        return nil
                    }
                    if let output = try? await ACPAgentPool.shared.promptWaitingForWarmup(
                        descriptor,
                        prompt: combinedPrompt,
                        purpose: .interactive,
                        timeoutSeconds: agentTimeoutSeconds
                    ) {
                        let formatted = sanitize ? MLXLocalCleanupService.sanitizeOutput(output) : output.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !formatted.isEmpty { return formatted }
                    }
                }
                if let output = try? await meetingAgentRunner.run(
                    descriptor,
                    prompt: combinedPrompt,
                    timeoutSeconds: agentTimeoutSeconds,
                    onChunk: { _ in }
                ) {
                    let formatted = sanitize ? MLXLocalCleanupService.sanitizeOutput(output) : output.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !formatted.isEmpty { return formatted }
                }
            }
            return nil

        case .auto:
            let route = resolvedUnifiedAIRoute()
            if isCleanup, case .agent(let agentID) = route {
                let registry = AgentRegistry(custom: preferences.customAgents)
                if let descriptor = registry.all.first(where: { $0.id == agentID }) ?? discoveredAgents.first?.descriptor,
                   descriptor.supportsACP {
                    let combinedPrompt = "\(systemPrompt)\n\n\(userPrompt)"
                    if let output = await ACPAgentPool.shared.promptIfReady(
                        descriptor,
                        prompt: combinedPrompt,
                        purpose: .cleanup,
                        timeoutSeconds: 8.5
                    ) {
                        let formatted = sanitize ? MLXLocalCleanupService.sanitizeOutput(output) : output.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !formatted.isEmpty { return formatted }
                    }
                    return nil
                }
            }
            if let text = await runUnifiedAIPrompt(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt,
                attachments: attachments,
                routeOverride: route,
                agentTimeoutSeconds: agentTimeoutSeconds,
                sanitize: sanitize
            ) {
                return text
            }
            if route != .auto,
               let cfg = configuredConversationTextLLMConfiguration(),
               let text = await callTextLLMConfiguration(cfg, systemPrompt: systemPrompt, userPrompt: userPrompt, attachments: attachments, sanitize: sanitize) {
                return text
            }
            return nil
        }
    }

    private func callTextLLMConfiguration(
        _ configuration: TextLLMProviderConfiguration,
        systemPrompt: String,
        userPrompt: String,
        attachments: [AIChatAttachment],
        sanitize: Bool = true
    ) async -> String? {
        guard configuration.isConfigured else { return nil }
        do {
            let result = try await engineClient.aiChat(
                AIChatRequest(
                    provider: configuration.provider.rawValue,
                    baseURL: configuration.resolvedBaseURL,
                    model: configuration.trimmedModel,
                    apiKey: configuration.trimmedAPIKey,
                    transport: configuration.transport,
                    oauthAccessToken: configuration.trimmedOAuthAccessToken,
                    headers: configuration.resolvedHeaders,
                    messages: [
                        AIChatMessage(role: .system, content: systemPrompt),
                        AIChatMessage(role: .user, content: userPrompt),
                    ],
                    attachments: attachments,
                    webSearchEnabled: false
                )
            )
            let cleaned = sanitize
                ? MLXLocalCleanupService.sanitizeOutput(result.text)
                : result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        } catch {
            return nil
        }
    }
}
