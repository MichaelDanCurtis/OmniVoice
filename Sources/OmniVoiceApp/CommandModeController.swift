import AppKit
import Foundation
import OmniVoiceCore

/// Coordinates Voice Command Mode using OmniCadence's built-in in-process macOS
/// Computer-Use Driver (`NativeComputerUseDriver`: Accessibility tree + AXPress +
/// CGEvent mouse/keyboard/scroll + NSWorkspace) with **hands-free open-mic VAD
/// listening** so you never have to touch the keyboard while in Command Mode.
@MainActor
final class CommandModeController {
    private let nativeDriver = NativeComputerUseDriver()
    private let overlay = CommandModeOverlayWindow()
    private let targetHighlight = CommandTargetHighlightWindow()
    private let audioCapture = AudioCaptureService()
    private weak var attachedModel: AppModel?

    private(set) var isActive = false
    private var isMicMuted = false
    private var isMicCapturing = false
    private var isExecutingCommand = false

    // VAD state for hands-free open-mic utterance segmentation
    private var speechStartedAt: TimeInterval?
    private var lastVoiceAt: TimeInterval?
    private var ambientNoiseFloor: Float = 0.004
    private var vadMonitorTask: Task<Void, Never>?
    private var activeUtteranceTask: Task<Void, Never>?
    private var lastLevelUIUpdate: TimeInterval = 0
    private var speculativeCheckAttemptedForUtterance = false

    /// Provided by AppDelegate to transcribe a finished open-mic WAV utterance using
    /// the user's active ASR provider (Deepgram, Parakeet CoreML ANE, or Engine ASR).
    var onTranscribeAudio: ((Data) async throws -> String)?
    /// Optional ultra-fast on-device 16 kHz float partial decoder (e.g., CoreML Parakeet ANE)
    /// used by adaptive Command Mode endpointing to early-commit reversible fast-path commands
    /// at ~0.30s silence instead of waiting the full 0.80s VAD tail.
    var onSpeculativePartialAudio: (([Float]) async throws -> String)?
    /// Notifies AppModel/UI when Command Mode activates or exits.
    var onActiveStateChanged: ((Bool) -> Void)?

