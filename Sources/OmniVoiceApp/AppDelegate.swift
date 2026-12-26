import Accelerate
import AppKit
import AVFoundation
import OmniVoiceCore
import OSLog

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let permissionLogger = Logger(subsystem: "com.omnicadence.app", category: "Permissions")
    private weak var model: AppModel?
    private let overlay = CaptionOverlayWindow()
    private let hotMenuOverlay = HotMenuOverlayWindow()
    private let transcriptCacheOverlay = TranscriptCacheOverlayWindow()
    private let meetingDetector = MeetingDetectionService()
    private let meetingDetectedBanner = MeetingDetectedBannerWindow()
    private let meetingCopilotOverlay = MeetingCopilotOverlayWindow()
    private let meetingWrapUpWindow = MeetingWrapUpWindow()
    private let commandModeController = CommandModeController()
    private let retroCaptureMonitor = RetroCaptureMonitor()
    private let codeSpeakContext = CodeSpeakContextService()
    private let voiceMacroExecutor = VoiceMacroExecutor()
    private let emberWalkieTalkieController = EmberWalkieTalkieController()
    private let scrawlQuickHUD = ScrawlQuickHUDController()
    private let scrawlRegionSelector = ScrawlRegionSelectorController()
    private let scrawlCaptureService = ScrawlCaptureService()
    private var scrawlPendingTargetApp: NSRunningApplication?
    private var scrawlPendingFocusedElement: AXUIElement?
    private let hotkeys = HotkeyController()
    private let mouseShortcuts = MouseShortcutController()
    private let audioCapture = AudioCaptureService()
    private let engineClient = EngineClient()
    private let streamingClient = EngineStreamingClient()
    private let insertionService = TextInsertionService()
    private lazy var askController = AskController(insertion: insertionService, engineClient: engineClient)
    private let correctionWatcher = CorrectionWatcher()
    private let learnedWordToast = LearnedWordToast()
    private let teachCorrectionWindow = TeachCorrectionWindow()
    private let targetLockOverlay = TargetLockOverlayWindow()
    private var lockedInsertionTarget: TextInsertionService.Target?
    private var targetLockGlobalKeyMonitor: Any?
    private var targetLockLocalKeyMonitor: Any?
    private let authLogin = AuthLoginController()
    private let paywallWindow = PaywallWindow()
    private var lastLearnableInsertion: String?
    private let recordingCuePlayer = RecordingCuePlayer.shared
    private let backgroundAudioMuter = BackgroundAudioMuteController()
    private let dockIconController = DynamicDockIconController()
    private let commandExecutor = DictationCommandExecutor()
    private var lastInputLevel: Float = 0
    private var lastLevelOverlayUpdate = Date.distantPast
    private var insertionTarget: TextInsertionService.Target?
    private var liveDraft: TextInsertionService.LiveDraft?
    private var activeSessionEphemeralVocabulary: [String] = []
    private var activeSessionCodeSnapshot: RepoCodeSnapshot?
    private var silentUpgradeTask: Task<Void, Never>?
    // AppleSpeechTranscriber on macOS 26+; stored as Any because stored
    // properties cannot be availability-gated.
    private var appleSpeechSession: Any?
    private var activeDictationUsesAppleSpeech = false
    private let coreMLParakeet = CoreMLParakeetTranscriber.shared
    private let localVoiceBridge = LocalVoiceBridgeServer()
    private let deckDictationStatus = DeckDictationStatusPublisher()
    private let cadenceMqttBridge = OmniCadenceMqttBridge()
    private var mqttPushToTalkActive = false
    private var activeDictationUsesCoreMLParakeet = false
    private var coreMLPartialTask: Task<Void, Never>?
    private var lastCoreMLPartial: TranscribeResult?
    private var lastCoreMLPartialSampleCount16kHz = 0
    private var deepgramStreamingSession: (any CloudStreamingTranscriber)?
    private var activeDictationUsesDeepgram = false
    private var activeDictationUsesLfm3Omni = false
    private var activeDictationLfm3AlreadyPolished = false
    private var activeDictationLfm3AlreadyTranslated = false
    private var pendingAudioCaptureStartTask: Task<Void, Never>?
    private var dictationCaptureGeneration: UInt64 = 0
    private var dictationSessionID: UInt64 = 0
    private var activeFinishDictationTask: Task<Void, Never>?
    private var audioCaptureHasStartedForSession = false {
        didSet { if oldValue != audioCaptureHasStartedForSession { refreshDeckDictationStatus() } }
    }
    private var transcribingDictationSessionID: UInt64?
    private var didPromptForAccessibility = false
    private var permissionRefreshTimer: Timer?
    private var overlayAutoHideTask: Task<Void, Never>?
    private var dictationPressedAt: TimeInterval = 0
    private var dictationStartedAt: TimeInterval = 0
    private var lastLoggedMicStatus: AVAuthorizationStatus?
    private var lastLoggedAccessibilityEnabled: Bool?
    private var hotMenuTriggerState = HotMenuTriggerState()
    private var hotMenuPressedAt: TimeInterval = 0
    private var activeHotkeyRecorderCount = 0
    private var hotkeyRecordingObserver: NSObjectProtocol?
    private var dictationTriggerState = DictationTriggerState()
    private var pendingDictationFinishTask: Task<Void, Never>?
    private var mousePushToTalkActive = false
    private var isAttached = false
    private var windowObserverTokens: [NSObjectProtocol] = []
    var onOpenConversationMode: (() -> Void)?
    var onOpenEditor: (() -> Void)?
    var onOpenEditorNotes: (() -> Void)?
    var onOpenAskAI: (() -> Void)?
    var onOpenControlPanel: (() -> Void)?
    var onOpenDataPath: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Enforce single running instance: if OmniCadence is already open, bring the existing
        // instance to front instead of starting a second copy or spawning a duplicate window.
        if let bundleID = Bundle.main.bundleIdentifier {
            let myPID = ProcessInfo.processInfo.processIdentifier
            let otherInstances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != myPID && !$0.isTerminated }
            if let existing = otherInstances.first {
                existing.activate(options: [.activateAllWindows])
                NSApplication.shared.terminate(nil)
                return
            }
        }

        migrateLegacyApplicationSupportIfNeeded()
        deckDictationStatus.start()
        cadenceMqttBridge.start { [weak self] cmd in
            Task { @MainActor [weak self] in
                self?.handleCadenceDeckCommand(cmd)
            }
        }
        refreshDeckDictationStatus()
        // Menu-bar-only by default: no Dock icon while OmniCadence is just listening
        // in the status bar. A Dock icon (and Cmd-Tab entry) appears only while a
        // real window is open, and disappears when every window is closed or
        // minimized. The caption / hot-menu / transcript overlays are borderless
        // floating panels (not `.titled`) so they never count as an open window.
        NSApplication.shared.setActivationPolicy(.accessory)
        observeWindowPresence()
        syncActivationPolicy()
    }

    private func migrateLegacyApplicationSupportIfNeeded() {
        let fm = FileManager.default
        guard let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let targetDir = appSupport.appendingPathComponent("OmniCadence", isDirectory: true)
        let legacyDir = appSupport.appendingPathComponent("OmniSpeak", isDirectory: true)
        guard !fm.fileExists(atPath: targetDir.path),
              fm.fileExists(atPath: legacyDir.path) else {
            return
        }
        try? fm.copyItem(at: legacyDir, to: targetDir)
    }

    private func observeWindowPresence() {
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // willClose fires before the window leaves the list; recompute next tick.
                DispatchQueue.main.async { self?.syncActivationPolicy() }
            }
            windowObserverTokens.append(token)
        }
    }

    private func syncActivationPolicy() {
        let hasVisibleWindow = NSApplication.shared.windows.contains { window in
            window.styleMask.contains(.titled) && window.isVisible && !window.isMiniaturized
        }
        let desired: NSApplication.ActivationPolicy = hasVisibleWindow ? .regular : .accessory
        guard NSApplication.shared.activationPolicy() != desired else { return }
        NSApplication.shared.setActivationPolicy(desired)
        if desired == .regular {
            if let model {
                // Force: macOS reset the Dock icon to the static one when the icon reappeared.
                dockIconController.apply(theme: model.activeTheme, appearanceMode: model.preferences.appearanceMode, force: true)
            }
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Clicking OmniCadence in Spotlight, Finder, Launchpad, or the Dock should always focus
        // the existing window (or open the single main window if none is open), never spawn a second one.
        let titledWindows = sender.windows.filter { $0.styleMask.contains(.titled) }
        if let mainWindow = titledWindows.first(where: {
            $0.identifier?.rawValue.contains("control-panel") == true || $0.title == "OmniCadence"
        }) ?? titledWindows.first(where: { $0.isVisible || $0.isMiniaturized }) {
            if mainWindow.isMiniaturized {
                mainWindow.deminiaturize(nil)
            }
            mainWindow.makeKeyAndOrderFront(nil)
            sender.activate(ignoringOtherApps: true)
            syncActivationPolicy()
            return false
        }

        onOpenControlPanel?()
        sender.activate(ignoringOtherApps: true)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        deckDictationStatus.stop()
        cadenceMqttBridge.stop()
        for token in windowObserverTokens {
            NotificationCenter.default.removeObserver(token)
        }
        windowObserverTokens.removeAll()
        if let hotkeyRecordingObserver {
            NotificationCenter.default.removeObserver(hotkeyRecordingObserver)
            self.hotkeyRecordingObserver = nil
        }
        permissionRefreshTimer?.invalidate()
        hotkeys.unregister()
        mouseShortcuts.stop()
        releaseTargetLock(finishActiveDictation: false)
        transcriptCacheOverlay.cancel()
        meetingDetector.stop()
        model?.stopPreMeetingBriefMonitor()
        meetingDetectedBanner.hide()
        meetingCopilotOverlay.endSession(keepPinnedModals: false)
        meetingWrapUpWindow.hide()
        commandModeController.shutdown()
        silentUpgradeTask?.cancel()
        silentUpgradeTask = nil
        retroCaptureMonitor.shutdown()
        voiceMacroExecutor.stopSpeaking()
        emberWalkieTalkieController.shutdown()
        scrawlCaptureService.cancelCapture()
        scrawlRegionSelector.cancel()
        scrawlQuickHUD.dismiss()
        localVoiceBridge.stop()
        backgroundAudioMuter.endDictationMute()
        ACPAgentPool.shared.shutdownAllSynchronously()
        EngineSupervisor.shared.stopStartedProcess()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        updatePermissionStatus()
        Task { [weak self] in await self?.model?.refreshEntitlement() }
    }

    func attach(model: AppModel) {
        guard !isAttached else { return }
        isAttached = true
        self.model = model
        model.onDictationSessionStateChange = { [weak self] in self?.refreshDeckDictationStatus() }
        updatePermissionStatus()
        model.hydrateAndMigrateLLMSecrets()
        if model.preferencesLoadFailed {
            model.statusText = "Saved settings couldn't be read — using defaults"
        }
        askController.updateConfiguration(model.preferences)
        askController.emberAPITokenProvider = { [weak model] in
            model?.effectiveEmberAPIToken ?? ""
        }
        Task { [weak self, weak model] in
            await ACPAgentPool.shared.setOnStateChange { [weak self] agentID, purpose, state in
                Task { @MainActor [weak self] in
                    guard let model = self?.model else { return }
                    let key = AppModel.acpStateKey(agentID: agentID, purpose: purpose)
                    if state == .idle {
                        model.acpWorkerStates.removeValue(forKey: key)
                    } else {
                        model.acpWorkerStates[key] = state
                    }
                }
            }
            await model?.discoverSystemAgents()
        }
        configureMeetingCopilot(model: model)
        commandModeController.attach(model: model)
        commandModeController.onActiveStateChanged = { [weak self, weak model] active in
            model?.isCommandModeActive = active
            self?.retroCaptureMonitor.setPaused(active, reason: .commandMode)
        }
        model.onToggleCommandMode = { [weak self, weak model] in
            guard let self, let model else { return }
            if self.commandModeController.isActive {
                self.commandModeController.exit(model: model)
            } else {
                Task { @MainActor in
                    await self.commandModeController.enter(model: model)
                }
            }
        }
        let sharedHandsFreeTranscribe: (Data) async throws -> String = { [weak self, weak model] wavData in
            guard let self, let model else { return "" }
            if model.isServiceModeReady {
                return try await model.cloudTranscribe(
                    wavData: wavData,
                    keyterms: model.preferences.dictionaryTerms
                )
            }
            if model.preferences.asrProvider == .parakeetCoreMLANE {
                return try await self.coreMLParakeet.transcribe(wavData: wavData)
            }
            let engineProvider: ASRProviderKind = model.preferences.asrProvider.isEngineBacked
                ? model.preferences.asrProvider
                : .parakeetTDTMLX
            do {
                let result = try await self.engineClient.transcribe(audio: wavData, provider: engineProvider)
                return result.text
            } catch {
                // If the local engine isn't running yet, fall back cleanly to on-device CoreML Parakeet.
                if let fallbackText = try? await self.coreMLParakeet.transcribe(wavData: wavData) {
                    return fallbackText
                }
                throw error
            }
        }
        commandModeController.onTranscribeAudio = sharedHandsFreeTranscribe
        commandModeController.onSpeculativePartialAudio = { [weak self, weak model] samples16kHz in
            guard let self, let model,
                  !model.isServiceModeReady,
                  model.preferences.asrProvider == .parakeetCoreMLANE else {
                return ""
            }
            return try await self.coreMLParakeet.transcribe(samples16kHz: samples16kHz)
        }

        // #7 Continuous Hands-Free Ember Walkie-Talkie Controller
        emberWalkieTalkieController.attach(model: model)
        emberWalkieTalkieController.onActiveStateChanged = { [weak self, weak model] active in
            model?.isEmberWalkieTalkieActive = active
            self?.retroCaptureMonitor.setPaused(active, reason: .walkieTalkie)
        }
        emberWalkieTalkieController.onTranscribeAudio = { [weak self, weak model] data, samples in
            guard let self, let model else { throw CancellationError() }
            if !model.isServiceModeReady, model.preferences.asrProvider == .parakeetCoreMLANE,
               model.preferences.nextGenVoice.speechPhrasing != .off {
                return try await self.coreMLParakeet.transcribeTimed(samples16kHz: samples)
            }
            let text = try await sharedHandsFreeTranscribe(data)
            return TranscribeResult(text: text, provider: model.preferences.asrProvider)
        }
        model.onToggleEmberWalkieTalkie = { [weak self, weak model] in
            guard let self, let model else { return }
            if self.emberWalkieTalkieController.isActive {
                self.emberWalkieTalkieController.stop(model: model)
            } else {
                Task { @MainActor in
                    await self.emberWalkieTalkieController.start(model: model)
                }
            }
        }
        model.onOpenDataPath = { [weak self] in
            self?.onOpenDataPath?()
        }

        // #2 Opt-in 15-Second Time Machine Retro-Capture Ring Buffer
        model.onRetroCaptureConfigChanged = { [weak self] enabled, deviceUID in
            self?.retroCaptureMonitor.setConfiguration(enabled: enabled, deviceUID: deviceUID)
        }
        model.onConversationRecordingChanged = { [weak self] isRecording in
            self?.retroCaptureMonitor.setPaused(isRecording, reason: .conversation)
        }
        model.onTriggerRetroCapture = { [weak self, weak model] in
            guard let self, let model else { return }
            Task { @MainActor in
                await self.triggerRetroCapture(model: model)
            }
        }
        retroCaptureMonitor.setConfiguration(
            enabled: model.preferences.nextGenVoice.retroCaptureEnabled,
            deviceUID: model.preferences.microphoneID
        )
        hotMenuOverlay.onExecuteCommand = { [weak self, weak model] command in
            guard let self, let model else { return }
            self.hotMenuTriggerState.finish()
            self.executeHotMenuCommand(command, model: model)
        }
        correctionWatcher.onLearn = { [weak self, weak model] correction in
            guard let self, let model, model.preferences.autoLearnCorrectionsEnabled else { return nil }
            return self.commitLearnedCorrection(correction, model: model)
        }
        correctionWatcher.onRefine = { [weak self, weak model] previousID, refined in
            guard let self, let model, model.preferences.autoLearnCorrectionsEnabled else { return nil }
            return self.refineLearnedCorrection(previousID: previousID, refined: refined, model: model)
        }
        teachCorrectionWindow.onLearn = { [weak self, weak model] correction in
            guard let self, let model else { return }
            _ = self.commitLearnedCorrection(correction, model: model)
        }
        learnedWordToast.onUndo = { [weak model] id, previousEntry in
            model?.undoDictionaryEntry(id: id, restoring: previousEntry)
        }
        model.onDictionaryEntryAdded = { [weak self, weak model] entry in
            guard let self, let model else { return }
            self.learnedWordToast.showAddedWord(
                entry.canonical,
                entryID: entry.id,
                theme: model.activeTheme,
                appearanceMode: model.preferences.appearanceMode
            )
        }
        model.onPreviewCommitTrail = { [weak self, weak model] in
            guard let self, let model else { return }
            self.showOverlay(
                text: "\(model.preferences.commitAnimationMode.displayName) preview",
                styleName: model.preferences.style.displayName,
                level: 0.35,
                theme: model.activeTheme
            )
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                self?.commitOverlayAnimation(committedText: "OmniCadence")
            }
        }
        model.onCustomAgentsChanged = { [weak self, weak model] _ in
            guard let model else { return }
            self?.askController.updateConfiguration(model.preferences)
        }
        askController.onBubbleVisibilityChanged = { [weak self, weak model] isOpen in
            guard let self, let model else { return }
            if isOpen {
                let base = model.preferences.dictationHotkey.modifiers & HotkeyBinding.modifierMask
                let modifiers = base != 0 ? base : HotkeyBinding.carbonModifiers(command: true, option: true)
                self.hotkeys.registerBubbleActions(modifiers: modifiers)
            } else {
                self.hotkeys.unregisterBubbleActions()
            }
        }

        hotkeys.onEvent = { [weak self] event in
            self?.handleHotkey(event)
        }
        model.onHotkeysChanged = { [weak self] preferences in
            self?.applyHotkeys(preferences: preferences)
        }
        mouseShortcuts.onPushToTalkPressed = { [weak self, weak model] in
            guard let self, let model else { return }
            self.handleMousePushToTalkPressed(model: model)
        }
        mouseShortcuts.onPushToTalkReleased = { [weak self, weak model] in
            guard let self, let model else { return }
            self.handleMousePushToTalkReleased(model: model)
        }
        mouseShortcuts.onTranscriptCachePressed = { [weak self, weak model] in
            guard let self, let model else { return }
            self.showTranscriptCache(model: model)
        }
        mouseShortcuts.onTargetLockPressed = { [weak self, weak model] in
            guard let self, let model else { return }
            self.toggleTargetLock(model: model)
        }
        mouseShortcuts.onRetroCapturePressed = { [weak self, weak model] in
            guard let self, let model else { return }
            Task { @MainActor in
                await self.triggerRetroCapture(model: model)
            }
        }
        mouseShortcuts.onWalkieTalkiePressed = { [weak model] in
            model?.onToggleEmberWalkieTalkie?()
        }
        mouseShortcuts.onScrawlPressed = { [weak self, weak model] in
            guard let self, let model else { return }
            self.triggerScrawlHUD(model: model)
        }
        model.onTriggerScrawlHUD = { [weak self, weak model] in
            guard let self, let model else { return }
            self.triggerScrawlHUD(model: model)
        }
        configureScrawlControllers(model: model)
        startLocalVoiceBridge()
        hotkeyRecordingObserver = NotificationCenter.default.addObserver(
            forName: .omniCadenceHotkeyRecordingChanged,
            object: nil,
            queue: nil
        ) { [weak self] note in
            let recording = (note.userInfo?["isRecording"] as? Bool) ?? false
            let apply: @MainActor () -> Void = { [weak self] in
                guard let self else { return }
                if recording {
                    self.activeHotkeyRecorderCount += 1
                    self.hotkeys.unregister()
                } else {
                    self.activeHotkeyRecorderCount = max(0, self.activeHotkeyRecorderCount - 1)
                    if self.activeHotkeyRecorderCount == 0, let model = self.model {
                        self.applyHotkeys(preferences: model.preferences)
                    }
                }
            }
            if Thread.isMainThread {
                MainActor.assumeIsolated { apply() }
            } else {
                Task { @MainActor in apply() }
            }
        }
        targetLockOverlay.onUnlock = { [weak self] in
            self?.releaseTargetLock(finishActiveDictation: true)
        }
        model.onMouseShortcutsChanged = { [weak self] preferences in
            self?.applyMouseShortcuts(preferences: preferences)
        }
        model.onThemeChanged = { [weak self, weak model] theme, appearanceMode in
            self?.dockIconController.apply(theme: theme, appearanceMode: appearanceMode)
            if let model {
                self?.overlay.updateGlassOpacity(model.preferences.captionGlassOpacity)
                self?.meetingCopilotOverlay.updateTheme(
                    theme,
                    appearanceMode: appearanceMode,
                    corner: model.preferences.meetingCopilotCorner,
                    stealthMode: model.preferences.meetingStealthModeEnabled
                )
                self?.commandModeController.updateTheme(model: model)
                self?.emberWalkieTalkieController.updateTheme(model: model)
                self?.learnedWordToast.updateTheme(theme, appearanceMode: appearanceMode)
            }
        }
        model.onCaptionGlassOpacityChanged = { [weak self, weak model] opacity in
            guard let self, let model else { return }
            self.overlay.updateGlassOpacity(opacity)
            if model.session.state == .idle {
                self.showOverlay(
                    text: "Listening HUD · \(Int((opacity * 100).rounded()))% Glass",
                    styleName: model.preferences.style.displayName,
                    level: 0.42,
                    theme: model.activeTheme
                )
                self.scheduleOverlayAutoHide(after: 2.2, resetSession: false)
            }
        }
        model.onShowLiveCaptionWordsChanged = { [weak self, weak model] enabled in
            guard let self, let model else { return }
            self.overlay.updateShowCaptionWords(enabled)
            if model.session.state == .idle {
                self.showOverlay(
                    text: "Live teleprompter preview: older words roll off smoothly at 150% height.",
                    styleName: model.preferences.style.displayName,
                    level: 0.42,
                    theme: model.activeTheme
                )
                self.scheduleOverlayAutoHide(after: 2.2, resetSession: false)
            }
        }
        streamingClient.setOnDiagnostics { [weak self] diagnostics in
            Task { @MainActor [weak self] in
                self?.model?.streamingDiagnostics = diagnostics
            }
        }

        wireEntitlement(model: model)

        applyHotkeys(preferences: model.preferences)
        applyMouseShortcuts(preferences: model.preferences)
        dockIconController.apply(theme: model.activeTheme, appearanceMode: model.preferences.appearanceMode)
    }

    private func configureMeetingCopilot(model: AppModel) {
        model.refreshCalendarAuthorizationStatus()

        meetingDetector.isEnabled = { [weak model] in
            model?.preferences.meetingAutoDetectEnabled ?? false
        }
        meetingDetector.isRecordingConversation = { [weak model] in
            model?.isConversationRecording ?? false
        }
        meetingDetector.isDictating = { [weak self, weak model] in
            model?.session.state == .listening
                || self?.commandModeController.isActive == true
                || self?.emberWalkieTalkieController.isActive == true
                || self?.retroCaptureMonitor.isCapturing == true
        }
        meetingDetector.upcomingMeetingSoon = { [weak model] in
            model?.upcomingMeetingSoonForBanner()
        }
        meetingDetector.onMeetingDetected = { [weak self, weak model] event in
            guard let self, let model else { return }
            self.retroCaptureMonitor.setPaused(true, reason: .meetingActive)
            guard !model.isConversationRecording else { return }
            if model.preferences.meetingAutoStartWithoutPrompt && !event.isPreJoin {
                Task { @MainActor in
                    await model.startDetectedMeeting(event, options: .defaultMeeting)
                }
            } else {
                self.meetingDetectedBanner.show(
                    event: event,
                    corner: model.preferences.meetingCopilotCorner,
                    stealthMode: model.preferences.meetingStealthModeEnabled,
                    theme: model.activeTheme,
                    appearanceMode: model.preferences.appearanceMode,
                    defaultTwoWayAudio: true,
                    defaultDiarizationEnabled: true,
                    diarizationEngineLabel: model.activeDiarizationBannerLabel
                )
            }
        }
        meetingDetector.onMeetingEnded = { [weak self, weak model] _ in
            self?.retroCaptureMonitor.setPaused(false, reason: .meetingActive)
            self?.meetingDetectedBanner.hide()
            Task { @MainActor in
                await model?.handleDetectedCallEnded()
            }
        }

        meetingDetectedBanner.onStartMeeting = { [weak model] event, options in
            guard let model else { return }
            Task { @MainActor in
                await model.startDetectedMeeting(event, options: options)
            }
        }
        meetingDetectedBanner.onDismiss = { [weak self] in
            self?.meetingDetector.dismissCurrentPrompt()
        }

        meetingCopilotOverlay.onAnalyzeNow = { [weak model] in
            Task { @MainActor in
                await model?.runLiveMeetingInsightPass(force: true)
            }
        }
        meetingCopilotOverlay.onCatchUp = { [weak model] in
            Task { @MainActor in
                await model?.catchUpLastTwoMinutesInMeeting()
            }
        }
        meetingCopilotOverlay.onScreenContext = { [weak model] in
            Task { @MainActor in
                await model?.captureScreenAndAnswerInMeeting()
            }
        }
        meetingCopilotOverlay.onBookmarkMoment = { [weak model] in
            Task { @MainActor in
                await model?.bookmarkCurrentMeetingMoment()
            }
        }
        meetingCopilotOverlay.onToggleCorner = { [weak model] in
            model?.toggleMeetingCopilotCorner()
        }
        meetingCopilotOverlay.onStopMeeting = { [weak model] in
            Task { @MainActor in
                await model?.stopConversationRecording()
            }
        }
        meetingCopilotOverlay.onCopyText = { [weak self] text in
            self?.copyToPasteboard(text)
        }

        meetingWrapUpWindow.onCopyText = { [weak self] text in
            self?.copyToPasteboard(text)
        }
        meetingWrapUpWindow.onExportToNotes = { summary in
            switch MeetingExportService.exportToAppleNotes(summary) {
            case .success(let message):
                return message
            case .failure(let error):
                return error.localizedDescription
            }
        }
        meetingWrapUpWindow.onExportToReminders = { summary in
            switch await MeetingExportService.exportActionItemsToReminders(summary) {
            case .success(let count):
                return count == 1 ? "Added 1 Reminder" : "Added \(count) Reminders"
            case .failure(let error):
                return error.localizedDescription
            }
        }

        model.onMeetingCopilotSessionChanged = { [weak self, weak model] title, subtitle, keepPinned in
            guard let self, let model else { return }
            if let title {
                self.meetingCopilotOverlay.showSession(
                    title: title,
                    calendarSubtitle: subtitle,
                    corner: model.preferences.meetingCopilotCorner,
                    stealthMode: model.preferences.meetingStealthModeEnabled,
                    theme: model.activeTheme,
                    appearanceMode: model.preferences.appearanceMode
                )
            } else {
                self.meetingCopilotOverlay.endSession(keepPinnedModals: keepPinned)
            }
        }
        model.onMeetingCopilotAnalyzingChanged = { [weak self] analyzing in
            self?.meetingCopilotOverlay.setAnalyzing(analyzing)
        }
        model.onMeetingCopilotTalkTimeChanged = { [weak self] stats in
            self?.meetingCopilotOverlay.updateTalkTime(stats)
        }
        model.onMeetingCopilotModal = { [weak self, weak model] item in
            guard let self, let model else { return }
            self.meetingCopilotOverlay.updateTheme(
                model.activeTheme,
                appearanceMode: model.preferences.appearanceMode,
                corner: model.preferences.meetingCopilotCorner,
                stealthMode: model.preferences.meetingStealthModeEnabled
            )
            self.meetingCopilotOverlay.presentModal(item)
        }
        model.onMeetingWrapUpReady = { [weak self, weak model] summary in
            guard let self, let model else { return }
            self.meetingWrapUpWindow.show(
                summary: summary,
                corner: model.preferences.meetingCopilotCorner,
                stealthMode: model.preferences.meetingStealthModeEnabled,
                theme: model.activeTheme,
                appearanceMode: model.preferences.appearanceMode
            )
        }

        meetingDetector.start()
        model.startPreMeetingBriefMonitor()
    }

    private func wireEntitlement(model: AppModel) {
        model.onPresentPaywall = { [weak self] feature in
            self?.presentPaywall(for: feature)
        }
        model.onRequestSignIn = { [weak self] in self?.beginSignIn() }
        model.onRequestSignOut = { [weak self] in self?.authLogin.signOut() }
        model.onUpgrade = { [weak self] in self?.openBilling(path: "billing/checkout") }
        model.onManageBilling = { [weak self] in self?.openBilling(path: "billing/portal") }

        askController.isEntitledToAskAI = { [weak model] in
            model?.isEntitled(to: .askAI) ?? false
        }
        askController.onAskAIPaywall = { [weak self] in
            self?.presentPaywall(for: .askAI)
        }

        authLogin.onSignOut = { [weak model] in
            model?.accountEmail = nil
            Task { await model?.refreshEntitlement() }
        }

        model.accountEmail = authLogin.currentSession?.email
        Task { [weak model] in await model?.refreshEntitlement() }
    }

    private func presentPaywall(for feature: PremiumFeature) {
        paywallWindow.show(
            feature: feature,
            onStartTrial: { [weak self] in self?.beginSignIn() },
            onManageBilling: { [weak self] in self?.openBilling(path: "billing/portal") }
        )
    }

    private func beginSignIn() {
        guard let model else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let session = try await self.authLogin.signIn()
                model.accountEmail = session.email
                await model.refreshEntitlement()
                model.statusText = "Signed in as \(session.email)"
            } catch {
                model.statusText = (error as? AuthError)?.errorDescription ?? "Sign-in failed"
            }
        }
    }

    private func openBilling(path: String) {
        guard let base = WorkerConfig.baseURL else {
            model?.statusText = "Billing isn’t available yet."
            return
        }
        NSWorkspace.shared.open(base.appendingPathComponent(path))
    }

    func refreshPermissionStatus() {
        updatePermissionStatus()
    }

    func requestAccessibilityPermission() {
        didPromptForAccessibility = true
        let options = [
            "AXTrustedCheckOptionPrompt": true,
        ] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettings()

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.updatePermissionStatus()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            self?.updatePermissionStatus()
        }
    }

    func resetAccessibilityPermission() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.omnicadence.app"
        let logger = permissionLogger
        Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleID]
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                logger.error("Failed to reset Accessibility with tccutil: \(error.localizedDescription, privacy: .public)")
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.didPromptForAccessibility = false
                self.updatePermissionStatus()
                self.requestAccessibilityPermission()
            }
        }
    }

    func showOverlay(
        text: String,
        styleName: String,
        level: Float = 0,
        theme: OmniVoiceTheme? = nil,
        anchorFrame: CGRect? = nil
    ) {
        overlayAutoHideTask?.cancel()
        overlayAutoHideTask = nil
        overlay.show(
            text: text,
            styleName: styleName,
            translationStatus: model?.preferences.captionTranslationStatus(
                targetLanguageOptions: model?.translationTargetLanguageOptions ?? []
            ),
            level: level,
            theme: theme ?? model?.activeTheme ?? .defaultTheme,
            appearanceMode: model?.preferences.appearanceMode ?? .system,
            glassOpacity: model?.preferences.captionGlassOpacity ?? 0.05,
            showCaptionWords: model?.preferences.showLiveCaptionWords ?? true,
            anchorFrame: anchorFrame
        )
    }

    func hideOverlay() {
        overlayAutoHideTask?.cancel()
        overlayAutoHideTask = nil
        overlay.hide()
    }

    private func scheduleOverlayAutoHide(after seconds: Double, resetSession: Bool = true) {
        overlayAutoHideTask?.cancel()
        overlayAutoHideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.2, seconds) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.overlay.hide()
            if resetSession, let model = self.model, model.session.state != .listening {
                model.session.reset()
            }
            self.overlayAutoHideTask = nil
        }
    }

    func commitOverlayAnimation(
        target: TextInsertionService.Target? = nil,
        committedText: String = ""
    ) {
        let mode = model?.activeTheme.commitAnimationMode ?? .magicPoof
        let cursorPoint = mode == .none ? nil : insertionService.resolveCursorPoint(for: target)
        let nextGen = model?.preferences.nextGenVoice ?? .defaults
        overlay.commitAndHide(
            mode: mode,
            targetPoint: cursorPoint,
            sizeScale: nextGen.commitTrailSize,
            speedMultiplier: nextGen.commitTrailSpeed,
            committedText: committedText
        )
    }

    func insertTextAtCurrentCursor(_ text: String) async {
        guard let model else { return }

        let target = insertionService.captureTarget()
        await insertCachedTranscript(text, target: target, model: model)
    }

    private func insertCachedTranscript(
        _ text: String,
        target: TextInsertionService.Target?,
        model: AppModel
    ) async {
        do {
            try await insertionService.insert(text, target: target)
            model.statusText = "Transcript inserted"
        } catch TextInsertionService.InsertionError.accessibilityPermissionRequired {
            copyToPasteboard(text)
            model.statusText = "Accessibility required - copied"
            if !didPromptForAccessibility {
                requestAccessibilityPermission()
            }
        } catch {
            copyToPasteboard(text)
            model.statusText = "Transcript copied"
        }
    }

    private func applyHotkeys(preferences: OmniVoicePreferences) {
        guard let model, activeHotkeyRecorderCount == 0 else { return }
        let macroBindings: [(id: String, binding: HotkeyBinding)] = preferences.nextGenVoice.voiceActionMacros
            .compactMap { macro in
                guard macro.enabled, let hotkey = macro.hotkey else { return nil }
                return (id: macro.id, binding: hotkey)
            }
        do {
            hotkeys.unregister()
            try hotkeys.register(
                dictation: preferences.dictationHotkey,
                additionalDictation: preferences.additionalDictationHotkeys,
                style: preferences.styleHotkey,
                hotMenu: preferences.hotMenuHotkey,
                transcriptCache: preferences.transcriptCacheHotkey,
                retroCapture: preferences.nextGenVoice.retroCaptureHotkey,
                targetLock: preferences.nextGenVoice.targetLockHotkey,
                walkieTalkie: preferences.nextGenVoice.walkieTalkieHotkey,
                commandMode: preferences.nextGenVoice.commandModeHotkey,
                scrawl: preferences.nextGenVoice.scrawlHotkey,
                voiceMacros: macroBindings
            )
        } catch {
            model.statusText = "Hotkey registration failed"
        }
    }

    private func applyMouseShortcuts(preferences: OmniVoicePreferences) {
        mouseShortcuts.apply(preferences: preferences)
    }

    private func startPermissionRefreshTimer() {
        permissionRefreshTimer?.invalidate()
        // Only poll at a gentle coalesced cadence while OmniCadence is active (when returning
        // from System Settings, `applicationDidBecomeActive` triggers an immediate re-check).
        let timer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard NSApp.isActive else { return }
                self?.updatePermissionStatus(updateStatusText: false)
            }
        }
        timer.tolerance = 3.0
        permissionRefreshTimer = timer
    }

    private func updatePermissionStatus(updateStatusText: Bool = true) {
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        let accessibilityEnabled = AXIsProcessTrusted()
        logPermissionStatus(micStatus: micStatus, accessibilityEnabled: accessibilityEnabled)
        model?.microphoneAuthorized = micStatus == .authorized
        model?.accessibilityTrusted = accessibilityEnabled
        refreshDeckDictationStatus()
        if accessibilityEnabled {
            didPromptForAccessibility = false
        }
        updatePermissionRefreshTimer(micStatus: micStatus, accessibilityEnabled: accessibilityEnabled)

        guard updateStatusText, model?.session.state == .idle else { return }

        switch (micStatus, accessibilityEnabled) {
        case (.authorized, true):
            model?.statusText = "Ready"
        case (.notDetermined, _):
            model?.statusText = "Microphone permission required"
        case (_, false):
            model?.statusText = "Accessibility permission required"
        default:
            model?.statusText = "Permissions required"
        }
    }

    private func logPermissionStatus(micStatus: AVAuthorizationStatus, accessibilityEnabled: Bool) {
        guard micStatus != lastLoggedMicStatus || accessibilityEnabled != lastLoggedAccessibilityEnabled else {
            return
        }

        lastLoggedMicStatus = micStatus
        lastLoggedAccessibilityEnabled = accessibilityEnabled
        permissionLogger.notice(
            "Permission status microphone=\(String(describing: micStatus), privacy: .public) accessibilityTrusted=\(accessibilityEnabled, privacy: .public) bundle=\(Bundle.main.bundleURL.path, privacy: .public)"
        )
    }

    private func updatePermissionRefreshTimer(micStatus: AVAuthorizationStatus, accessibilityEnabled: Bool) {
        if micStatus == .authorized && accessibilityEnabled {
            permissionRefreshTimer?.invalidate()
            permissionRefreshTimer = nil
        } else if permissionRefreshTimer == nil {
            startPermissionRefreshTimer()
        }
    }

    private func openAccessibilitySettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        ) else { return }
        NSWorkspace.shared.open(url)
    }

    private func handleHotkey(_ event: HotkeyController.Event) {
        guard let model else { return }

        switch event {
        case .dictationPressed:
            handleDictationPressed(model: model)
        case .dictationReleased:
            handleDictationReleased(model: model)
        case .stylePressed:
            model.cycleStyle()
            showOverlay(text: model.statusText, styleName: model.preferences.style.displayName)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.hideOverlay()
            }
        case .hotMenuPressed:
            showHotMenu(model: model)
        case .hotMenuReleased:
            releaseHotMenu(model: model)
        case .transcriptCachePressed:
            showTranscriptCache(model: model)
        case .bubbleInsert:
            abortDictationForBubbleAction(model: model)
            askController.bubbleInsert()
        case .bubbleCopy:
            abortDictationForBubbleAction(model: model)
            askController.bubbleCopy()
        case .bubbleDismiss:
            abortDictationForBubbleAction(model: model)
            askController.bubbleDismiss()
        case .teachCorrectionPressed:
            if let last = lastLearnableInsertion {
                teachCorrectionWindow.show(originalText: last)
            }
        case .retroCapturePressed:
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.triggerRetroCapture(model: model)
            }
        case .targetLockPressed:
            toggleTargetLock(model: model)
        case .walkieTalkiePressed:
            model.onToggleEmberWalkieTalkie?()
        case .commandModePressed:
            model.onToggleCommandMode?()
        case .scrawlPressed:
            triggerScrawlHUD(model: model)
        case .voiceMacroPressed(let macroID):
            guard let macro = model.preferences.nextGenVoice.voiceActionMacros.first(where: { $0.id == macroID && $0.enabled }) else {
                return
            }
            let target = insertionService.captureTarget()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.showOverlay(
                    text: "Running \(macro.name)…",
                    styleName: "Voice Macro",
                    level: 0,
                    anchorFrame: target.caretFrame
                )
                let outcome = await self.voiceMacroExecutor.execute(
                    MatchedVoiceMacro(macro: macro, trailingInput: nil),
                    target: target,
                    insertionService: self.insertionService,
                    model: model
                ) { [weak self] stepStatus in
                    guard let self else { return }
                    self.showOverlay(
                        text: stepStatus,
                        styleName: macro.name,
                        level: 0,
                        anchorFrame: target.caretFrame
                    )
                }
                model.statusText = outcome.summary
                self.showOverlay(
                    text: outcome.summary,
                    styleName: outcome.failed ? "Macro Failed" : "Macro Done",
                    level: 0,
                    anchorFrame: target.caretFrame
                )
                self.scheduleOverlayAutoHide(after: outcome.failed ? 2.6 : 1.8)
            }
        }
    }

    // MARK: - Target-Locked Dictation Mode (Pin Voice-to-Text to a Text Box Until Enter)

    private func toggleTargetLock(model: AppModel) {
        if lockedInsertionTarget != nil {
            releaseTargetLock(finishActiveDictation: true)
        } else {
            activateTargetLock(model: model)
        }
    }

    private func activateTargetLock(model: AppModel) {
        let target = insertionService.captureTarget()
        lockedInsertionTarget = target

        let appName = target.application?.localizedName
            ?? target.application?.bundleIdentifier
            ?? "Active Text Box"
        model.isTargetLocked = true
        model.lockedTargetAppName = appName
        model.statusText = "Locked to \(appName) (press Enter to finish & unlock)"

        targetLockOverlay.show(
            appName: appName,
            targetFieldFrame: target.caretFrame,
            theme: model.activeTheme,
            appearanceMode: model.preferences.appearanceMode
        )

        installTargetLockKeyMonitors()

        // Immediately start hands-free latched dictation into the locked box if idle.
        if model.session.state == .idle {
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            dictationTriggerState.cancel()
            startDictation(model: model)
            // Keep listening continuously until Enter / Esc / ⌃⌥L
            let now = Date.timeIntervalSinceReferenceDate
            _ = dictationTriggerState.press(at: now)
            _ = dictationTriggerState.release(at: now)
            _ = dictationTriggerState.press(at: now + 0.05)
        }
    }

    private func releaseTargetLock(finishActiveDictation: Bool) {
        removeTargetLockKeyMonitors()
        let hadLock = lockedInsertionTarget != nil
        let shouldFinish = finishActiveDictation && model?.session.state == .listening
        if shouldFinish {
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            dictationTriggerState.cancel()
            finishDictationNow()
        }
        lockedInsertionTarget = nil
        targetLockOverlay.hide()
        model?.isTargetLocked = false
        model?.lockedTargetAppName = nil
        if hadLock && !shouldFinish {
            model?.statusText = "Target lock released"
        }
    }

    private func installTargetLockKeyMonitors() {
        removeTargetLockKeyMonitors()
        targetLockLocalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            self?.handleTargetLockKeyEvent(event)
            return event
        }
        targetLockGlobalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleTargetLockKeyEvent(event)
            }
        }
    }

    private func removeTargetLockKeyMonitors() {
        if let monitor = targetLockLocalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            targetLockLocalKeyMonitor = nil
        }
        if let monitor = targetLockGlobalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            targetLockGlobalKeyMonitor = nil
        }
    }

    private func handleTargetLockKeyEvent(_ event: NSEvent) {
        guard lockedInsertionTarget != nil else { return }
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])

        // Plain Return / Enter (no Shift/Option/Cmd/Ctrl so Shift+Enter keeps multiline lock active)
        if (event.keyCode == 36 || event.keyCode == 76), modifiers.isEmpty {
            releaseTargetLock(finishActiveDictation: true)
            return
        }

        // Escape cancels Target Lock cleanly
        if event.keyCode == 53, modifiers.isEmpty {
            if let model, model.session.state == .listening {
                abortDictationForBubbleAction(model: model)
            }
            releaseTargetLock(finishActiveDictation: false)
        }
    }

    /// #2: 15-Second "Time Machine" Retro-Capture — snapshots the RAM-only circular buffer,
    /// transcribes what the user just said before pressing dictation, polishes, and inserts at cursor.
    private func triggerRetroCapture(model: AppModel) async {
        guard model.preferences.nextGenVoice.retroCaptureEnabled else {
            let shortcutLabel = model.preferences.nextGenVoice.retroCaptureHotkey.displayName
            showOverlay(
                text: "Enable Time Machine Retro-Capture in Settings → Dictation to use \(shortcutLabel).",
                styleName: "Retro-Capture Off",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 2.2)
            return
        }

        let target = insertionService.captureTarget()
        let needsRetroWAV = model.isServiceModeReady || model.preferences.asrProvider != .parakeetCoreMLANE
        let snapshot = retroCaptureMonitor.captureSnapshot(lastSeconds: 15.0, encodeWAV: needsRetroWAV)
        guard !snapshot.samples16kHz.isEmpty, snapshot.durationSeconds >= 0.35 else {
            showOverlay(
                text: "No recent audio buffered yet.",
                styleName: "Retro-Capture",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 1.5)
            return
        }

        let secondsLabel = String(format: "%.1fs", snapshot.durationSeconds)
        model.statusText = "Transcribing last \(secondsLabel)…"
        showOverlay(
            text: "Rewinding last \(secondsLabel)…",
            styleName: "Time Machine",
            theme: model.activeTheme
        )

        do {
            let rawText: String
            if model.isServiceModeReady {
                rawText = try await model.cloudTranscribe(
                    wavData: snapshot.wavData,
                    keyterms: model.preferences.dictionaryTerms
                )
            } else if model.preferences.asrProvider == .parakeetCoreMLANE {
                rawText = try await coreMLParakeet.transcribe(samples16kHz: snapshot.samples16kHz)
            } else {
                let provider: ASRProviderKind = model.preferences.asrProvider.isEngineBacked
                    ? model.preferences.asrProvider
                    : .parakeetTDTMLX
                do {
                    rawText = try await engineClient.transcribe(audio: snapshot.wavData, provider: provider).text
                } catch {
                    rawText = try await coreMLParakeet.transcribe(wavData: snapshot.wavData)
                }
            }

            let sanitizedRaw = TextInsertionEdit.sanitizedInsertionText(rawText)
            guard !sanitizedRaw.isEmpty else {
                showOverlay(text: "No speech found in last \(secondsLabel).", styleName: "Time Machine", theme: model.activeTheme)
                scheduleOverlayAutoHide(after: 1.6)
                return
            }

            let prosodyEnabled = model.preferences.nextGenVoice.prosodyPunctuationEnabled
            let activeMicProfile = model.activeMicVoiceProfile
            let retroSamples = snapshot.samples16kHz
            let prosody: ProsodyAnalysis? = prosodyEnabled
                ? await Task.detached(priority: .userInitiated) {
                    ProsodyAnalyzer.analyze(samples16kHz: retroSamples, profile: activeMicProfile)
                }.value
                : nil
            let codeSnap = model.preferences.nextGenVoice.codeSpeakEnabled
                ? await codeSpeakContext.currentSnapshot(for: target)
                : nil
            let ephemeralVocab = model.preferences.localStreamPolish.activeWindowVocabularyEnabled
                ? ActiveWindowContextReader.captureEphemeralVocabulary(for: target)
                : []
            let cleaned = await model.performLocalFastCleanup(
                rawTranscript: sanitizedRaw,
                style: model.preferences.style,
                ephemeralVocabulary: ephemeralVocab,
                prosodyAnalysis: prosody,
                codeSnapshot: codeSnap
            )
            let finalText = TextInsertionEdit.sanitizedInsertionText(cleaned.text)
            guard !finalText.isEmpty else {
                hideOverlay()
                return
            }

            retroCaptureMonitor.clearBuffer()
            try await insertionService.insert(finalText, target: target)
            model.statusText = "Retro-captured last \(secondsLabel)"
            commitOverlayAnimation(target: target, committedText: finalText)
            await model.recordDictationTranscript(
                rawText: sanitizedRaw,
                cleanedText: finalText,
                source: "retro_capture",
                durationMs: Int((snapshot.durationSeconds * 1000).rounded())
            )
        } catch {
            model.statusText = "Retro-capture failed"
            showOverlay(
                text: "Retro-capture failed: \(error.localizedDescription)",
                styleName: "Time Machine",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 2.2)
        }
    }

    /// The bubble action hotkeys share the push-to-talk modifiers, so if PTT is
    /// modifier-only the chord also started a recording. Discard it (no transcript)
    /// when an action fires. No-op when nothing is recording (e.g. key-chord PTT).
    private func abortDictationForBubbleAction(model: AppModel) {
        guard model.session.state == .listening else { return }
        pendingDictationFinishTask?.cancel()
        pendingDictationFinishTask = nil
        pendingAudioCaptureStartTask?.cancel()
        pendingAudioCaptureStartTask = nil
        dictationCaptureGeneration &+= 1
        dictationTriggerState.cancel()
        if audioCaptureHasStartedForSession {
            audioCapture.stop()   // stop capture, drop the audio without encoding WAV
            audioCaptureHasStartedForSession = false
        }
        backgroundAudioMuter.endDictationMute()
        streamingClient.cancel()
        cancelAppleSpeechIfNeeded()
        cancelDeepgramStreamIfNeeded()
        cancelLiveDraftIfNeeded()
        model.session.reset()
        insertionTarget = nil
        hideOverlay()
        commandModeController.resumeOpenMicIfActive()
        emberWalkieTalkieController.resumeAfterManualDictation()
        retroCaptureMonitor.setPaused(false, reason: .dictation)
    }

    private func handleDictationPressed(model: AppModel) {
        let now = Date.timeIntervalSinceReferenceDate
        let decision = dictationTriggerState.press(at: now)
        switch decision {
        case .startMomentary:
            dictationPressedAt = now
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            startDictation(model: model)
        case .startLatched:
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            if model.session.state != .listening {
                startDictation(model: model)
            }
            model.statusText = "Dictation latched"
            showOverlay(
                text: model.captionText,
                styleName: "Dictation latched",
                level: lastInputLevel,
                theme: model.activeTheme,
                anchorFrame: activeOverlayAnchor
            )
        case .finishLatched:
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            finishDictationNow()
        case .ignore:
            break
        }
    }

    private func handleDictationReleased(model: AppModel) {
        let now = Date.timeIntervalSinceReferenceDate
        guard dictationTriggerState.release(at: now) else {
            model.statusText = dictationTriggerState.mode == .latched ? "Dictation latched" : model.statusText
            return
        }

        // If the user held the hotkey to speak (>= 0.25s), this is push-to-talk rather
        // than the first tap of a double-tap latch — finish immediately with zero lag.
        let holdDuration = now - dictationPressedAt
        if holdDuration >= 0.25 {
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            finishDictationNow()
            return
        }

        pendingDictationFinishTask?.cancel()
        pendingDictationFinishTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(DictationTriggerState.doubleTapInterval * 1_000_000_000))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.finishDictationNow()
            }
        }
    }

    private func finishDictationNow() {
        streamingClient.finish()
        let sessionID = dictationSessionID
        activeFinishDictationTask?.cancel()
        activeFinishDictationTask = Task { [weak self] in
            await self?.finishDictation(sessionID: sessionID)
        }
    }

    private func handleMousePushToTalkPressed(model: AppModel) {
        guard model.session.state == .idle else { return }

        pendingDictationFinishTask?.cancel()
        pendingDictationFinishTask = nil
        dictationTriggerState.cancel()
        mousePushToTalkActive = true
        startDictation(model: model)
    }

    private func handleMousePushToTalkReleased(model: AppModel) {
        guard mousePushToTalkActive else { return }

        mousePushToTalkActive = false
        guard model.session.state == .listening else { return }
        finishDictationNow()
    }

    private func showTranscriptCache(model: AppModel) {
        guard model.session.state == .idle else { return }

        if transcriptCacheOverlay.isPresented {
            transcriptCacheOverlay.cancel()
            return
        }

        let target = insertionService.captureTarget()
        let anchor = NSEvent.mouseLocation
        let showPicker: ([EngineTranscriptRecord]) -> Void = { [weak self, weak model] transcripts in
            guard let self, let model else { return }
            let usableTranscripts = EngineTranscriptRecord.sortedNewestFirst(transcripts)
                .filter { !$0.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                .prefix(24)

            guard !usableTranscripts.isEmpty else {
                model.statusText = "No recent transcripts"
                self.showOverlay(text: "No recent transcripts", styleName: "Transcript Cache", theme: model.activeTheme)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.hideOverlay()
                }
                return
            }

            model.statusText = "Transcript cache"
            self.transcriptCacheOverlay.show(
                anchor: anchor,
                transcripts: Array(usableTranscripts),
                theme: model.activeTheme,
                appearanceMode: model.preferences.appearanceMode,
                onInsert: { [weak self, weak model] transcript in
                    guard let self, let model else { return }
                    Task {
                        await self.insertCachedTranscript(
                            transcript.displayText,
                            target: target,
                            model: model
                        )
                    }
                },
                onCancel: {
                    model.statusText = "Transcript cache cancelled"
                }
            )
        }

        if model.transcripts.isEmpty {
            Task { @MainActor [weak model] in
                guard let model else { return }
                await model.refreshTranscripts(updateStatus: false)
                showPicker(model.transcripts)
            }
        } else {
            showPicker(model.transcripts)
            // Silently refresh from engine in background without resetting the user's current selection.
            Task { @MainActor [weak self, weak model] in
                guard let self, let model else { return }
                await model.refreshTranscripts(updateStatus: false)
                if self.transcriptCacheOverlay.isPresented {
                    let latest = EngineTranscriptRecord.sortedNewestFirst(model.transcripts)
                        .filter { !$0.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .prefix(24)
                    self.transcriptCacheOverlay.updateTranscripts(Array(latest))
                }
            }
        }
    }

    private func showHotMenu(model: AppModel) {
        guard model.session.state == .idle else { return }
        if hotMenuTriggerState.mode == .latched, hotMenuOverlay.isPresented {
            cancelHotMenu(model: model, clearTriggerState: true)
            return
        }
        if !hotMenuOverlay.isPresented, hotMenuTriggerState.mode != nil {
            hotMenuTriggerState.finish()
        }

        let now = Date.timeIntervalSinceReferenceDate
        hotMenuPressedAt = now
        let mode = hotMenuTriggerState.press(at: now)
        hotMenuOverlay.show(
            center: NSEvent.mouseLocation,
            theme: model.activeTheme,
            mode: mode,
            llmCleanupEnabled: model.preferences.llmCleanupEnabled,
            activeAILabel: model.resolvedUnifiedAILabel,
            activeStyle: model.preferences.style,
            serviceModeEnabled: model.preferences.serviceMode.enabled,
            serviceModeSummary: model.serviceModeStatusSummary,
            asrProviderLabel: model.label(for: model.preferences.asrProvider),
            muteBackgroundAudioWhileDictating: model.preferences.muteBackgroundAudioWhileDictating,
            emberDelegationEnabled: model.preferences.emberDelegation.enabled,
            emberAvailable: model.preferences.emberDelegation.isConfigured || model.emberInfernoEnvironment.isEmberOrFuegoDetectedLocally,
            commandModeActive: commandModeController.isActive,
            liveTranslationEnabled: model.preferences.liveTranslationEnabled,
            activeLanguageCode: model.preferences.translationTargetLanguage,
            quickLanguages: model.preferences.translationQuickTargetLanguages,
            onConfirm: { [weak self, weak model] in
                guard let self, let model else { return }
                self.finishHotMenu(model: model, clearTriggerState: true)
            },
            onCancel: { [weak self, weak model] in
                guard let self, let model else { return }
                self.cancelHotMenu(model: model, clearTriggerState: true)
            }
        )
        model.statusText = mode == .latched ? "Hot menu latched" : "Hot menu"
    }

    private func releaseHotMenu(model: AppModel) {
        let now = Date.timeIntervalSinceReferenceDate
        // Quick tap (< 0.24s) on a single-key hotkey (like F13 or a macro button) latches the
        // Hot Menu open so it doesn't vanish immediately on key-up; holding >= 0.24s still acts
        // as hold-and-release radial selection.
        if !model.preferences.hotMenuHotkey.isModifierOnly,
           hotMenuTriggerState.mode == .momentary,
           now - hotMenuPressedAt < 0.24 {
            hotMenuTriggerState.latch()
            model.statusText = "Hot menu latched"
            return
        }

        guard hotMenuTriggerState.release(at: now) else {
            if hotMenuTriggerState.mode == .latched {
                model.statusText = "Hot menu latched"
            }
            return
        }

        finishHotMenu(model: model, clearTriggerState: false)
    }

    private func finishHotMenu(model: AppModel, clearTriggerState: Bool) {
        guard let command = hotMenuOverlay.finish() else {
            model.statusText = "Hot menu cancelled"
            if clearTriggerState {
                hotMenuTriggerState.finish()
            }
            return
        }

        if clearTriggerState {
            hotMenuTriggerState.finish()
        }
        executeHotMenuCommand(command, model: model)
    }

    private func executeHotMenuCommand(_ command: HotMenuCommand, model: AppModel) {
        switch command {
        case .action(let action):
            executeHotMenu(action, model: model)
        case .setLLMCleanupEnabled(let enabled):
            model.setLLMCleanupEnabled(enabled)
            showOverlay(
                text: enabled
                    ? "AI Cleanup On (\(model.resolvedUnifiedAILabel))"
                    : "AI Cleanup Off (Instant Raw)",
                styleName: "Cleanup",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 1.1, resetSession: false)
        case .setServiceModeEnabled(let enabled):
            model.setServiceModeEnabled(enabled)
            showOverlay(
                text: enabled
                    ? "Service Mode On (\(model.serviceModeStatusSummary))"
                    : "Local Mode (\(model.label(for: model.preferences.asrProvider)))",
                styleName: enabled ? "Cloud" : "Local",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 1.2, resetSession: false)
        case .setMuteBackgroundAudioWhileDictating(let enabled):
            model.setMuteBackgroundAudioWhileDictating(enabled)
            showOverlay(
                text: enabled ? "Mute Background Audio: On" : "Mute Background Audio: Off",
                styleName: "Audio",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 1.1, resetSession: false)
        case .setEmberDelegationEnabled(let enabled):
            model.setEmberDelegationEnabled(enabled)
            showOverlay(
                text: enabled ? "Ask AI → Ember" : "Ask AI → OmniCadence (\(model.resolvedUnifiedAILabel))",
                styleName: enabled ? "Ember" : "Ask AI",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 1.2, resetSession: false)
        case .toggleCommandMode:
            model.onToggleCommandMode?()
        case .selectTranslationLanguage(let code):
            model.selectQuickTranslationLanguage(code)
            let label = code.flatMap { InlineTranslationParser.languageInfo(forCode: $0)?.name } ?? "Off"
            showOverlay(
                text: code == nil ? "Translation Off" : "Translate → \(label)",
                styleName: "Translation",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 1.0, resetSession: false)
        }
    }

    private func cancelHotMenu(model: AppModel, clearTriggerState: Bool) {
        hotMenuOverlay.cancel()
        if clearTriggerState {
            hotMenuTriggerState.finish()
        }
        model.statusText = "Hot menu cancelled"
    }

    private func executeHotMenu(_ action: HotMenuAction, model: AppModel) {
        switch action {
        case .none, .selectionRewrite:
            model.statusText = "Hot menu cancelled"
        case .openConversation:
            onOpenConversationMode?()
            model.statusText = "Conversation mode"
        case .transcriptionMode:
            model.editorWorkspaceMode = .notes
            onOpenEditorNotes?()
            model.statusText = "Editor notes"
            showOverlay(
                text: "Editor Notes opened. Capture notes and draft documents from subject context.",
                styleName: "Notes",
                theme: model.activeTheme
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.hideOverlay()
            }
        case .askAI:
            onOpenAskAI?()
            model.statusText = "Ask AI mode"
            showOverlay(
                text: "Ask AI opened. Add files, subjects, or conversations as context.",
                styleName: "Ask AI",
                theme: model.activeTheme
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.hideOverlay()
            }
        case .dictation:
            model.statusText = "Dictation mode"
            showOverlay(
                text: "Hold \(model.preferences.dictationHotkey.displayName) to dictate.",
                styleName: "Dictation",
                theme: model.activeTheme
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.hideOverlay()
            }
        case .toggleTranslation:
            model.setLiveTranslationEnabled(!model.preferences.liveTranslationEnabled)
            showTranslationStateOverlay(model: model)
        case .translationOff:
            model.setLiveTranslationEnabled(false)
            showTranslationStateOverlay(model: model)
        case .translationOn:
            model.setLiveTranslationEnabled(true)
            showTranslationStateOverlay(model: model)
        case .cycleTranslationLanguage:
            model.cycleQuickTranslationTargetLanguage()
            showOverlay(text: model.statusText, styleName: "Language", theme: model.activeTheme)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.hideOverlay()
            }
        case .translationQuickTarget1, .translationQuickTarget2, .translationQuickTarget3, .translationQuickTarget4:
            if let slot = action.quickTranslationTargetSlot {
                model.selectQuickTranslationTargetLanguage(slot: slot)
            }
            showOverlay(text: model.statusText, styleName: "Language", theme: model.activeTheme)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.hideOverlay()
            }
        case .cycleStyle:
            model.cycleStyle()
            showOverlay(text: model.statusText, styleName: model.preferences.style.displayName, theme: model.activeTheme)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.hideOverlay()
            }
        case .styleNeutral, .styleProfessional, .styleConcise, .styleExpanded, .styleRaw:
            if let style = action.styleProfile {
                model.setStyle(style)
            }
            showOverlay(text: model.statusText, styleName: model.preferences.style.displayName, theme: model.activeTheme)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.hideOverlay()
            }
        case .cycleASRProvider:
            model.cycleASRProvider()
            showOverlay(text: model.statusText, styleName: "Model", theme: model.activeTheme)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                self?.hideOverlay()
            }
        case .openDashboard:
            onOpenControlPanel?()
            Task { @MainActor in
                await model.refreshEngineStatus()
            }
            model.statusText = "Engine status opened"
        }
    }

    private func showTranslationStateOverlay(model: AppModel) {
        let target = model.translationLanguageLabel(
            for: model.preferences.translationTargetLanguage,
            in: model.translationTargetLanguageOptions
        )
        showOverlay(
            text: model.preferences.liveTranslationEnabled ? "Translating to \(target)" : "Translation off",
            styleName: "Translation",
            theme: model.activeTheme
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            self?.hideOverlay()
        }
    }

    private func cancelAppleSpeechIfNeeded() {
        if #available(macOS 26.0, *), let session = appleSpeechSession as? AppleSpeechTranscriber {
            session.cancel()
        }
        appleSpeechSession = nil
        activeDictationUsesAppleSpeech = false
    }

    private func cancelDeepgramStreamIfNeeded() {
        deepgramStreamingSession?.cancel()
        deepgramStreamingSession = nil
        activeDictationUsesDeepgram = false
        audioCapture.onPCM16Chunk = nil
    }

    /// Starts a native SpeechAnalyzer session: partials drive the same caption
    /// path as engine streaming; audio chunks bypass the engine entirely.
    private func startAppleSpeechSession(model: AppModel, sampleRate: Double) throws {
        guard #available(macOS 26.0, *) else {
            struct AppleSpeechUnsupported: LocalizedError {
                var errorDescription: String? { "Apple Speech requires macOS 26 or later" }
            }
            throw AppleSpeechUnsupported()
        }

        let session = AppleSpeechTranscriber()
        appleSpeechSession = session
        session.onPartial = { [weak self] text in
            Task { @MainActor [weak self] in
                guard let self, let model = self.model else { return }
                guard model.session.state == .listening else { return }
                let displayText = await LocalDictationCleanupService.polishLivePartial(
                    text,
                    polishConfig: model.preferences.localStreamPolish,
                    dictionaryTerms: model.preferences.dictionaryTerms,
                    dictionaryEntries: model.preferences.dictionaryEntries,
                    ephemeralVocabulary: self.activeSessionEphemeralVocabulary
                )
                guard !displayText.isEmpty, model.session.state == .listening else { return }
                model.session.receivePartial(displayText)
                self.updateLiveDraft(with: displayText)
                model.captionText = displayText
                self.showOverlay(
                    text: displayText,
                    styleName: model.preferences.style.displayName,
                    level: self.lastInputLevel,
                    anchorFrame: self.activeOverlayAnchor
                )
            }
        }
        audioCapture.onPCMChunk = { data in
            session.append(pcm: data)
        }
        Task {
            do {
                try await session.start(locale: Locale.current, captureSampleRate: sampleRate)
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, let model = self.model else { return }
                    guard model.session.state == .listening else { return }
                    model.session.fail("Apple Speech failed: \(error.localizedDescription)")
                    model.statusText = "Apple Speech unavailable"
                    self.audioCapture.stop()
                    self.backgroundAudioMuter.endDictationMute()
                    self.dictationTriggerState.cancel()
                    self.cancelAppleSpeechIfNeeded()
                    self.cancelLiveDraftIfNeeded()
                    self.hideOverlay()
                }
            }
        }
    }

    /// Final transcript for the just-finished dictation: Deepgram (Service Mode),
    /// native Apple Speech, CoreML ANE Parakeet, or the local engine.
    private func transcribeFinishedDictation(
        audio: Data,
        samples16kHz: [Float],
        model: AppModel
    ) async throws -> TranscribeResult {
        if activeDictationUsesDeepgram {
            let session = deepgramStreamingSession
            deepgramStreamingSession = nil
            activeDictationUsesDeepgram = false
            audioCapture.onPCM16Chunk = nil

            let streamed = (await session?.finish() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !streamed.isEmpty {
                return TranscribeResult(text: streamed, provider: model.preferences.asrProvider)
            }
            let restText = try await model.cloudTranscribe(
                wavData: audio,
                keyterms: model.preferences.dictionaryTerms + activeSessionEphemeralVocabulary
            )
            return TranscribeResult(text: restText, provider: model.preferences.asrProvider)
        }
        if activeDictationUsesAppleSpeech, #available(macOS 26.0, *),
           let session = appleSpeechSession as? AppleSpeechTranscriber {
            defer {
                appleSpeechSession = nil
                activeDictationUsesAppleSpeech = false
            }
            let text = try await session.finish()
            return TranscribeResult(text: text, provider: .appleSpeech)
        }
        if activeDictationUsesCoreMLParakeet {
            defer {
                activeDictationUsesCoreMLParakeet = false
                lastCoreMLPartial = nil
                lastCoreMLPartialSampleCount16kHz = 0
            }
            // Always run a final full-utterance ANE pass (~40-70 ms) rather than reusing a
            // mid-speech live partial, which lacks trailing silence context and can clip the
            // last word or syllable.
            let text: String
            let biasTerms = activeSessionEphemeralVocabulary + model.preferences.dictionaryTerms
            if !samples16kHz.isEmpty {
                return try await coreMLParakeet.transcribeTimed(
                    samples16kHz: samples16kHz,
                    contextBiasTerms: biasTerms
                )
            } else {
                let raw = try await coreMLParakeet.transcribe(wavData: audio)
                text = biasTerms.isEmpty ? raw : ContextualTermTrie(terms: biasTerms).snapTranscript(raw)
            }
            return TranscribeResult(text: text, provider: .parakeetCoreMLANE)
        }
        if activeDictationUsesLfm3Omni {
            defer {
                activeDictationUsesLfm3Omni = false
            }
            let audioBase64 = await Task.detached(priority: .userInitiated) {
                audio.base64EncodedString()
            }.value
            if model.preferences.liveTranslationEnabled {
                let targetLanguage = model.translationLanguageLabel(
                    for: model.preferences.translationTargetLanguage,
                    in: model.translationTargetLanguageOptions
                )
                let translated = try await engineClient.omniTranslate(
                    OmniTranslateRequest(
                        audioBase64: audioBase64,
                        sourceLanguage: "auto",
                        targetLanguage: targetLanguage
                    )
                )
                activeDictationLfm3AlreadyPolished = true
                activeDictationLfm3AlreadyTranslated = true
                return TranscribeResult(text: translated.text, provider: model.preferences.asrProvider)
            }
            let targetAppName = insertionTarget?.application?.localizedName
                ?? insertionTarget?.application?.bundleIdentifier
                ?? ""
            let activeStyle = cleanupStyle(for: insertionTarget, preferredStyle: model.preferences.style)
            let vocab = Array(
                Set(model.preferences.dictionaryTerms + activeSessionEphemeralVocabulary)
            ).sorted()
            let dictated = try await engineClient.omniDictate(
                OmniDictateRequest(
                    audioBase64: audioBase64,
                    style: activeStyle.rawValue,
                    vocabulary: vocab,
                    appContext: targetAppName
                )
            )
            activeDictationLfm3AlreadyPolished = activeStyle != .raw
            activeDictationLfm3AlreadyTranslated = false
            return TranscribeResult(text: dictated.text, provider: model.preferences.asrProvider)
        }
        return try await engineClient.transcribe(audio: audio, provider: model.preferences.asrProvider)
    }

    private func refreshDeckDictationStatus() {
        guard let model else { return }
        let phase: DeckDictationStatusPublisher.Phase
        switch model.session.state {
        case .idle:
            phase = model.microphoneAuthorized && model.accessibilityTrusted ? .ready : .unavailable
        case .listening:
            if transcribingDictationSessionID == dictationSessionID { phase = .transcribing }
            else { phase = audioCaptureHasStartedForSession ? .listening : .starting }
        case .cleaning, .inserting:
            phase = .processing
        case .failed:
            phase = .unavailable
        }
        deckDictationStatus.publish(phase)
        publishCadenceMqttState(phase: phase)
    }

    private func cadenceShortLLMLabel(for route: UnifiedAIRoute) -> String {
        switch route {
        case .auto:
            return "AUTO"
        case .localMLX:
            return "LOCAL MLX"
        case .agent(let agentID):
            let lower = agentID.lowercased()
            if lower.contains("claude") { return "CLAUDE" }
            if lower.contains("gemini") || lower.contains("antigravity") { return "GEMINI" }
            if lower.contains("codex") { return "CODEX" }
            if lower.contains("copilot") { return "COPILOT" }
            if lower.contains("kimi") { return "KIMI" }
            return agentID.uppercased()
        case .textLLM(let provider):
            switch provider {
            case .claude: return "CLAUDE"
            case .codex, .openAI: return "CODEX"
            case .githubCopilot: return "COPILOT"
            case .openRouter: return "OPENROUTER"
            case .custom: return "CUSTOM"
            }
        }
    }

    private func resolveDeckLLMTarget(_ target: String, model: AppModel) -> UnifiedAIRoute {
        switch target.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
        case "AUTO":
            return .auto
        case "LOCAL MLX", "MLX", "LOCAL":
            return .localMLX
        case "CLAUDE":
            return model.preferences.textLLMConfiguration(for: TextLLMProviderKind.claude).isConfigured
                ? .textLLM(provider: .claude)
                : .agent(agentID: "claude")
        case "GEMINI":
            return .agent(agentID: "gemini")
        case "CODEX", "OPENAI":
            return model.preferences.textLLMConfiguration(for: TextLLMProviderKind.codex).isConfigured
                ? .textLLM(provider: .codex)
                : .agent(agentID: "codex")
        case "COPILOT":
            return .textLLM(provider: .githubCopilot)
        case "KIMI":
            return .agent(agentID: "kimi")
        default:
            return .auto
        }
    }

    private func publishCadenceMqttState(phase: DeckDictationStatusPublisher.Phase) {
        guard let model else { return }
        let llmLabel = cadenceShortLLMLabel(for: model.preferences.defaultAIRoute)
        let listening = phase == .listening || phase == .starting
        let status: String
        switch phase {
        case .starting: status = "STARTING..."
        case .listening: status = "LISTENING"
        case .transcribing: status = "TRANSCRIBING"
        case .processing: status = "POLISHING"
        case .ready: status = "VOICE + LLM"
        case .unavailable: status = "CHECK PERMS"
        }
        cadenceMqttBridge.publishState(
            llmTarget: llmLabel,
            listening: listening,
            status: status,
            phase: phase.rawValue
        )
    }

    private func handleCadenceDeckCommand(_ cmd: CadenceDeckCommand) {
        guard let model else { return }
        switch cmd.action.lowercased() {
        case "ptt_start":
            guard model.session.state == .idle else { return }
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            dictationTriggerState.cancel()
            mqttPushToTalkActive = true
            startDictation(model: model)
        case "ptt_stop":
            guard mqttPushToTalkActive || model.session.state == .listening else { return }
            mqttPushToTalkActive = false
            guard model.session.state == .listening else { return }
            finishDictationNow()
        case "toggle_listen":
            if model.session.state == .listening {
                mqttPushToTalkActive = false
                finishDictationNow()
            } else if model.session.state == .idle {
                pendingDictationFinishTask?.cancel()
                pendingDictationFinishTask = nil
                dictationTriggerState.cancel()
                startDictation(model: model)
            }
        case "select_route":
            let target = cmd.llmTarget ?? "AUTO"
            let route = resolveDeckLLMTarget(target, model: model)
            model.setDefaultAIRoute(route)
            showOverlay(
                text: "AI Route → \(model.unifiedAIRouteLabel(route))",
                styleName: "LLM Router",
                theme: model.activeTheme
            )
            scheduleOverlayAutoHide(after: 1.1, resetSession: false)
            refreshDeckDictationStatus()
        case "ask_ai":
            if let target = cmd.llmTarget, !target.isEmpty {
                let route = resolveDeckLLMTarget(target, model: model)
                if model.preferences.defaultAIRoute != route {
                    model.setDefaultAIRoute(route)
                }
            }
            executeHotMenu(.askAI, model: model)
            refreshDeckDictationStatus()
        case "rewrite":
            if let toggleCommand = model.onToggleCommandMode {
                toggleCommand()
            } else {
                executeHotMenu(.askAI, model: model)
            }
        case "translate":
            executeHotMenu(.toggleTranslation, model: model)
        case "style":
            executeHotMenu(.cycleStyle, model: model)
        case "dashboard":
            executeHotMenu(.openDashboard, model: model)
        case "conversation":
            executeHotMenu(.openConversation, model: model)
        case "cancel":
            mqttPushToTalkActive = false
            abortDictationForBubbleAction(model: model)
            voiceMacroExecutor.stopSpeaking()
            hideOverlay()
            refreshDeckDictationStatus()
        default:
            break
        }
    }

    private func startDictation(model: AppModel) {
        // Cancel any previous in-flight cleanup/transcription task or silent upgrade so a slow
        // prior dictation can never wake up late and paste stale text over this dictation.
        activeFinishDictationTask?.cancel()
        activeFinishDictationTask = nil
        silentUpgradeTask?.cancel()
        silentUpgradeTask = nil
        dictationSessionID &+= 1
        let startedSessionID = dictationSessionID
        dictationStartedAt = Date.timeIntervalSinceReferenceDate
        transcribingDictationSessionID = nil

        retroCaptureMonitor.setPaused(true, reason: .dictation)
        if commandModeController.isActive {
            commandModeController.pauseOpenMicForManualDictation()
        }
        if emberWalkieTalkieController.isActive {
            emberWalkieTalkieController.pauseForManualDictation()
        }
        insertionTarget = lockedInsertionTarget ?? insertionService.captureTarget()
        activeSessionEphemeralVocabulary = []
        if model.preferences.localStreamPolish.activeWindowVocabularyEnabled {
            let vocabTarget = insertionTarget
            // Defer AX window vocabulary capture off the synchronous press critical path so
            // mic capture starts immediately while vocabulary populates during speech.
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.dictationSessionID == startedSessionID else { return }
                let terms = ActiveWindowContextReader.captureEphemeralVocabulary(for: vocabTarget)
                guard !terms.isEmpty, self.dictationSessionID == startedSessionID else { return }
                self.activeSessionEphemeralVocabulary = terms
            }
        }
        activeSessionCodeSnapshot = model.preferences.nextGenVoice.codeSpeakEnabled
            ? codeSpeakContext.prepareSnapshot(for: insertionTarget)
            : nil
        liveDraft = model.preferences.liveDraftInsertionEnabled
            ? insertionService.beginLiveDraft(target: insertionTarget)
            : nil
        model.session.pressHotkey()
        model.captionText = ""
        model.statusText = "Listening"
        lastInputLevel = 0
        lastLevelOverlayUpdate = .distantPast
        showOverlay(
            text: "",
            styleName: model.preferences.style.displayName,
            level: 0,
            anchorFrame: activeOverlayAnchor
        )

        streamingClient.setOnUpdate { [weak self] update in
            Task { @MainActor [weak self] in
                guard let self, let model = self.model else { return }
                guard model.session.state == .listening else { return }
                let displayText = TextInsertionEdit.sanitizedInsertionText(update.text)
                if !update.isFinal {
                    model.session.receivePartial(displayText)
                    self.updateLiveDraft(with: displayText)
                }
                model.captionText = displayText
                self.showOverlay(
                    text: displayText,
                    styleName: model.preferences.style.displayName,
                    level: self.lastInputLevel,
                    anchorFrame: self.activeOverlayAnchor
                )
            }
        }
        let usesDeepgram = model.isServiceModeReady
        let usesAppleSpeech = !usesDeepgram && model.preferences.asrProvider == .appleSpeech
        let usesCoreMLParakeet = !usesDeepgram && model.preferences.asrProvider == .parakeetCoreMLANE
        let usesLfm3Omni = !usesDeepgram && model.preferences.asrProvider.isLfm3OmniFamily
        activeDictationUsesDeepgram = usesDeepgram
        activeDictationUsesAppleSpeech = usesAppleSpeech
        activeDictationUsesCoreMLParakeet = usesCoreMLParakeet
        activeDictationUsesLfm3Omni = usesLfm3Omni
        activeDictationLfm3AlreadyPolished = false
        activeDictationLfm3AlreadyTranslated = false
        audioCapture.onPCM16Chunk = nil
        if !usesDeepgram && model.preferences.asrProvider.requiresPythonLegacyRuntime {
            audioCapture.onPCMChunk = { [weak self] data in
                self?.streamingClient.sendPCMFloat32(data)
            }
        } else {
            audioCapture.onPCMChunk = nil
        }
        audioCapture.onLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                self?.updateInputLevel(level)
            }
        }

        do {
            let sampleRate = audioCapture.inputSampleRate(deviceUID: model.preferences.microphoneID)
            if usesDeepgram, let dgSession = model.makeCloudStreamingSession() {
                let cloudLabel = model.cloudTranscriptionShortLabel
                dgSession.onPartial = { [weak self] text in
                    Task { @MainActor [weak self] in
                        guard let self, let model = self.model else { return }
                        guard model.session.state == .listening else { return }
                        let displayText = await LocalDictationCleanupService.polishLivePartial(
                            text,
                            polishConfig: model.preferences.localStreamPolish,
                            dictionaryTerms: model.preferences.dictionaryTerms,
                            dictionaryEntries: model.preferences.dictionaryEntries,
                            ephemeralVocabulary: self.activeSessionEphemeralVocabulary
                        )
                        guard !displayText.isEmpty, model.session.state == .listening else { return }
                        model.session.receivePartial(displayText)
                        self.updateLiveDraft(with: displayText)
                        model.captionText = displayText
                        self.showOverlay(
                            text: displayText,
                            styleName: "\(cloudLabel) · \(model.preferences.style.displayName)",
                            level: self.lastInputLevel,
                            anchorFrame: self.activeOverlayAnchor
                        )
                    }
                }
                try dgSession.start(
                    sampleRate: Int(sampleRate.rounded()),
                    diarize: false,
                    keyterms: model.preferences.dictionaryTerms + activeSessionEphemeralVocabulary
                )
                deepgramStreamingSession = dgSession
                audioCapture.onPCM16Chunk = { [weak dgSession] pcm16Data in
                    dgSession?.sendPCM16(pcm16Data)
                }
            } else if usesDeepgram {
                // Cloud vendor set to transcribe once on release (OpenAI, Live Streaming off).
                streamingClient.cancel()
            } else if usesAppleSpeech {
                try startAppleSpeechSession(model: model, sampleRate: Double(sampleRate))
            } else if usesCoreMLParakeet {
                Task { [coreMLParakeet] in
                    try? await coreMLParakeet.prepareIfNeeded()
                }
            } else if usesLfm3Omni {
                streamingClient.cancel()
            } else if model.preferences.asrProvider.requiresPythonLegacyRuntime {
                streamingClient.connect(
                    provider: model.preferences.asrProvider,
                    sampleRate: sampleRate,
                    translation: streamingTranslationConfiguration(for: model)
                )
            } else {
                streamingClient.cancel()
            }
            let cueDuration = recordingCuePlayer.playStartCue(preferences: model.preferences)
            pendingAudioCaptureStartTask?.cancel()
            pendingAudioCaptureStartTask = nil
            dictationCaptureGeneration &+= 1
            let generation = dictationCaptureGeneration
            audioCaptureHasStartedForSession = false

            let gainBoost = model.activeMicVoiceProfile?.recommendedGainBoost ?? 1.0
            let delaySeconds = cueDuration > 0.005 ? min(cueDuration + 0.03, 0.28) : 0.0
            pendingAudioCaptureStartTask = Task { @MainActor [weak self, weak model] in
                if delaySeconds > 0 {
                    do {
                        try await Task.sleep(for: .seconds(delaySeconds))
                    } catch {
                        return
                    }
                }
                guard !Task.isCancelled, let self, let model else { return }
                self.pendingAudioCaptureStartTask = nil
                guard self.dictationCaptureGeneration == generation,
                      model.session.state == .listening else {
                    return
                }
                do {
                    if model.preferences.muteBackgroundAudioWhileDictating {
                        self.backgroundAudioMuter.beginDictationMute()
                    }
                    _ = try await self.audioCapture.startAsync(
                        deviceUID: model.preferences.microphoneID,
                        gainBoost: gainBoost
                    )
                    guard !Task.isCancelled,
                          self.dictationCaptureGeneration == generation,
                          model.session.state == .listening else {
                        self.audioCapture.stop()
                        self.backgroundAudioMuter.endDictationMute()
                        return
                    }
                    self.audioCaptureHasStartedForSession = true
                    let appLabel = self.insertionTarget?.application?.localizedName
                        ?? self.insertionTarget?.application?.bundleIdentifier
                    DataPathMonitor.shared.beginEarsCapture(
                        provider: model.preferences.asrProvider.displayName,
                        targetApp: appLabel
                    )
                    if usesCoreMLParakeet {
                        self.startCoreMLParakeetLivePartials(model: model)
                    }
                } catch is CancellationError {
                    self.backgroundAudioMuter.endDictationMute()
                } catch {
                    self.backgroundAudioMuter.endDictationMute()
                    self.coreMLPartialTask?.cancel()
                    self.coreMLPartialTask = nil
                    model.session.fail("Microphone failed: \(error.localizedDescription)")
                    model.statusText = "Microphone failed"
                    self.dictationTriggerState.cancel()
                    self.pendingDictationFinishTask?.cancel()
                    self.pendingDictationFinishTask = nil
                    self.streamingClient.cancel()
                    self.cancelAppleSpeechIfNeeded()
                    self.cancelDeepgramStreamIfNeeded()
                    self.cancelLiveDraftIfNeeded()
                    self.hideOverlay()
                    self.commandModeController.resumeOpenMicIfActive()
                    self.emberWalkieTalkieController.resumeAfterManualDictation()
                    self.retroCaptureMonitor.setPaused(false, reason: .dictation)
                }
            }
        } catch {
            backgroundAudioMuter.endDictationMute()
            pendingAudioCaptureStartTask?.cancel()
            pendingAudioCaptureStartTask = nil
            dictationCaptureGeneration &+= 1
            audioCaptureHasStartedForSession = false
            coreMLPartialTask?.cancel()
            coreMLPartialTask = nil
            model.session.fail("Microphone failed: \(error.localizedDescription)")
            model.statusText = "Microphone failed"
            dictationTriggerState.cancel()
            pendingDictationFinishTask?.cancel()
            pendingDictationFinishTask = nil
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            cancelDeepgramStreamIfNeeded()
            cancelLiveDraftIfNeeded()
            hideOverlay()
            commandModeController.resumeOpenMicIfActive()
            emberWalkieTalkieController.resumeAfterManualDictation()
            retroCaptureMonitor.setPaused(false, reason: .dictation)
        }
    }

    private func streamingTranslationConfiguration(for model: AppModel) -> TranslationStreamConfiguration? {
        guard model.preferences.liveTranslationEnabled else {
            return nil
        }
        return TranslationStreamConfiguration(
            provider: model.preferences.translationProvider,
            sourceLanguage: model.preferences.translationSourceLanguage,
            targetLanguage: model.preferences.translationTargetLanguage,
            modelPath: model.effectiveTranslationModelPath()
        )
    }

    private func finishDictation(sessionID: UInt64) async {
        guard let model else {
            if dictationSessionID == sessionID {
                insertionTarget = nil
            }
            return
        }
        // Snapshot target, live draft & ephemeral active-window vocabulary immediately so a
        // subsequent dictation can never share or mutate this session's state.
        let capturedTarget = insertionTarget
        var capturedLiveDraft = liveDraft
        let capturedEphemeralVocabulary = activeSessionEphemeralVocabulary
        let capturedCodeSnapshot = activeSessionCodeSnapshot
        if dictationSessionID == sessionID {
            insertionTarget = nil
            liveDraft = nil
            activeSessionEphemeralVocabulary = []
            activeSessionCodeSnapshot = nil
        }

        defer {
            if dictationSessionID == sessionID {
                activeSessionEphemeralVocabulary = []
                activeSessionCodeSnapshot = nil
                backgroundAudioMuter.endDictationMute()
                pendingAudioCaptureStartTask?.cancel()
                pendingAudioCaptureStartTask = nil
                dictationCaptureGeneration &+= 1
                transcribingDictationSessionID = nil
                audioCaptureHasStartedForSession = false
                coreMLPartialTask?.cancel()
                coreMLPartialTask = nil
                pendingDictationFinishTask = nil
                activeFinishDictationTask = nil
                refreshDeckDictationStatus()
                commandModeController.resumeOpenMicIfActive()
                emberWalkieTalkieController.resumeAfterManualDictation()
                retroCaptureMonitor.setPaused(false, reason: .dictation)
            }
        }

        coreMLPartialTask?.cancel()
        coreMLPartialTask = nil

        // User released push-to-talk before the brief start cue finished (ultra-short tap).
        if pendingAudioCaptureStartTask != nil || !audioCaptureHasStartedForSession {
            pendingAudioCaptureStartTask?.cancel()
            pendingAudioCaptureStartTask = nil
            dictationCaptureGeneration &+= 1
            backgroundAudioMuter.endDictationMute()
            recordingCuePlayer.playEmptyCue(preferences: model.preferences)
            model.session.reset()
            model.statusText = "No speech detected"
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            cancelDeepgramStreamIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            hideOverlay()
            return
        }

        let audio: Data
        let samples16kHz: [Float]
        do {
            let needsWAVPayload = !activeDictationUsesCoreMLParakeet && !activeDictationUsesAppleSpeech
            let needs16kHz = activeDictationUsesCoreMLParakeet
                || model.preferences.nextGenVoice.prosodyPunctuationEnabled
                || model.preferences.nextGenVoice.speechPhrasing != .off
            let captured = try await audioCapture.stopCapturingAudioAsync(
                encodeWAV: needsWAVPayload,
                resample16kHz: needs16kHz
            )
            audio = captured.wavData
            samples16kHz = captured.samples16kHz
            transcribingDictationSessionID = sessionID
            audioCaptureHasStartedForSession = false
            DataPathMonitor.shared.endEarsCapture(sampleCount16k: samples16kHz.count)
            backgroundAudioMuter.endDictationMute()
            recordingCuePlayer.playStopCue(preferences: model.preferences)
            model.statusText = "Transcribing"
            showOverlay(
                text: "Transcribing...",
                styleName: model.preferences.style.displayName,
                level: 0,
                anchorFrame: activeOverlayAnchor
            )
        } catch {
            backgroundAudioMuter.endDictationMute()
            recordingCuePlayer.playEmptyCue(preferences: model.preferences)
            model.session.fail("Audio capture failed: \(error.localizedDescription)")
            model.statusText = "Audio capture failed"
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            cancelDeepgramStreamIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            hideOverlay()
            return
        }

        let transcript: TranscribeResult
        do {
            transcript = try await transcribeFinishedDictation(audio: audio, samples16kHz: samples16kHz, model: model)
        } catch {
            guard !Task.isCancelled, dictationSessionID == sessionID else { return }
            recordingCuePlayer.playEmptyCue(preferences: model.preferences)
            let message = model.transcriptionFailureMessage(for: error)
            model.session.fail("Transcription failed: \(message)")
            model.statusText = message
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            showOverlay(text: message, styleName: "Transcription failed", level: 0, anchorFrame: activeOverlayAnchor)
            scheduleOverlayAutoHide(after: 2.2)
            Task { @MainActor [weak model] in
                await model?.refreshProviderAndModelStatus()
            }
            return
        }

        guard !Task.isCancelled, dictationSessionID == sessionID else { return }

        let rawTranscript = TextInsertionEdit.sanitizedInsertionText(transcript.text)
        guard !rawTranscript.isEmpty else {
            recordingCuePlayer.playEmptyCue(preferences: model.preferences)
            model.session.reset()
            model.statusText = "No speech detected"
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            showOverlay(
                text: "No speech detected",
                styleName: model.preferences.style.displayName,
                level: 0,
                anchorFrame: activeOverlayAnchor
            )
            scheduleOverlayAutoHide(after: 1.2)
            return
        }

        // 1. Command Mode enter / exit / execution via cua-driver MCP
        if let directive = CommandModeVoiceParser.parse(rawTranscript) {
            model.session.reset()
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            hideOverlay()
            switch directive {
            case .enter(let initialCommand):
                await commandModeController.enter(model: model, initialCommand: initialCommand)
            case .exit:
                commandModeController.exit(model: model)
            }
            return
        }

        if commandModeController.isActive {
            model.session.reset()
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            overlay.commitAndHide(mode: model.activeTheme.commitAnimationMode)
            await commandModeController.execute(spokenCommand: rawTranscript, model: model)
            commandModeController.resumeOpenMicIfActive()
            return
        }

        // 1a. Continuous Hands-Free Ember Walkie-Talkie Mode (#7: "walkie talkie with ember", "voice chat with ember", …)
        if let walkieDirective = EmberWalkieTalkieParser.parse(
            rawTranscript,
            isLoopActive: emberWalkieTalkieController.isActive
        ) {
            model.session.reset()
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            hideOverlay()
            switch walkieDirective {
            case .start(let initialPrompt):
                await emberWalkieTalkieController.start(model: model, initialPrompt: initialPrompt)
            case .stop:
                emberWalkieTalkieController.stop(model: model)
            case .cancelSpeech:
                break
            }
            return
        }

        // 1b. Voice summon for the Ember agent ("Ember", "Call Ember", "Talk to Ember", …)
        if let emberSummon = EmberVoiceCommandParser.parse(rawTranscript) {
            model.session.reset()
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            showOverlay(
                text: emberSummon.initialMessage == nil ? "Opening Ember…" : "Calling Ember…",
                styleName: "Ember",
                level: 0,
                anchorFrame: activeOverlayAnchor
            )
            let summary = await model.summonEmber(initialMessage: emberSummon.initialMessage)
            showOverlay(
                text: summary,
                styleName: "Ember",
                level: 0,
                anchorFrame: activeOverlayAnchor
            )
            scheduleOverlayAutoHide(after: summary.contains("isn't installed") ? 2.6 : 1.4)
            return
        }

        // 2. Route "ask <agent> …" (and follow-ups / actions while the bubble is open)
        // to Ask AI instead of typing the transcript.
        if askController.handle(transcript: rawTranscript, captureTarget: capturedTarget) {
            model.session.reset()
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            hideOverlay()
            return
        }

        // 2b. Chained Voice Action Macros ("Pipeline Snippets", #6)
        if model.preferences.nextGenVoice.voiceActionMacrosEnabled,
           let matchedMacro = VoiceActionMacroParser.match(
               rawTranscript,
               in: model.preferences.nextGenVoice.voiceActionMacros
           )
        {
            model.session.reset()
            streamingClient.cancel()
            cancelAppleSpeechIfNeeded()
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
            }
            showOverlay(
                text: "Running \(matchedMacro.macro.name)…",
                styleName: "Voice Macro",
                level: 0,
                anchorFrame: activeOverlayAnchor
            )
            let outcome = await voiceMacroExecutor.execute(
                matchedMacro,
                target: capturedTarget,
                insertionService: insertionService,
                model: model
            ) { [weak self] stepStatus in
                guard let self else { return }
                self.showOverlay(
                    text: stepStatus,
                    styleName: matchedMacro.macro.name,
                    level: 0,
                    anchorFrame: self.activeOverlayAnchor
                )
            }
            model.statusText = outcome.summary
            showOverlay(
                text: outcome.summary,
                styleName: outcome.failed ? "Macro Failed" : "Macro Done",
                level: 0,
                anchorFrame: activeOverlayAnchor
            )
            scheduleOverlayAutoHide(after: outcome.failed ? 2.6 : 1.8)
            return
        }

        // 3. Voice Snippets & Dynamic Macros
        if !model.preferences.voiceSnippets.isEmpty {
            let needsClipboard = model.preferences.voiceSnippets.contains { $0.expansion.contains("{{clipboard}}") }
            let clipboardString = needsClipboard ? (NSPasteboard.general.string(forType: .string) ?? "") : ""
            if let expandedSnippet = VoiceSnippetExpander.expand(
                rawTranscript,
                snippets: model.preferences.voiceSnippets,
                clipboardText: clipboardString
            ) {
                model.session.releaseHotkey(finalTranscript: rawTranscript)
                model.session.finishCleanup(expandedSnippet)
                await insertFinalText(
                    expandedSnippet,
                    target: capturedTarget,
                    liveDraft: &capturedLiveDraft,
                    sessionID: sessionID,
                    model: model,
                    successStatus: "Snippet inserted",
                    learnable: false
                )
                return
            }
        }

        // 4. Highlight & Transform ("Voice Edit Mode") when text is selected
        let selectedText = capturedTarget?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if model.preferences.voiceEditSelectionEnabled,
           VoiceEditDetector.isEditInstruction(rawTranscript, hasSelectedText: !selectedText.isEmpty) {
            model.session.releaseHotkey(finalTranscript: rawTranscript)
            model.statusText = "Transforming selection…"
            showOverlay(text: "Transforming selection…", styleName: "Voice Edit", level: 0, anchorFrame: activeOverlayAnchor)
            if let transformed = await model.transformSelectedText(selectedText, instruction: rawTranscript) {
                guard !Task.isCancelled, dictationSessionID == sessionID else { return }
                model.session.finishCleanup(transformed)
                await insertFinalText(
                    transformed,
                    target: capturedTarget,
                    liveDraft: &capturedLiveDraft,
                    sessionID: sessionID,
                    model: model,
                    successStatus: "Selection updated",
                    learnable: false
                )
                return
            }
            guard !Task.isCancelled, dictationSessionID == sessionID else { return }
        }

        // 4.5 Modular System Graph Router (user-editable Logic Router -> Translator / Save Memory / Outputs)
        let graphPlan = ModularGraphEvaluator.evaluate(
            text: rawTranscript,
            graph: model.preferences.nextGenVoice.modularSystemGraph
        )
        if graphPlan.action == .translate,
           !graphPlan.payloadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let targetLang = graphPlan.targetLanguage ?? "Spanish"
            let langCode = DataPathMonitor.isoLanguageCode(for: targetLang)
            let startedAt = Date()
            model.session.releaseHotkey(finalTranscript: rawTranscript)
            model.statusText = "Translating to \(targetLang)…"
            showOverlay(
                text: "Logic → \(targetLang)…",
                styleName: graphPlan.matchedRuleName ?? "Logic Router",
                level: 0,
                anchorFrame: activeOverlayAnchor
            )

            var translated = await model.translateTextZeroConfig(
                graphPlan.payloadText,
                targetLanguageCode: langCode,
                targetLanguageName: targetLang
            )
            if (translated == nil || translated?.isEmpty == true),
               let omni = try? await model.engineClient.omniRoute(
                   OmniRouteRequest(
                       text: "Translate the following text to \(targetLang). Output ONLY the translation: \(graphPlan.payloadText)",
                       vocabulary: model.preferences.dictionaryTerms,
                       speak: graphPlan.sendToMouth,
                       hasActiveContext: false,
                       recallMemories: false
                   )
               ),
               !omni.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                translated = TextInsertionEdit.sanitizedInsertionText(omni.text)
            }

            if let translated, !translated.isEmpty {
                guard !Task.isCancelled, dictationSessionID == sessionID else { return }
                let latencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
                DataPathMonitor.shared.recordGraphPlan(graphPlan, outputText: translated, latencyMs: latencyMs)
                model.session.finishCleanup(translated)
                if graphPlan.sendToPaste {
                    await insertFinalText(
                        translated,
                        target: capturedTarget,
                        liveDraft: &capturedLiveDraft,
                        sessionID: sessionID,
                        model: model,
                        successStatus: "Logic → \(targetLang)",
                        learnable: false
                    )
                } else {
                    model.statusText = "Translated to \(targetLang)"
                    showOverlay(
                        text: translated,
                        styleName: graphPlan.matchedRuleName ?? targetLang,
                        level: 0,
                        anchorFrame: activeOverlayAnchor
                    )
                    scheduleOverlayAutoHide(after: 2.2)
                }
                if graphPlan.sendToMouth {
                    OmniVoiceSpeaker.shared.speak(
                        translated,
                        engineClient: model.engineClient,
                        preferLfm3: model.isLfm3AudioInstalled,
                        language: langCode
                    )
                }
                await model.recordDictationTranscript(
                    rawText: rawTranscript,
                    cleanedText: translated,
                    source: "logic_router_\(langCode)"
                )
                return
            }
            guard !Task.isCancelled, dictationSessionID == sessionID else { return }
        } else if graphPlan.action == .saveMemory,
                  !graphPlan.payloadText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fact = graphPlan.payloadText.trimmingCharacters(in: .whitespacesAndNewlines)
            let startedAt = Date()
            model.session.releaseHotkey(finalTranscript: rawTranscript)
            await model.saveOmniMemory(category: "fact", content: fact, tags: ["voice"], importance: 4)
            guard !Task.isCancelled, dictationSessionID == sessionID else { return }
            let latencyMs = Int(Date().timeIntervalSince(startedAt) * 1000)
            DataPathMonitor.shared.recordGraphPlan(graphPlan, outputText: "Remembered: \(fact)", latencyMs: latencyMs)
            model.session.finishCleanup(fact)
            if graphPlan.sendToPaste {
                await insertFinalText(
                    fact,
                    target: capturedTarget,
                    liveDraft: &capturedLiveDraft,
                    sessionID: sessionID,
                    model: model,
                    successStatus: "Saved to Memory",
                    learnable: false
                )
            } else {
                showOverlay(
                    text: "Remembered: \(fact)",
                    styleName: graphPlan.matchedRuleName ?? "Save Memory",
                    level: 0,
                    anchorFrame: activeOverlayAnchor
                )
                scheduleOverlayAutoHide(after: 2.2)
            }
            if graphPlan.sendToMouth {
                OmniVoiceSpeaker.shared.speak(
                    "Got it, I'll remember \(fact).",
                    engineClient: model.engineClient,
                    preferLfm3: model.isLfm3AudioInstalled
                )
            }
            return
        }

        // 5. Inline Voice Translation ("in Spanish, ..." / "translate to Japanese, ...")
        if let inlineTranslation = InlineTranslationParser.parse(rawTranscript) {
            model.session.releaseHotkey(finalTranscript: rawTranscript)
            model.statusText = "Translating to \(inlineTranslation.targetLanguageName)…"
            showOverlay(
                text: "Translating to \(inlineTranslation.targetLanguageName)…",
                styleName: "Translation",
                level: 0,
                anchorFrame: activeOverlayAnchor
            )
            if let translated = await model.translateTextZeroConfig(
                inlineTranslation.text,
                targetLanguageCode: inlineTranslation.targetLanguageCode,
                targetLanguageName: inlineTranslation.targetLanguageName
            ) {
                guard !Task.isCancelled, dictationSessionID == sessionID else { return }
                model.session.finishCleanup(translated)
                await insertFinalText(
                    translated,
                    target: capturedTarget,
                    liveDraft: &capturedLiveDraft,
                    sessionID: sessionID,
                    model: model,
                    successStatus: "Translated to \(inlineTranslation.targetLanguageName)",
                    learnable: false
                )
                await model.recordDictationTranscript(
                    rawText: rawTranscript,
                    cleanedText: translated,
                    source: "inline_translation"
                )
                return
            }
            guard !Task.isCancelled, dictationSessionID == sessionID else { return }
        }

        model.session.releaseHotkey(finalTranscript: rawTranscript)
        model.captionText = rawTranscript
        let polishingBadge: String
        if model.preferences.style == .raw {
            polishingBadge = "Raw · Zero-LLM"
        } else if model.preferences.style == .neutral {
            polishingBadge = model.preferences.llmCleanupEnabled ? "Standard · Hybrid" : "Standard · Local"
        } else if model.preferences.llmCleanupEnabled {
            let warmLabel = model.activeCleanupAgentDescriptor()?.warmTransport == .claudeStreamJSON
                ? "Warming Claude"
                : "Warming ACP"
            polishingBadge = model.isActiveCleanupAgentColdACP
                ? "\(model.preferences.style.displayName) · \(warmLabel)"
                : "Polishing (\(model.resolvedUnifiedAILabel))…"
        } else {
            polishingBadge = model.preferences.style.displayName
        }
        showOverlay(text: rawTranscript, styleName: polishingBadge, anchorFrame: activeOverlayAnchor)

        let effectiveCleanupStyle = cleanupStyle(for: capturedTarget, preferredStyle: model.preferences.style)
        let activeCustomForHints = model.activeCustomStyle
        let needsProsody = (activeCustomForHints?.prosodyPunctuationEnabled ?? model.preferences.nextGenVoice.prosodyPunctuationEnabled)
            && effectiveCleanupStyle != .raw
        let needsCodeSpeak = (activeCustomForHints?.codeSpeakEnabled ?? model.preferences.nextGenVoice.codeSpeakEnabled)
            && effectiveCleanupStyle != .raw
        let activeMicProfile = model.activeMicVoiceProfile
        let prosodyAnalysis: ProsodyAnalysis? = needsProsody
            ? await Task.detached(priority: .userInitiated) {
                ProsodyAnalyzer.analyze(samples16kHz: samples16kHz, profile: activeMicProfile)
            }.value
            : nil
        let resolvedCodeSnapshot: RepoCodeSnapshot? = needsCodeSpeak
            ? (await codeSpeakContext.currentSnapshot(for: capturedTarget) ?? capturedCodeSnapshot)
            : nil

        let lfm3AlreadyPolished = activeDictationLfm3AlreadyPolished
        let finalText: String
        var instantUpgradeContext: (style: StyleProfile, appContext: String, codeSnapshot: RepoCodeSnapshot?)? = nil
        if let literalText = literalPayload(from: rawTranscript) {
            finalText = TextInsertionEdit.sanitizedInsertionText(literalText)
            model.statusText = "Literal mode"
        } else if lfm3AlreadyPolished {
            activeDictationLfm3AlreadyPolished = false
            let resolvedText = effectiveCleanupStyle == .raw
                ? rawTranscript
                : SelfCorrectionResolver.resolve(rawTranscript).text
            finalText = TextInsertionEdit.sanitizedInsertionText(resolvedText)
            model.statusText = activeDictationLfm3AlreadyTranslated
                ? "LFM3 1-Pass Translate"
                : "LFM3 1-Pass Polish"
        } else {
            let cleanupStyle = cleanupStyle(for: capturedTarget, preferredStyle: model.preferences.style)
            let baseAppName = capturedTarget?.application?.localizedName
                ?? capturedTarget?.application?.bundleIdentifier
                ?? ""
            let appContext: String
            if model.preferences.autoTonePerAppEnabled {
                appContext = AppToneContext.detect(
                    bundleIdentifier: capturedTarget?.application?.bundleIdentifier,
                    appName: baseAppName
                ).formattingHint
            } else {
                appContext = baseAppName
            }

            // #1 Zero-Latency "Instant Paste + Silent Upgrade":
            // In LLM-first styles (.professional/.concise/.expanded or an always-AI custom style),
            // commit the <15 ms zero-LLM result immediately (including into an active Live Type Draft!)
            // and silently upgrade in place if the background LLM finishes cleanly before the user types.
            let activeCustom = model.activeCustomStyle
            let wantsInstantPasteForStyle: Bool = {
                if let activeCustom {
                    return activeCustom.aiMode == .alwaysAI && activeCustom.instantPasteSilentUpgrade
                }
                return model.preferences.nextGenVoice.instantPasteSilentUpgradeEnabled
                    && cleanupStyle != .raw
                    && cleanupStyle != .neutral
            }()
            let shouldUseInstantPasteSilentUpgrade =
                wantsInstantPasteForStyle
                && model.preferences.llmCleanupEnabled
                && !model.preferences.liveTranslationEnabled

            if shouldUseInstantPasteSilentUpgrade {
                let fastOutcome = await model.performLocalFastCleanup(
                    rawTranscript: rawTranscript,
                    style: cleanupStyle,
                    ephemeralVocabulary: capturedEphemeralVocabulary,
                    prosodyAnalysis: prosodyAnalysis,
                    codeSnapshot: resolvedCodeSnapshot
                )
                guard !Task.isCancelled, dictationSessionID == sessionID else { return }
                finalText = TextInsertionEdit.sanitizedInsertionText(fastOutcome.text)
                instantUpgradeContext = (cleanupStyle, appContext, resolvedCodeSnapshot)
            } else {
                do {
                    let cleanup = try await model.performCleanup(
                        rawTranscript: rawTranscript,
                        style: cleanupStyle,
                        appContext: appContext,
                        ephemeralVocabulary: capturedEphemeralVocabulary,
                        prosodyAnalysis: prosodyAnalysis,
                        codeSnapshot: resolvedCodeSnapshot
                    )
                    guard !Task.isCancelled, dictationSessionID == sessionID else { return }
                    finalText = TextInsertionEdit.sanitizedInsertionText(cleanup.text)
                } catch {
                    guard !Task.isCancelled, dictationSessionID == sessionID else { return }
                    finalText = TextInsertionEdit.sanitizedInsertionText(lightlyPunctuate(rawTranscript))
                    model.statusText = "Cleanup skipped"
                }
            }
        }

        guard !Task.isCancelled, dictationSessionID == sessionID else { return }

        if let command = DictationCommandParser.parse(finalText) {
            if let draft = capturedLiveDraft {
                insertionService.cancelLiveDraft(draft)
                capturedLiveDraft = nil
            }
            await handle(command: command, target: capturedTarget, sessionID: sessionID, model: model)
            return
        }

        let alreadyTranslatedByLfm3 = activeDictationLfm3AlreadyTranslated
        activeDictationLfm3AlreadyTranslated = false
        let insertionText: String
        // Apply only to completed prose, after all commands and before insertion.
        // Raw, literal, translation, code, and explicit rewrite styles keep their paths.
        if model.preferences.nextGenVoice.speechPhrasing != .off,
           effectiveCleanupStyle == .neutral, model.activeCustomStyle == nil,
           !model.preferences.liveTranslationEnabled, !lfm3AlreadyPolished,
           literalPayload(from: rawTranscript) == nil, instantUpgradeContext == nil {
            insertionText = await model.preservePhrasing(finalText, samples: samples16kHz, transcript: transcript)
        } else {
            insertionText = alreadyTranslatedByLfm3
                ? finalText
                : await translatedTextIfNeeded(finalText, model: model)
        }
        guard !Task.isCancelled, dictationSessionID == sessionID else { return }
        model.session.finishCleanup(insertionText)
        let startedAt = dictationStartedAt > 0 ? dictationStartedAt : dictationPressedAt
        let speakingSeconds = max(1.0, Date.timeIntervalSinceReferenceDate - startedAt)
        let targetAppName = capturedTarget?.application?.localizedName
        await insertFinalText(
            insertionText,
            target: capturedTarget,
            liveDraft: &capturedLiveDraft,
            sessionID: sessionID,
            model: model,
            successStatus: model.preferences.liveTranslationEnabled ? "Translated text inserted" : "Inserted",
            learnable: true
        )
        if let upgrade = instantUpgradeContext {
            scheduleSilentLLMUpgrade(
                insertedText: insertionText,
                rawTranscript: rawTranscript,
                style: upgrade.style,
                appContext: upgrade.appContext,
                ephemeralVocabulary: capturedEphemeralVocabulary,
                codeSnapshot: upgrade.codeSnapshot,
                target: capturedTarget,
                sessionID: sessionID,
                model: model
            )
        }
        DataPathMonitor.shared.recordDictationPass(
            provider: model.preferences.asrProvider.displayName,
            style: model.preferences.style.displayName,
            polishedText: insertionText,
            translated: lfm3AlreadyPolished ? alreadyTranslatedByLfm3 : model.preferences.liveTranslationEnabled,
            latencyMs: Int((speakingSeconds * 1000).rounded())
        )
        model.recordDictationStats(text: insertionText, speakingSeconds: speakingSeconds, appName: targetAppName)
        let durationMs = Int((speakingSeconds * 1000).rounded())
        Task { @MainActor [weak model] in
            await model?.recordDictationTranscript(
                rawText: rawTranscript,
                cleanedText: insertionText,
                source: "dictation",
                durationMs: durationMs
            )
        }
    }

    /// Background second stage of #1 Zero-Latency "Instant Paste + Silent Upgrade".
    private func scheduleSilentLLMUpgrade(
        insertedText: String,
        rawTranscript: String,
        style: StyleProfile,
        appContext: String,
        ephemeralVocabulary: [String],
        codeSnapshot: RepoCodeSnapshot?,
        target: TextInsertionService.Target?,
        sessionID: UInt64,
        model: AppModel
    ) {
        silentUpgradeTask?.cancel()
        silentUpgradeTask = Task { @MainActor [weak self, weak model] in
            defer { self?.silentUpgradeTask = nil }
            guard let self, let model else { return }

            let llmTask = Task { @MainActor in
                await model.performLLMUpgradeCleanup(
                    rawTranscript: rawTranscript,
                    style: style,
                    appContext: appContext,
                    ephemeralVocabulary: ephemeralVocabulary,
                    codeSnapshot: codeSnapshot
                )
            }
            let timeoutTask = Task {
                try? await Task.sleep(for: .milliseconds(2_200))
                llmTask.cancel()
            }
            let upgradeResult = await llmTask.value
            timeoutTask.cancel()

            guard !Task.isCancelled,
                  self.dictationSessionID == sessionID,
                  model.session.state == .idle,
                  let upgraded = upgradeResult,
                  upgraded.llmApplied
            else {
                return
            }

            let sanitizedUpgrade = TextInsertionEdit.sanitizedInsertionText(upgraded.text)
            guard !sanitizedUpgrade.isEmpty, sanitizedUpgrade != insertedText else { return }

            let swapped = await self.insertionService.replaceRecentInsertion(
                previousText: insertedText,
                with: sanitizedUpgrade,
                target: target
            )
            if swapped {
                self.lastLearnableInsertion = sanitizedUpgrade
                model.updateLatestTranscriptText(from: insertedText, to: sanitizedUpgrade)
                model.statusText = "Polished ✨"
                self.showOverlay(
                    text: "Polished ✨",
                    styleName: style.displayName,
                    level: 0,
                    anchorFrame: self.activeOverlayAnchor
                )
                self.scheduleOverlayAutoHide(after: 0.9, resetSession: false)
            }
        }
    }

    private func translatedTextIfNeeded(_ text: String, model: AppModel) async -> String {
        guard model.preferences.liveTranslationEnabled else {
            return text
        }

        let targetCode = model.preferences.translationTargetLanguage
        let targetName = InlineTranslationParser.languageInfo(forCode: targetCode)?.name ?? targetCode.uppercased()
        model.statusText = "Translating to \(targetName)…"
        showOverlay(text: "Translating to \(targetName)…", styleName: "Translation", level: 0, anchorFrame: activeOverlayAnchor)

        if let translated = await model.translateTextZeroConfig(
            text,
            targetLanguageCode: targetCode,
            targetLanguageName: targetName
        ) {
            model.captionText = translated
            showOverlay(text: translated, styleName: "Translation", anchorFrame: activeOverlayAnchor)
            model.statusText = "Translation ready"
            return translated
        }

        model.statusText = "Translation unavailable; inserting source"
        showOverlay(text: text, styleName: "Translation unavailable", anchorFrame: activeOverlayAnchor)
        return text
    }

    @discardableResult
    private func commitLearnedCorrection(_ correction: LearnedCorrection, model: AppModel) -> String? {
        guard let result = model.upsertLearnedCorrectionWithPrevious(correction) else { return nil }
        model.statusText = "Added “\(correction.to)” to dictionary"
        learnedWordToast.show(
            correction: correction,
            entryID: result.entry.id,
            previousEntry: result.previous,
            theme: model.activeTheme,
            appearanceMode: model.preferences.appearanceMode
        )
        return result.entry.id
    }

    @discardableResult
    private func refineLearnedCorrection(
        previousID: String,
        refined: LearnedCorrection,
        model: AppModel
    ) -> String? {
        model.removeDictionaryEntry(id: previousID)
        return commitLearnedCorrection(refined, model: model)
    }

    private func insertFinalText(
        _ finalText: String,
        target: TextInsertionService.Target?,
        liveDraft capturedLiveDraft: inout TextInsertionService.LiveDraft?,
        sessionID: UInt64,
        model: AppModel,
        successStatus: String,
        learnable: Bool = false
    ) async {
        guard !Task.isCancelled, dictationSessionID == sessionID else { return }
        if var draft = capturedLiveDraft {
            if insertionService.commitLiveDraft(finalText, draft: &draft) {
                capturedLiveDraft = nil
                model.statusText = successStatus
                commitOverlayAnimation(target: target, committedText: finalText)
                model.session.reset()
                if learnable {
                    lastLearnableInsertion = finalText
                    if model.preferences.autoLearnCorrectionsEnabled {
                        correctionWatcher.observeFocusedElement(insertedText: finalText)
                    }
                }
                return
            }

            insertionService.cancelLiveDraft(draft)
            capturedLiveDraft = nil
        }

        do {
            try await insertionService.insert(finalText, target: target)
            guard dictationSessionID == sessionID else { return }
            model.statusText = successStatus
            commitOverlayAnimation(target: target, committedText: finalText)
            model.session.reset()
            if learnable {
                lastLearnableInsertion = finalText
                if model.preferences.autoLearnCorrectionsEnabled {
                    correctionWatcher.observeFocusedElement(insertedText: finalText)
                }
            }
        } catch TextInsertionService.InsertionError.accessibilityPermissionRequired {
            guard dictationSessionID == sessionID else { return }
            model.session.fail("Accessibility permission required")
            model.statusText = "Accessibility permission required"
            copyToPasteboard(finalText)
            if !didPromptForAccessibility {
                requestAccessibilityPermission()
            }
            showOverlay(text: finalText, styleName: "Accessibility required - copied", anchorFrame: activeOverlayAnchor)
            scheduleOverlayAutoHide(after: 2.4)
        } catch {
            guard dictationSessionID == sessionID else { return }
            model.session.fail("Insertion failed: \(error.localizedDescription)")
            model.statusText = "Insertion failed"
            copyToPasteboard(finalText)
            showOverlay(text: finalText, styleName: "Insertion failed - copied", anchorFrame: activeOverlayAnchor)
            scheduleOverlayAutoHide(after: 2.4)
        }
    }

    private func handle(
        command: DictationCommand,
        target capturedTarget: TextInsertionService.Target?,
        sessionID: UInt64,
        model: AppModel
    ) async {
        do {
            switch command.action {
            case .openApplication:
                try commandExecutor.execute(command)
            case .showCommandPalette:
                showCommandPalette()
            case .undoLastDictation:
                try await insertionService.undoLastInsertion()
            case .aiHandoff(let target, let prompt):
                await handleAIHandoff(
                    target: target,
                    prompt: prompt,
                    insertionTarget: capturedTarget,
                    sessionID: sessionID,
                    model: model
                )
                return
            }
            model.statusText = command.displayText
            showOverlay(text: command.displayText, styleName: "Command")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                self?.hideOverlay()
            }
            model.session.reset()
        } catch {
            model.session.fail("Command failed: \(error.localizedDescription)")
            model.statusText = "Command failed"
            showOverlay(text: error.localizedDescription, styleName: "Command failed")
        }
    }

    private func handleAIHandoff(
        target: AIHandoffTarget,
        prompt: String,
        insertionTarget capturedTarget: TextInsertionService.Target?,
        sessionID: UInt64,
        model: AppModel
    ) async {
        let context = capturedTarget?.selectedText.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let route: UnifiedAIRoute = target == .custom
            ? model.defaultAIRoute
            : .textLLM(provider: TextLLMProviderKind(target: target))
        guard model.isUnifiedAIRouteReady(route) else {
            let label = model.unifiedAIRouteLabel(route)
            model.session.fail("\(label) is not configured")
            model.statusText = "\(label) not configured"
            showOverlay(
                text: "Configure \(label) in AI settings.",
                styleName: "AI handoff",
                anchorFrame: activeOverlayAnchor
            )
            return
        }

        model.statusText = "Asking \(model.unifiedAIRouteLabel(route))"
        showOverlay(text: "Asking \(model.unifiedAIRouteLabel(route))...", styleName: "AI handoff", anchorFrame: activeOverlayAnchor)

        do {
            let userContent = context.isEmpty ? prompt : "\(prompt)\n\nContext:\n\(context)"
            let rawReply = try await model.runUnifiedAI(
                messages: [
                    AIChatMessage(role: .system, content: "You are a concise, helpful writing assistant. Return only the requested text with no preamble."),
                    AIChatMessage(role: .user, content: userContent),
                ],
                routeOverride: route
            )
            guard !Task.isCancelled, dictationSessionID == sessionID else { return }
            let insertion = TextInsertionEdit.sanitizedInsertionText(rawReply)
            guard !insertion.isEmpty else {
                model.session.fail("AI returned empty text")
                model.statusText = "AI returned empty text"
                showOverlay(text: "AI returned empty text", styleName: "AI handoff", anchorFrame: activeOverlayAnchor)
                return
            }

            var noDraft: TextInsertionService.LiveDraft? = nil
            await insertFinalText(
                insertion,
                target: capturedTarget,
                liveDraft: &noDraft,
                sessionID: sessionID,
                model: model,
                successStatus: "AI response inserted"
            )
        } catch {
            guard !Task.isCancelled, dictationSessionID == sessionID else { return }
            model.session.fail("AI handoff failed: \(error.localizedDescription)")
            model.statusText = "AI handoff failed"
            showOverlay(text: error.localizedDescription, styleName: "AI handoff failed", anchorFrame: activeOverlayAnchor)
        }
    }

    private func showCommandPalette() {
        showOverlay(
            text: "Command, open Safari\nCommand, undo last dictation\nAsk Claude, write a reply",
            styleName: "Commands"
        )
    }

    private func cleanupStyle(for target: TextInsertionService.Target?, preferredStyle: StyleProfile) -> StyleProfile {
        guard preferredStyle == .neutral else {
            return preferredStyle
        }
        guard let bundleID = target?.application?.bundleIdentifier?.lowercased() else {
            return preferredStyle
        }

        if bundleID.contains("terminal")
            || bundleID.contains("iterm")
            || bundleID.contains("xcode")
            || bundleID.contains("vscode") {
            return .raw
        }
        if bundleID.contains("mail") {
            return .professional
        }
        if bundleID.contains("slack")
            || bundleID.contains("messages")
            || bundleID.contains("mobilesms") {
            return .concise
        }
        return preferredStyle
    }

    private func literalPayload(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        for prefix in ["literal mode", "raw dictation", "pure dictation", "pure mode"] where lowered.hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:;!?")))
        }
        return nil
    }

    private func lightlyPunctuate(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if ".!?".contains(trimmed.last!) {
            return trimmed
        }
        return trimmed + "."
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func updateLiveDraft(with text: String) {
        guard !isTransientStreamingText(text), var draft = liveDraft else {
            return
        }

        if insertionService.updateLiveDraft(text, draft: &draft) {
            liveDraft = draft
        }
    }

    private func cancelLiveDraftIfNeeded() {
        guard let draft = liveDraft else {
            return
        }
        insertionService.cancelLiveDraft(draft)
        liveDraft = nil
    }

    private func isTransientStreamingText(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare("listening") == .orderedSame
    }

    /// Streams fast on-device partial transcripts during Parakeet CoreML ANE dictation
    /// so both the live caption HUD and "Live type draft into cursor" update in real time.
    /// Uses an adaptive 260 ms tick with an energy-delta gate so silent pauses consume 0% ANE
    /// while active speech stays within ~260 ms of release (maximizing 0 ms final-reuse hits).
    private func startCoreMLParakeetLivePartials(model: AppModel) {
        coreMLPartialTask?.cancel()
        lastCoreMLPartial = nil
        lastCoreMLPartialSampleCount16kHz = 0
        coreMLPartialTask = Task { @MainActor [weak self, weak model] in
            var lastSampleCount = 0
            var lastDecodedSampleCount16kHz = 0
            while !Task.isCancelled {
                // Adaptively relax partial cadence on longer utterances to avoid ANE contention
                // and thermal load while keeping short dictations ultra-responsive.
                let partialIntervalMs: Int
                if lastDecodedSampleCount16kHz < 80_000 {       // < 5s
                    partialIntervalMs = 280
                } else if lastDecodedSampleCount16kHz < 240_000 { // 5-15s
                    partialIntervalMs = 520
                } else {                                          // > 15s
                    partialIntervalMs = 900
                }
                try? await Task.sleep(for: .milliseconds(partialIntervalMs))
                guard !Task.isCancelled, let self, let model, model.session.state == .listening else {
                    break
                }
                let snapshot = await self.audioCapture.snapshotFloat16kHzAsync()
                guard !Task.isCancelled, model.session.state == .listening else { break }
                guard snapshot.rawSampleCount > lastSampleCount, snapshot.samples.count >= 4_000 else {
                    continue
                }

                // Energy-delta gate: if we already decoded an earlier partial and the newly captured
                // tail contains only background silence, skip redundant ANE re-decoding.
                if lastDecodedSampleCount16kHz > 0, snapshot.samples.count > lastDecodedSampleCount16kHz {
                    let deltaCount = snapshot.samples.count - lastDecodedSampleCount16kHz
                    var deltaPeak: Float = 0
                    snapshot.samples.withUnsafeBufferPointer { buf in
                        if let base = buf.baseAddress {
                            vDSP_maxmgv(
                                base.advanced(by: lastDecodedSampleCount16kHz),
                                1,
                                &deltaPeak,
                                vDSP_Length(deltaCount)
                            )
                        }
                    }
                    if deltaPeak < 0.008 {
                        lastSampleCount = snapshot.rawSampleCount
                        continue
                    }
                }

                lastSampleCount = snapshot.rawSampleCount
                do {
                    let biasTerms = self.activeSessionEphemeralVocabulary + model.preferences.dictionaryTerms
                    let timedPartial = try await self.coreMLParakeet.transcribeTimed(
                        samples16kHz: snapshot.samples,
                        contextBiasTerms: biasTerms
                    )
                    guard !Task.isCancelled, model.session.state == .listening else { break }
                    lastDecodedSampleCount16kHz = snapshot.samples.count
                    let partial = timedPartial.text
                    if !partial.isEmpty {
                        self.lastCoreMLPartial = timedPartial
                        self.lastCoreMLPartialSampleCount16kHz = snapshot.samples.count
                    }
                    let displayText = await LocalDictationCleanupService.polishLivePartial(
                        partial,
                        polishConfig: model.preferences.localStreamPolish,
                        dictionaryTerms: model.preferences.dictionaryTerms,
                        dictionaryEntries: model.preferences.dictionaryEntries,
                        ephemeralVocabulary: self.activeSessionEphemeralVocabulary
                    )
                    guard !Task.isCancelled, model.session.state == .listening else { break }
                    guard !displayText.isEmpty, displayText != model.captionText else { continue }
                    model.session.receivePartial(displayText)
                    self.updateLiveDraft(with: displayText)
                    model.captionText = displayText
                    self.showOverlay(
                        text: displayText,
                        styleName: model.preferences.style.displayName,
                        level: self.lastInputLevel,
                        anchorFrame: self.activeOverlayAnchor
                    )
                } catch {
                    // Ignore transient partial decode misses; final stop pass will transcribe full WAV.
                }
            }
        }
    }

    private var activeOverlayAnchor: CGRect? {
        // Keep the live caption and VU meter in the stable draggable overlay.
        // AX caret bounds vary too much across rich composers to move this
        // whole window without also dragging the meter away from the user.
        nil
    }

    private func updateInputLevel(_ level: Float) {
        guard let model, model.session.state == .listening else { return }

        lastInputLevel = level
        let now = Date()
        guard now.timeIntervalSince(lastLevelOverlayUpdate) >= 0.08 else { return }

        lastLevelOverlayUpdate = now
        overlay.updateLevel(level)
        DataPathMonitor.shared.updateMicLevel(level)
    }

    // MARK: - Native Scrawl Capture & Cursor-Anchored Quick HUD

    private func startLocalVoiceBridge() {
        let parakeet = coreMLParakeet
        let bridge = localVoiceBridge
        EngineSupervisor.shared.onEngineBecameOnline = {
            Task.detached(priority: .utility) {
                await bridge.registerWithEngine()
            }
        }
        Task.detached(priority: .utility) {
            let started = await bridge.start { wavData, _ in
                try await parakeet.transcribe(wavData: wavData)
            }
            if started, let url = bridge.baseURLString {
                let token = bridge.token
                await MainActor.run {
                    EngineSupervisor.shared.voiceBridgeCredentials = (url: url, token: token)
                }
                await bridge.registerWithEngine()
            }
        }
    }

    private func configureScrawlControllers(model: AppModel) {
        scrawlQuickHUD.onStartCapture = { [weak self, weak model] mode in
            guard let self, let model else { return }
            self.beginScrawlSelection(mode: mode, model: model)
        }

        scrawlQuickHUD.onCopyOnly = { [weak model] item in
            ScrawlPasteService.copyToClipboard(item: item)
            model?.statusText = "Copied Scrawl (\(item.appName)) to clipboard"
        }

        scrawlQuickHUD.onPasteHere = { [weak model] item, targetApp, focusedElement in
            guard let model else { return }
            let includeImage = model.preferences.nextGenVoice.scrawlPasteAttachesContactSheet
            Task { @MainActor in
                await ScrawlPasteService.pasteHere(
                    item: item,
                    targetApplication: targetApp,
                    focusedElement: focusedElement,
                    includeContactSheet: includeImage
                )
                model.statusText = "Pasted Scrawl (\(item.appName))"
            }
        }

        scrawlCaptureService.onFinishAndPresentHUD = { [weak self, weak model] memory in
            guard let self, let model else { return }
            let dir = ScrawlBundleStore.resolvedCapturesDirectory(
                configuredPath: model.preferences.nextGenVoice.scrawlCapturesDirectory
            )
            // Automatically place the finished Scrawl on the macOS clipboard so standard ⌘V pastes immediately
            ScrawlPasteService.copyToClipboard(item: memory)
            model.statusText = "Saved Scrawl (\(memory.keyframeCount) frames) — copied to clipboard (⌘V)"
            self.scrawlQuickHUD.present(
                capturesDirectory: dir,
                targetApp: self.scrawlPendingTargetApp,
                focusedElement: self.scrawlPendingFocusedElement,
                selectBundleID: memory.id,
                statusBadge: "Copied · ⌘V or Enter"
            )
        }

        scrawlCaptureService.onCancelCapture = { [weak model] in
            model?.statusText = "Scrawl capture cancelled"
        }
    }

    private func triggerScrawlHUD(model: AppModel) {
        let dir = ScrawlBundleStore.resolvedCapturesDirectory(
            configuredPath: model.preferences.nextGenVoice.scrawlCapturesDirectory
        )

        // Pressing the Scrawl hotkey/button while actively recording stops & packs the bundle,
        // then pops open the cursor-anchored Quick HUD with the new capture selected!
        if scrawlCaptureService.isCapturing {
            model.statusText = "Packing Scrawl capture…"
            let parakeet = coreMLParakeet
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.scrawlCaptureService.stopAndPack(
                    transcriber: { samples in
                        (try? await parakeet.transcribe(samples16kHz: samples)) ?? ""
                    },
                    capturesDirectory: dir
                )
            }
            return
        }

        if scrawlCaptureService.isPacking {
            return
        }

        // Capture the target app & focused text field right before popping up the Quick HUD
        let target = insertionService.captureTarget()
        scrawlPendingTargetApp = target.application
        scrawlPendingFocusedElement = target.focusedElement

        scrawlQuickHUD.toggle(
            capturesDirectory: dir,
            targetApp: target.application,
            focusedElement: target.focusedElement
        )
    }

    private func beginScrawlSelection(mode: ScrawlCaptureMode, model: AppModel) {
        if !ScrawlCaptureService.hasScreenRecordingPermission() {
            _ = ScrawlCaptureService.requestScreenRecordingPermission()
            model.statusText = "Grant Screen Recording permission in System Settings to record Scrawls"
            return
        }

        let dir = ScrawlBundleStore.resolvedCapturesDirectory(
            configuredPath: model.preferences.nextGenVoice.scrawlCapturesDirectory
        )
        let micUID = model.preferences.microphoneID
        let parakeet = coreMLParakeet

        scrawlRegionSelector.beginSelection(mode: mode) { [weak self, weak model] selection in
            guard let self, let model else { return }
            guard let selection else {
                model.statusText = "Scrawl selection cancelled"
                return
            }
            let markupModifier = model.preferences.nextGenVoice.scrawlMarkupModifier
            let markupHint = markupModifier == .none ? "click Draw" : "hold \(markupModifier.displayName)"
            model.statusText = "Recording Scrawl (\(mode.title)) — \(markupHint) to mark up, press hotkey or Done to finish"
            self.scrawlCaptureService.startCapture(
                selection: selection,
                microphoneUID: micUID,
                transcriber: { samples in
                    (try? await parakeet.transcribe(samples16kHz: samples)) ?? ""
                },
                capturesDirectory: dir,
                markupModifier: markupModifier
            )
        }
    }
}