    func attach(model: AppModel) {
        attachedModel = model
        nativeDriver.onVisualTarget = { [weak self, weak model] rect, label in
            guard let self, let model else { return }
            self.targetHighlight.flash(axRect: rect, label: label, theme: model.activeTheme)
        }
        nativeDriver.onRunVoiceFlow = { [weak model] flowName, input in
            guard let model else { return "Model unavailable" }
            let lower = flowName.lowercased()
            guard let macro = model.preferences.nextGenVoice.voiceActionMacros.first(where: {
                $0.enabled && ($0.name.lowercased() == lower || $0.name.lowercased().contains(lower))
            }) else {
                return "No matching Voice Flow named \"\(flowName)\""
            }
            let insertion = TextInsertionService()
            let target = insertion.captureTarget()
            let executor = VoiceMacroExecutor()
            let outcome = await executor.execute(
                MatchedVoiceMacro(macro: macro, trailingInput: input.isEmpty ? nil : input),
                target: target,
                insertionService: insertion,
                model: model,
                onProgress: { _ in }
            )
            return outcome.summary
        }
        overlay.onReconnectMCP = { [weak self, weak model] in
            guard let self, let model else { return }
            self.refreshDriverStatus(model: model)
        }
        overlay.onToggleMute = { [weak self] in
            self?.toggleMute()
        }
        overlay.onCycleCorner = { [weak self, weak model] in
            guard let self, let model else { return }
            model.cycleCommandModeCorner()
            self.overlay.updateCorner(
                model.preferences.commandModeCorner,
                theme: model.activeTheme,
                appearanceMode: model.preferences.appearanceMode
            )
        }
        overlay.onExitCommandMode = { [weak self, weak model] in
            guard let self, let model else { return }
            self.exit(model: model)
        }
        overlay.onOpenCuaDocs = {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    func updateTheme(model: AppModel) {
        guard isActive else { return }
        overlay.updateCorner(
            model.preferences.commandModeCorner,
            theme: model.activeTheme,
            appearanceMode: model.preferences.appearanceMode
        )
    }

    func enter(model: AppModel, initialCommand: String? = nil) async {
        attachedModel = model
        isActive = true
        isMicMuted = false
        onActiveStateChanged?(true)
        model.statusText = "Command Mode active (hands-free mic open)"
        overlay.show(
            corner: model.preferences.commandModeCorner,
            theme: model.activeTheme,
            appearanceMode: model.preferences.appearanceMode
        )
        refreshDriverStatus(model: model)
        if let initialCommand, !initialCommand.isEmpty {
            await execute(spokenCommand: initialCommand, model: model)
        }
        if isActive && !isMicMuted {
            startHandsFreeListening(model: model)
        }
    }

    func exit(model: AppModel) {
        activeUtteranceTask?.cancel()
        activeUtteranceTask = nil
        stopHandsFreeListening()
        isActive = false
        isMicMuted = false
        onActiveStateChanged?(false)
        overlay.hide()
        model.statusText = "Exited Command Mode"
    }

    func shutdown() {
        activeUtteranceTask?.cancel()
        activeUtteranceTask = nil
        stopHandsFreeListening()
        isActive = false
        onActiveStateChanged?(false)
        overlay.hide()
    }

    /// Temporarily pauses open-mic capture if the user presses the PTT hotkey manually.
    func pauseOpenMicForManualDictation() {
        guard isActive else { return }
        activeUtteranceTask?.cancel()
        activeUtteranceTask = nil
        stopHandsFreeListening()
    }

    func resumeOpenMicIfActive() {
        guard isActive, !isMicMuted, !isExecutingCommand, !isMicCapturing, let model = attachedModel else { return }
        startHandsFreeListening(model: model)
    }

    private func toggleMute() {
        isMicMuted.toggle()
        if isMicMuted {
            stopHandsFreeListening()
            overlay.updateMicState(isOpen: false, isMuted: true, isHearingSpeech: false, level: 0)
        } else if isActive, let model = attachedModel {
            startHandsFreeListening(model: model)
        }
    }

    // MARK: - Hands-Free Open-Mic VAD

    private func startHandsFreeListening(model: AppModel) {
        stopHandsFreeListening()
        guard isActive, !isMicMuted, !isExecutingCommand else { return }

        speechStartedAt = nil
        lastVoiceAt = nil
        speculativeCheckAttemptedForUtterance = false
        ambientNoiseFloor = model.activeMicVoiceProfile?.ambientNoiseRMS ?? 0.004

        audioCapture.onLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                self?.handleMicLevel(level)
            }
        }
        audioCapture.onPCMChunk = nil
        audioCapture.onPCM16Chunk = nil

        do {
            let gainBoost = model.activeMicVoiceProfile?.recommendedGainBoost ?? 1.0
            _ = try audioCapture.start(deviceUID: model.preferences.microphoneID, gainBoost: gainBoost)
            isMicCapturing = true
            overlay.updateMicState(isOpen: true, isMuted: false, isHearingSpeech: false, level: 0)
            startVADMonitorLoop(model: model)
        } catch {
            isMicCapturing = false
            overlay.updateMicState(isOpen: false, isMuted: false, isHearingSpeech: false, level: 0)
            overlay.appendLog(CommandModeLogEntry(
                icon: "mic.slash.fill",
                title: "Open mic unavailable",
                detail: error.localizedDescription,
                isError: true
            ))
        }
    }

    private func stopHandsFreeListening() {
        vadMonitorTask?.cancel()
        vadMonitorTask = nil
        speechStartedAt = nil
        lastVoiceAt = nil
        speculativeCheckAttemptedForUtterance = false
        if isMicCapturing {
            audioCapture.onLevel = nil
            audioCapture.stop()
            isMicCapturing = false
        }
        overlay.updateMicState(isOpen: false, isMuted: isMicMuted, isHearingSpeech: false, level: 0)
    }

    private func handleMicLevel(_ level: Float) {
        guard isActive, isMicCapturing, !isExecutingCommand else { return }
        let now = Date.timeIntervalSinceReferenceDate

        // Adaptive threshold: respects calibrated MicVoiceProfile when present.
        let calibratedFloor = attachedModel?.activeMicVoiceProfile?.recommendedVADTrigger ?? Float(0.0075)
        let triggerThreshold = max(calibratedFloor, min(Float(0.045), ambientNoiseFloor * 2.6))
        let holdThreshold = max(Float(0.0055), triggerThreshold * 0.72)
        let activeThreshold = speechStartedAt == nil ? triggerThreshold : holdThreshold

        if level >= activeThreshold {
            if speechStartedAt == nil {
                speechStartedAt = now
                speculativeCheckAttemptedForUtterance = false
            }
            lastVoiceAt = now
            // If the user resumed speaking after a brief pause, allow a fresh speculative check later.
            if now - (speechStartedAt ?? now) > 0.35 {
                speculativeCheckAttemptedForUtterance = false
            }
        } else if speechStartedAt == nil {
            // Smoothly track ambient noise floor while waiting for speech.
            ambientNoiseFloor = ambientNoiseFloor * 0.92 + level * 0.08
        }

        if now - lastLevelUIUpdate >= 0.07 {
            lastLevelUIUpdate = now
            overlay.updateMicState(
                isOpen: true,
                isMuted: false,
                isHearingSpeech: speechStartedAt != nil,
                level: level
            )
        }
    }

    private func startVADMonitorLoop(model: AppModel) {
        vadMonitorTask?.cancel()
        vadMonitorTask = Task { @MainActor [weak self, weak model] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled, let self, let model,
                      self.isActive, self.isMicCapturing, !self.isExecutingCommand else {
                    break
                }

                guard let start = self.speechStartedAt, let lastVoice = self.lastVoiceAt else {
                    // Keep only a tight 0.55s pre-roll buffer while waiting for speech so
                    // ASR never receives 30+ seconds of dead leading silence!
                    self.audioCapture.trimToTrailingSeconds(0.55)
                    continue
                }

                let now = Date.timeIntervalSinceReferenceDate
                let silenceDuration = now - lastVoice
                let utteranceDuration = lastVoice - start

                // Adaptive fast-commit path: on a crisp short utterance after >= 0.30s silence,
                // run one fast on-device speculative decode. If it matches a closed, reversible
                // fast-path command (or "exit command mode"), fire immediately and reuse the
                // already-decoded text (shaving ~450–500 ms off the standard 0.80s VAD tail).
                if !self.speculativeCheckAttemptedForUtterance,
                   silenceDuration >= 0.30,
                   silenceDuration < 0.72,
                   utteranceDuration >= 0.18,
                   utteranceDuration <= 2.4,
                   let speculativeDecode = self.onSpeculativePartialAudio {
                    self.speculativeCheckAttemptedForUtterance = true
                    let snapshot = await self.audioCapture.snapshotFloat16kHzAsync()
                    guard !Task.isCancelled, self.isActive, self.isMicCapturing, !self.isExecutingCommand else {
                        break
                    }
                    // Only commit if the user did not start talking again while we snapshotted.
                    if let currentLastVoice = self.lastVoiceAt, currentLastVoice == lastVoice,
                       snapshot.samples.count >= 2_880,
                       let rawPartial = try? await speculativeDecode(snapshot.samples) {
                        guard !Task.isCancelled, self.isActive, self.isMicCapturing, !self.isExecutingCommand else {
                            break
                        }
                        if self.lastVoiceAt == lastVoice {
                            let cleanedPartial = TextInsertionEdit.sanitizedInsertionText(rawPartial)
                            let isExit = {
                                if let d = CommandModeVoiceParser.parse(cleanedPartial), case .exit = d { return true }
                                return false
                            }()
                            let isSafeFastCommit = DeterministicIntentPredictor.earlyCommitCommand(
                                partial: cleanedPartial,
                                silenceSeconds: Date.timeIntervalSinceReferenceDate - lastVoice,
                                utteranceSeconds: utteranceDuration
                            ) != nil
                            if isExit || isSafeFastCommit {
                                self.vadMonitorTask = nil
                                self.activeUtteranceTask?.cancel()
                                self.activeUtteranceTask = Task { @MainActor [weak self, weak model] in
                                    guard let self, let model else { return }
                                    await self.finalizeHandsFreeUtterance(model: model, predecodedText: cleanedPartial)
                                }
                                return
                            }
                        }
                    }
                    continue
                }

                // End of utterance: ~0.78s of trailing silence (or 10s max single command)
                let finishedBySilence = silenceDuration >= 0.78
                let finishedByMaxLength = (now - start) >= 10.0

                if finishedBySilence || finishedByMaxLength {
                    // Ignore tiny accidental bumps/clicks (< 0.22s)
                    if utteranceDuration < 0.22 {
                        self.speechStartedAt = nil
                        self.lastVoiceAt = nil
                        self.speculativeCheckAttemptedForUtterance = false
                        self.audioCapture.trimToTrailingSeconds(0.35)
                        continue
                    }

                    // Detach utterance finalization into its own uncancelled task so stopping the
                    // VAD monitor loop can NEVER cancel the transcription or tool execution!
                    self.vadMonitorTask = nil
                    self.activeUtteranceTask?.cancel()
                    self.activeUtteranceTask = Task { @MainActor [weak self, weak model] in
                        guard let self, let model else { return }
                        await self.finalizeHandsFreeUtterance(model: model, predecodedText: nil)
                    }
                    return
                }
            }
        }
    }

    private func finalizeHandsFreeUtterance(model: AppModel, predecodedText: String?) async {
        defer { activeUtteranceTask = nil }
        speechStartedAt = nil
        lastVoiceAt = nil
        speculativeCheckAttemptedForUtterance = false

        guard isMicCapturing else { return }
        audioCapture.onLevel = nil
        let wavData = (try? audioCapture.stopWAVData()) ?? Data()
        isMicCapturing = false
        overlay.updateMicState(isOpen: false, isMuted: false, isHearingSpeech: false, level: 0)

        let cleaned: String
        if let predecoded = predecodedText, !predecoded.isEmpty {
            cleaned = predecoded
        } else {
            guard !wavData.isEmpty, let transcribe = onTranscribeAudio else {
                resumeOpenMicIfActive()
                return
            }
            DataPathMonitor.shared.beginEarsCapture(
                provider: model.preferences.asrProvider.displayName,
                targetApp: "Command Mode",
                isCommandMode: true
            )
            DataPathMonitor.shared.endEarsCapture(sampleCount16k: max(1, wavData.count / 2))

            overlay.setExecuting(true)
            do {
                let rawText = try await transcribe(wavData)
                guard !Task.isCancelled, isActive else {
                    overlay.setExecuting(false)
                    return
                }
                cleaned = TextInsertionEdit.sanitizedInsertionText(rawText)
                overlay.setExecuting(false)
            } catch is CancellationError {
                overlay.setExecuting(false)
                return
            } catch {
                overlay.setExecuting(false)
                overlay.appendLog(CommandModeLogEntry(
                    icon: "exclamationmark.triangle.fill",
                    title: "Transcription failed",
                    detail: error.localizedDescription,
                    isError: true
                ))
                resumeOpenMicIfActive()
                return
            }
        }

        guard !cleaned.isEmpty else {
            resumeOpenMicIfActive()
            return
        }

        if let directive = CommandModeVoiceParser.parse(cleaned), case .exit = directive {
            RecordingCuePlayer.shared.playStopCue(preferences: model.preferences)
            exit(model: model)
            return
        }

        await execute(spokenCommand: cleaned, model: model)
        resumeOpenMicIfActive()
    }

    // MARK: - Driver Status & Execution

    func refreshDriverStatus(model: AppModel) {
        let count = NativeComputerUseDriver.toolDescriptors.count
        if nativeDriver.isAccessibilityReady {
            overlay.updateNativeDriverState(ready: true, toolCount: count)
            overlay.appendLog(CommandModeLogEntry(
                icon: "bolt.horizontal.circle.fill",
                title: "Native Computer-Use Driver ready",
                detail: "Hands-free mic open · \(count) built-in macOS tools"
            ))
        } else {
            overlay.updateNativeDriverState(ready: false, toolCount: count)
            overlay.appendLog(CommandModeLogEntry(
                icon: "exclamationmark.triangle.fill",
                title: "Accessibility permission needed",
                detail: "Grant Accessibility access so OmniCadence can inspect & click UI elements.",
                isError: true
            ))
        }
    }

    func execute(spokenCommand: String, model: AppModel) async {
        let trimmed = spokenCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isExecutingCommand = true
        overlay.setExecuting(true)
        defer {
            isExecutingCommand = false
            overlay.setExecuting(false)
        }

        overlay.appendLog(CommandModeLogEntry(
            icon: "waveform",
            title: "“\(trimmed)”",
            detail: "Routing command…"
        ))

        // 0. Instant voice summon for the Ember agent ("Ember", "Call Ember", "Talk to Ember")
        //    — runs BEFORE any macOS Accessibility tree walk.
        if let emberSummon = EmberVoiceCommandParser.parse(trimmed) {
            let summary = await model.summonEmber(initialMessage: emberSummon.initialMessage)
            overlay.appendLog(CommandModeLogEntry(
                icon: summary.contains("isn't installed") ? "exclamationmark.triangle.fill" : "flame.fill",
                title: "Ember",
                detail: summary,
                isError: summary.contains("isn't installed")
            ))
            return
        }

        // 1. Instant zero-latency deterministic fast path for single-step AND 2–3 step chains
        //    ("scroll down", "open Safari and new tab", "copy and switch to Slack").
        //    Skips `captureDesktopState()` completely unless a step needs AX (`click_element`).
        if let chain = NativeDesktopFastPath.matchChain(trimmed) {
            var capturedAXForChain = false
            for fast in chain {
                if fast.requiresDesktopState && !capturedAXForChain {
                    _ = nativeDriver.captureDesktopState()
                    capturedAXForChain = true
                }
                var args: [String: Any] = [:]
                for (k, v) in fast.stringArgs { args[k] = v }
                for (k, v) in fast.boolArgs { args[k] = v }
                for (k, v) in fast.intArgs { args[k] = v }
                for (k, v) in fast.doubleArgs { args[k] = v }
                for (k, v) in fast.arrayArgs { args[k] = v }

                do {
                    let result = try await nativeDriver.execute(tool: fast.tool, arguments: args)
                    if fast.tool != "wait" {
                        overlay.appendLog(CommandModeLogEntry(
                            icon: "checkmark.circle.fill",
                            title: fast.tool,
                            detail: result
                        ))
                    }
                    if fast.tool == "open_app" {
                        // Invalidate cached AX nodes after switching active application
                        capturedAXForChain = false
                    }
                } catch {
                    overlay.appendLog(CommandModeLogEntry(
                        icon: "xmark.circle.fill",
                        title: "\(fast.tool) failed",
                        detail: error.localizedDescription,
                        isError: true
                    ))
                    return
                }
            }
            return
        }

        let desktopState = nativeDriver.captureDesktopState()

        // 2. Closed-loop step-verify-replan AI tool planner using the live native Accessibility tree
        //    plus automatic vision screenshot fallback when AX elements are sparse or a step fails.
        let plannerSystem = """
        You control macOS natively via OmniCadence's built-in Computer-Use Driver in a closed-loop verify-and-replan cycle.
        Translate the user's spoken request into the next 1–3 concrete native tool calls, then inspect the updated desktop state on the next turn.

        Available tools:
        \(NativeComputerUseDriver.toolsPromptSummary)

        Return ONLY valid JSON with this exact shape:
        {
          "done": false,
          "needs_screenshot": false,
          "summary": "Short description of what this step accomplishes",
          "calls": [
            { "tool": "open_app", "arguments": { "name": "Safari" } }
          ]
        }

        Rules:
        - Set "done": true when the goal is already achieved (or will be completely finished right after these calls).
        - Set "needs_screenshot": true (with empty "calls": []) if the Accessibility list is missing the target control and you want a live screenshot to locate it visually.
        - Prefer `click_element` with its `id` (e.g. "e3") or `label` when listed in Interactive UI elements.
        - When a screenshot is attached and the target isn't in the Accessibility list, use `click_at` with normalized coordinates `nx`, `ny` (0.0..1.0 from top-left of the screenshot).
        - Execute at most 3 calls per turn so UI transitions (app switch, dialogs, menus) can be verified before continuing.
        - Add a short `wait` (0.5s) after `open_app` before typing or clicking inside a newly focused app.
        """

        let maxIterations = 4
        let maxTotalCalls = 8
        var executedCallCount = 0
        var historyLines: [String] = []
        var forceScreenshotNextTurn = desktopState.nodes.count < 6
        var currentDesktopState = desktopState

        for iteration in 1...maxIterations {
            guard isActive, !Task.isCancelled else { return }

            var attachments: [AIChatAttachment] = []
            var visionNote = ""
            if forceScreenshotNextTurn,
               let snapshot = await MeetingScreenCaptureHelper.captureActiveDisplaySnapshot() {
                nativeDriver.lastVisionScreenFrame = snapshot.screenFrame
                attachments.append(snapshot.attachment)
                visionNote = "\nVisual screenshot attached (\(snapshot.pixelWidth)x\(snapshot.pixelHeight) covering display frame x=\(Int(snapshot.screenFrame.origin.x)) y=\(Int(snapshot.screenFrame.origin.y)) w=\(Int(snapshot.screenFrame.width)) h=\(Int(snapshot.screenFrame.height))). Use click_at with normalized nx, ny (0.0..1.0) if needed."
                overlay.appendLog(CommandModeLogEntry(
                    icon: "camera.viewfinder",
                    title: "Visual check (step \(iteration))",
                    detail: "Captured live screenshot for vision-assisted planning"
                ))
            }
            forceScreenshotNextTurn = false

            let historySection = historyLines.isEmpty
                ? "None yet (initial turn)."
                : historyLines.joined(separator: "\n")

            let plannerPrompt = """
            User goal: "\(trimmed)"
            Turn: \(iteration) of \(maxIterations)

            Previous steps & outcomes:
            \(historySection)

            Live desktop state:
            \(currentDesktopState.summary)\(visionNote)
            """

            guard let planText = await model.planCommandModeTools(
                systemPrompt: plannerSystem,
                userPrompt: plannerPrompt,
                attachments: attachments
            ) else {
                overlay.appendLog(CommandModeLogEntry(
                    icon: "exclamationmark.triangle.fill",
                    title: "Planner unavailable",
                    detail: "Configure an AI provider or local MLX model in Settings → AI to plan multi-step actions.",
                    isError: true
                ))
                return
            }

            let turn = Self.parsePlannedTurn(from: planText)

            // Planner explicitly asked for visual context before acting
            if turn.needsScreenshot, turn.calls.isEmpty, attachments.isEmpty, iteration < maxIterations {
                forceScreenshotNextTurn = true
                historyLines.append("Turn \(iteration): Planner requested screenshot to locate unlabeled UI.")
                continue
            }

            if turn.calls.isEmpty {
                if turn.done {
                    let summary = turn.summary.isEmpty ? "Goal completed" : String(turn.summary.prefix(140))
                    overlay.appendLog(CommandModeLogEntry(
                        icon: "checkmark.seal.fill",
                        title: "Done",
                        detail: summary
                    ))
                    if model.preferences.nextGenVoice.omniSpeakSimpleRepliesEnabled {
                        OmniVoiceSpeaker.shared.speak(
                            summary,
                            engineClient: model.engineClient,
                            preferLfm3: model.isLfm3AudioInstalled
                        )
                    }
                } else {
                    overlay.appendLog(CommandModeLogEntry(
                        icon: "text.bubble",
                        title: "Could not map to desktop actions",
                        detail: String((turn.summary.isEmpty ? planText : turn.summary).prefix(140))
                    ))
                }
                return
            }

            var turnHadFailure = false
            for call in turn.calls.prefix(3) {
                guard isActive, !Task.isCancelled, executedCallCount < maxTotalCalls else { break }
                executedCallCount += 1
                do {
                    if call.tool == "click_element" {
                        _ = nativeDriver.captureDesktopState()
                    }
                    let result = try await nativeDriver.execute(tool: call.tool, arguments: call.arguments)
                    let isSoftFailure = Self.isSoftToolFailure(result)
                    historyLines.append("[\(executedCallCount)] \(call.tool)(\(Self.compactArgs(call.arguments))) -> \(isSoftFailure ? "FAILED: " : "OK: ")\(result)")
                    overlay.appendLog(CommandModeLogEntry(
                        icon: isSoftFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                        title: call.tool,
                        detail: String(result.prefix(140)),
                        isError: isSoftFailure
                    ))
                    DataPathMonitor.shared.recordCommandTool(tool: call.tool, detail: result, isError: isSoftFailure)
                    if isSoftFailure {
                        turnHadFailure = true
                        forceScreenshotNextTurn = true
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(110))
                } catch {
                    let message = error.localizedDescription
                    historyLines.append("[\(executedCallCount)] \(call.tool)(\(Self.compactArgs(call.arguments))) -> ERROR: \(message)")
                    overlay.appendLog(CommandModeLogEntry(
                        icon: "xmark.circle.fill",
                        title: "\(call.tool) failed",
                        detail: message,
                        isError: true
                    ))
                    turnHadFailure = true
                    forceScreenshotNextTurn = true
                    break
                }
            }

            // If the planner marked this turn complete and nothing failed, stop immediately (no wasted extra round-trip).
            if turn.done && !turnHadFailure {
                if model.preferences.nextGenVoice.omniSpeakSimpleRepliesEnabled {
                    let summary = turn.summary.isEmpty ? "Done" : String(turn.summary.prefix(140))
                    OmniVoiceSpeaker.shared.speak(
                        summary,
                        engineClient: model.engineClient,
                        preferLfm3: model.isLfm3AudioInstalled
                    )
                }
                return
            }
            if executedCallCount >= maxTotalCalls {
                return
            }

            // Brief settle pause before re-inspecting live Accessibility state for verification/re-planning.
            try? await Task.sleep(for: .milliseconds(220))
            currentDesktopState = nativeDriver.captureDesktopState()
            if currentDesktopState.nodes.count < 6 {
                forceScreenshotNextTurn = true
            }
        }
    }

    private struct PlannedCall {
        let tool: String
        let arguments: [String: Any]
    }

    private struct PlannedTurn {
        let done: Bool
        let needsScreenshot: Bool
        let summary: String
        let calls: [PlannedCall]
    }

    private static func isSoftToolFailure(_ result: String) -> Bool {
        let lower = result.lowercased()
        return lower.contains("no matching")
            || lower.contains("not found")
            || lower.contains("missing ")
            || lower.contains("invalid ")
            || lower.contains("unknown tool")
            || lower.contains("could not ")
    }

    private static func compactArgs(_ args: [String: Any]) -> String {
        args.keys.sorted().map { key in
            let val = args[key].map { "\($0)" } ?? ""
            return "\(key)=\(String(val.prefix(32)))"
        }.joined(separator: ", ")
    }

    private static func parsePlannedTurn(from response: String) -> PlannedTurn {
        var cleaned = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            if let firstNewline = cleaned.firstIndex(of: "\n") {
                cleaned = String(cleaned[cleaned.index(after: firstNewline)...])
            }
            if let fenceEnd = cleaned.range(of: "```", options: .backwards) {
                cleaned = String(cleaned[..<fenceEnd.lowerBound])
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let direct = decodeTurn(from: cleaned) {
            return direct
        }
        var depth = 0
        var inString = false
        var escaped = false
        var startIdx: String.Index?
        for idx in cleaned.indices {
            let ch = cleaned[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
                continue
            }
            if ch == "\"" {
                inString = true
            } else if ch == "{" {
                if depth == 0 { startIdx = idx }
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0, let s = startIdx {
                    if let parsed = decodeTurn(from: String(cleaned[s...idx])) {
                        return parsed
                    }
                    startIdx = nil
                }
            }
        }
        return PlannedTurn(done: false, needsScreenshot: false, summary: "", calls: [])
    }

    private static func decodeTurn(from jsonText: String) -> PlannedTurn? {
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let hasKnownField = obj["calls"] != nil || obj["done"] != nil || obj["needs_screenshot"] != nil
        guard hasKnownField else { return nil }

        let rawCalls = (obj["calls"] as? [[String: Any]]) ?? []
        let calls = rawCalls.compactMap { item -> PlannedCall? in
            guard let name = item["tool"] as? String, !name.isEmpty else { return nil }
            let args = (item["arguments"] as? [String: Any]) ?? [:]
            return PlannedCall(tool: name, arguments: args)
        }
        let done = (obj["done"] as? Bool) ?? (!calls.isEmpty && obj["done"] == nil)
        let needsScreenshot = (obj["needs_screenshot"] as? Bool) ?? false
        let summary = (obj["summary"] as? String) ?? ""
        return PlannedTurn(done: done, needsScreenshot: needsScreenshot, summary: summary, calls: calls)
    }
}
