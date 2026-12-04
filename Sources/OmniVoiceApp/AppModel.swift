import AppKit
import AVFoundation
import Foundation
import Observation
import OmniVoiceCore
import os

enum EngineConnectionState: Equatable {
    case unknown
    case checking
    case online
    case offline(String)

    var label: String {
        switch self {
        case .unknown: "Unknown"
        case .checking: "Checking"
        case .online: "Online"
        case .offline: "Offline"
        }
    }

    var detail: String {
        switch self {
        case .unknown: "Not checked yet"
        case .checking: "Checking local engine"
        case .online: "127.0.0.1:8765"
        case .offline(let message): message
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private extension Array where Element: Hashable {
    func uniquePreservingOrder() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}

struct ProviderRecoveryIssue: Equatable {
    let title: String
    let detail: String
}

enum StartupCheckState: Equatable {
    case checking
    case passed
    case warning
    case failed

    var label: String {
        switch self {
        case .checking: "Checking"
        case .passed: "OK"
        case .warning: "Warning"
        case .failed: "Fix needed"
        }
    }
}

enum StartupCheckAction: Equatable {
    case accessibility
    case microphone
    case engine
    case model
    case diarizationModel
    case refresh
}

struct StartupCheckItem: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let state: StartupCheckState
    let action: StartupCheckAction?
}

enum EditorWorkspaceMode: String, CaseIterable, Hashable, Identifiable {
    case documents
    case notes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .documents:
            "Documents"
        case .notes:
            "Notes"
        }
    }

    var systemImage: String {
        switch self {
        case .documents:
            "doc.richtext"
        case .notes:
            "note.text"
        }
    }
}

private enum OAuthFlowError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message):
            message
        }
    }
}

@MainActor
@Observable
final class AppModel {
    private static let noDiarizationProviderID = DiarizationProviderResolution.noDiarizationProviderID
    private static let mlxSortformerProviderIDs = DiarizationProviderResolution.mlxSortformerProviderIDs
    private static let githubDeviceCodeEndpoint = URL(string: "https://github.com/login/device/code")!
    private static let githubDeviceTokenEndpoint = URL(string: "https://github.com/login/oauth/access_token")!
    private static let githubDeviceScope = "read:user"
    private static let codexAuthHelpURL = URL(string: "https://developers.openai.com/codex/cli/")!

    private enum DeferredConversationAction {
        case stop
        case cancel
    }

    var preferences: OmniVoicePreferences
    var session: DictationSession {
        didSet {
            if oldValue.state != session.state { onDictationSessionStateChange?() }
        }
    }
    @ObservationIgnored var onDictationSessionStateChange: (() -> Void)?
    var captionText: String
    var statusText: String
    var engineState: EngineConnectionState
    var providerStatuses: [EngineProviderInfo]
    var diarizationProviderStatuses: [EngineProviderInfo]
    var translationProviderStatuses: [TranslationProviderInfo]
    var translationCapabilities: TranslationCapabilities?
    var modelStatuses: [EngineModelStatus]
    var modelUpdateInfo: EngineModelUpdateInfo?
    var modelDownloadStatus: EngineModelDownloadStatus?
    var activeLocalDownloads: Set<String> = []
    var localDownloadProgress: [String: Double] = [:]
    var localDownloadMessages: [String: String] = [:]
    var installedMLXModelIDs: Set<String> = []
    var isParakeetLoadedInRAM: Bool = false
    var isOmniModelLoadedInRAM: Bool = false
    var isOmniVisionLoadedInRAM: Bool = false
    var omniLoadedProviderID: String?
    var isMLXCleanupLoadedInRAM: Bool = false
    var transcripts: [EngineTranscriptRecord]
    var engineRuntimeStatus: EngineRuntimeStatus?
    var engineVoiceProfiles: [EngineVoiceProfileInfo] = []
    var engineEvents: [EngineEventRecord] = []
    var isCoreMLPunctuationInstalled: Bool = CoreMLPunctuationService.isInstalled
    var isDownloadingCoreMLPunctuation: Bool = false
    var coreMLPunctuationDownloadProgress: Double = 0
    var coreMLPunctuationStatusMessage: String?
    var microphoneDevices: [MicrophoneDevice]
    var lastTestResult: String
    var translationTestResult: String = ""
    var apiProviderTestResult: String = ""
    var textLLMModelOptions: [TextLLMProviderKind: [String]]
    var textLLMModelDiscoveryStatus: [TextLLMProviderKind: String]
    var textLLMOAuthStatus: [TextLLMProviderKind: String]
    var huggingFaceTokenDraft: String
    var huggingFaceAuthStatus: HuggingFaceAuthStatus?
    var microphoneAuthorized: Bool
    var accessibilityTrusted: Bool
    var streamingDiagnostics: EngineStreamingDiagnostics
    var activeConversation: ConversationSession?
    var conversationSegments: [ConversationSegment]
    var conversationAssistCards: [ConversationAssistCard]
    var conversationSessions: [ConversationSession]
    var selectedConversationDetail: ConversationDetail?
    var isConversationRecording: Bool {
        didSet {
            if isConversationRecording != oldValue {
                onConversationRecordingChanged?(isConversationRecording)
            }
        }
    }
    var isConversationFinalizing: Bool
    var isGeneratingConversationInsights: Bool
    var conversationAIRouteOverride: UnifiedAIRoute? = nil
    var acpWorkerStates: [String: ACPWorkerState] = [:]
    var conversationAIProviderOverride: TextLLMProviderKind?
    var conversationAIModelOverride: String?
    var conversationAIWebSearchEnabled: Bool
    var conversationAIMessages: [AskAIMessage]
    var conversationAIPromptDraft: String
    var isConversationAISending: Bool
    var startupChecks: [StartupCheckItem]
    var transcriptionSubjects: [TranscriptionSubject]
    var selectedTranscriptionSubjectID: String?
    var selectedTranscriptionNoteID: String?
    var editorDocuments: [EditorDocument]
    var selectedEditorDocumentID: String?
    var editorWorkspaceMode: EditorWorkspaceMode
    var askAIThreads: [AskAIThread]
    var selectedAskAIThreadID: String?
    var askAIPromptDraft: String
    var isAskAISending: Bool
    var omniMemories: [OmniMemoryRecord] = []

    private let preferencesStore: PreferencesStore
    let engineClient: EngineClient
    @ObservationIgnored private let workspaceStore: OmniWorkspaceStore
    @ObservationIgnored private let huggingFaceTokenStore = HuggingFaceTokenStore()
    @ObservationIgnored let llmSecretStore = LLMSecretStore()
    private static let legacyOpenAIProviderID = "openai_compatible_legacy"
    static let deepgramSecretProviderID = "deepgram"
    static let emberSecretProviderID = "ember"
    private static let logger = Logger(subsystem: "com.omnicadence.app", category: "AppModel")
    /// True when saved preferences couldn't be decoded at launch and defaults were used.
    @ObservationIgnored private(set) var preferencesLoadFailed = false
    @ObservationIgnored private let conversationRecorder = ConversationRecorderService()
    /// Second lane for two-track capture: transcribes the system-audio tap with
    /// the fixed "Them" speaker. Created per recording (macOS 14.2+ only).
    @ObservationIgnored private var systemConversationRecorder: ConversationRecorderService?
    @ObservationIgnored private let recordingCuePlayer = RecordingCuePlayer.shared
    @ObservationIgnored private var isConversationStartInFlight = false
    @ObservationIgnored private var isConversationStopInFlight = false
    @ObservationIgnored private var deferredConversationAction: DeferredConversationAction?
    @ObservationIgnored private var liveDiarizationPreviewGeneration = 0
    @ObservationIgnored private var conversationAIContextSessionID: String?
    @ObservationIgnored var onHotkeysChanged: ((OmniVoicePreferences) -> Void)?
    @ObservationIgnored var onMouseShortcutsChanged: ((OmniVoicePreferences) -> Void)?
    @ObservationIgnored var onThemeChanged: ((OmniVoiceTheme, AppAppearanceMode) -> Void)?
    @ObservationIgnored var onCaptionGlassOpacityChanged: ((Double) -> Void)?
    @ObservationIgnored var onCustomAgentsChanged: (([AgentConfiguration]) -> Void)?
    @ObservationIgnored var onMeetingCopilotModal: ((MeetingCopilotModalItem) -> Void)?
    @ObservationIgnored var onMeetingCopilotSessionChanged: ((String?, String?, Bool) -> Void)?
    @ObservationIgnored var onMeetingCopilotAnalyzingChanged: ((Bool) -> Void)?
    @ObservationIgnored var onMeetingCopilotTalkTimeChanged: ((MeetingTalkTimeStats) -> Void)?
    @ObservationIgnored var onMeetingWrapUpReady: ((MeetingWrapUpSummary) -> Void)?
    @ObservationIgnored var meetingCopilotLoopTask: Task<Void, Never>?
    @ObservationIgnored var lastCopilotAnalyzedSegmentCount = 0
    @ObservationIgnored var answeredQuestionSegmentIDs = Set<String>()
    @ObservationIgnored var decodedJargonTerms = Set<String>()
    @ObservationIgnored var activeMeetingPromises: [String] = []
    @ObservationIgnored var preBriefedEventKeys = Set<String>()
    @ObservationIgnored var preMeetingBriefMonitorTask: Task<Void, Never>?
    @ObservationIgnored var debouncedPersistTask: Task<Void, Never>?
    @ObservationIgnored let meetingAgentRunner = AgentRunner()
    @ObservationIgnored let calendarService = MeetingCalendarService()
    @ObservationIgnored var meetingStartedByAutoDetect = false
    var activeMeetingCalendarContext: MeetingCalendarContext?
    var calendarAccessGranted = false

    // MARK: - Account + entitlement gate
    /// Gates the four premium features. Created lazily so it can read the cached
    /// snapshot from (already-loaded) preferences and persist refreshed answers back.
    @ObservationIgnored private(set) lazy var entitlement: EntitlementService = makeEntitlementService()
    @ObservationIgnored var onPresentPaywall: ((PremiumFeature) -> Void)?
    @ObservationIgnored var onRequestSignIn: (() -> Void)?
    @ObservationIgnored var onRequestSignOut: (() -> Void)?
    @ObservationIgnored var onUpgrade: (() -> Void)?
    @ObservationIgnored var onManageBilling: (() -> Void)?
    /// Email of the signed-in account, or nil when signed out. Drives the Account UI.
    var accountEmail: String?
    /// Local AI agent CLIs discovered on this Mac at boot or on Rescan.
    var discoveredAgents: [DiscoveredAgent] = []
    var isScanningAgents = false
    var dictationStats: DictationStatsSnapshot = AppModel.loadDictationStats()
    var deepgramAPIKey: String = ""
    var deepgramConnectionStatus: String?
    var isTestingDeepgramConnection = false
    var emberAPIToken: String = ""
    var emberConnectionStatus: String?
    var isTestingEmberConnection = false
    var emberInfernoEnvironment = EmberInfernoEnvironmentStatus()
    var isCommandModeActive = false
    @ObservationIgnored var onToggleCommandMode: (() -> Void)?
    var isEmberWalkieTalkieActive = false
    @ObservationIgnored var onToggleEmberWalkieTalkie: (() -> Void)?
    @ObservationIgnored var onOpenDataPath: (() -> Void)?
    @ObservationIgnored var onTriggerScrawlHUD: (() -> Void)?
    var isTargetLocked = false
    var lockedTargetAppName: String?
    @ObservationIgnored var onRetroCaptureConfigChanged: ((Bool, String?) -> Void)?
    @ObservationIgnored var onTriggerRetroCapture: (() -> Void)?
    @ObservationIgnored var onConversationRecordingChanged: ((Bool) -> Void)?
    @ObservationIgnored var onDictionaryEntryAdded: ((DictionaryEntry) -> Void)?
    @ObservationIgnored var onPreviewCommitTrail: (() -> Void)?
    var enrolledSpeakerVoiceprints: [SpeakerVoiceprint] = []
    var harperGrammarRules: [GrammarRuleInfo] = []
    var isLoadingHarperRules = false
    @ObservationIgnored let speakerVoiceprintStore = SpeakerVoiceprintStore()
    @ObservationIgnored private var sessionSpeakerEmbeddings: [String: [String: [Float]]] = [:]
    @ObservationIgnored private var sessionSpeakerEmbeddingOrder: [String] = []
    @ObservationIgnored private var lastSyncedSecretFingerprint: String?

    init(
        preferences: OmniVoicePreferences? = nil,
        preferencesStore: PreferencesStore = PreferencesStore(),
        engineClient: EngineClient = EngineClient(),
        session: DictationSession = DictationSession(),
        captionText: String = "",
        statusText: String = "Ready",
        engineState: EngineConnectionState = .unknown,
        providerStatuses: [EngineProviderInfo] = [],
        diarizationProviderStatuses: [EngineProviderInfo] = [],
        translationProviderStatuses: [TranslationProviderInfo] = [],
        translationCapabilities: TranslationCapabilities? = nil,
        modelStatuses: [EngineModelStatus] = [],
        modelUpdateInfo: EngineModelUpdateInfo? = nil,
        modelDownloadStatus: EngineModelDownloadStatus? = nil,
        transcripts: [EngineTranscriptRecord] = [],
        microphoneDevices: [MicrophoneDevice] = MicrophoneDeviceService.inputDevices(),
        lastTestResult: String = "No test run yet",
        textLLMModelOptions: [TextLLMProviderKind: [String]] = [:],
        textLLMModelDiscoveryStatus: [TextLLMProviderKind: String] = [:],
        textLLMOAuthStatus: [TextLLMProviderKind: String] = [:],
        huggingFaceTokenDraft: String = "",
        huggingFaceAuthStatus: HuggingFaceAuthStatus? = nil,
        microphoneAuthorized: Bool = false,
        accessibilityTrusted: Bool = false,
        streamingDiagnostics: EngineStreamingDiagnostics = .idle,
        activeConversation: ConversationSession? = nil,
        conversationSegments: [ConversationSegment] = [],
        conversationAssistCards: [ConversationAssistCard] = [],
        conversationSessions: [ConversationSession] = [],
        selectedConversationDetail: ConversationDetail? = nil,
        isConversationRecording: Bool = false,
        isConversationFinalizing: Bool = false,
        isGeneratingConversationInsights: Bool = false,
        conversationAIProviderOverride: TextLLMProviderKind? = nil,
        conversationAIModelOverride: String? = nil,
        conversationAIWebSearchEnabled: Bool = false,
        conversationAIMessages: [AskAIMessage] = [],
        conversationAIPromptDraft: String = "",
        isConversationAISending: Bool = false,
        startupChecks: [StartupCheckItem] = [],
        workspaceStore: OmniWorkspaceStore = OmniWorkspaceStore(),
        transcriptionSubjects: [TranscriptionSubject] = [],
        selectedTranscriptionSubjectID: String? = nil,
        selectedTranscriptionNoteID: String? = nil,
        editorDocuments: [EditorDocument] = [],
        selectedEditorDocumentID: String? = nil,
        editorWorkspaceMode: EditorWorkspaceMode = .documents,
        askAIThreads: [AskAIThread] = [],
        selectedAskAIThreadID: String? = nil,
        askAIPromptDraft: String = "",
        isAskAISending: Bool = false
    ) {
        self.preferencesStore = preferencesStore
        self.engineClient = engineClient
        self.workspaceStore = workspaceStore
        var resolvedPreferences: OmniVoicePreferences
        if let preferences {
            resolvedPreferences = preferences
        } else {
            do {
                resolvedPreferences = try preferencesStore.load()
            } catch {
                // Surface rather than silently resetting to defaults (the user would lose all
                // settings with no signal). attach() shows this once at startup.
                resolvedPreferences = .defaults
                preferencesLoadFailed = true
                Self.logger.error("Preferences load failed; using defaults: \(error.localizedDescription, privacy: .public)")
            }
        }
        resolvedPreferences.asrProvider = resolvedPreferences.asrProvider.normalizedForUserSelection
        self.preferences = resolvedPreferences
        self.enrolledSpeakerVoiceprints = self.speakerVoiceprintStore.allVoiceprints()
        self.session = session
        self.captionText = captionText
        self.statusText = statusText
        self.engineState = engineState
        self.providerStatuses = providerStatuses
        self.diarizationProviderStatuses = diarizationProviderStatuses
        self.translationProviderStatuses = translationProviderStatuses
        self.translationCapabilities = translationCapabilities
        self.modelStatuses = modelStatuses
        self.modelUpdateInfo = modelUpdateInfo
        self.modelDownloadStatus = modelDownloadStatus
        self.transcripts = transcripts
        self.microphoneDevices = microphoneDevices
        self.lastTestResult = lastTestResult
        self.textLLMModelOptions = textLLMModelOptions
        self.textLLMModelDiscoveryStatus = textLLMModelDiscoveryStatus
        self.textLLMOAuthStatus = textLLMOAuthStatus
        self.huggingFaceTokenDraft = huggingFaceTokenDraft
        self.huggingFaceAuthStatus = huggingFaceAuthStatus
        self.microphoneAuthorized = microphoneAuthorized
        self.accessibilityTrusted = accessibilityTrusted
        self.streamingDiagnostics = streamingDiagnostics
        self.activeConversation = activeConversation
        self.conversationSegments = conversationSegments
        self.conversationAssistCards = conversationAssistCards
        self.conversationSessions = conversationSessions
        self.selectedConversationDetail = selectedConversationDetail
        self.isConversationRecording = isConversationRecording
        self.isConversationFinalizing = isConversationFinalizing
        self.isGeneratingConversationInsights = isGeneratingConversationInsights
        self.conversationAIProviderOverride = conversationAIProviderOverride
        self.conversationAIModelOverride = conversationAIModelOverride
        self.conversationAIWebSearchEnabled = conversationAIWebSearchEnabled
        self.conversationAIMessages = conversationAIMessages
        self.conversationAIPromptDraft = conversationAIPromptDraft
        self.isConversationAISending = isConversationAISending
        self.startupChecks = startupChecks
        self.transcriptionSubjects = transcriptionSubjects
        self.selectedTranscriptionSubjectID = selectedTranscriptionSubjectID
        self.selectedTranscriptionNoteID = selectedTranscriptionNoteID
        self.editorDocuments = editorDocuments
        self.selectedEditorDocumentID = selectedEditorDocumentID
        self.editorWorkspaceMode = editorWorkspaceMode
        self.askAIThreads = askAIThreads
        self.selectedAskAIThreadID = selectedAskAIThreadID
        self.askAIPromptDraft = askAIPromptDraft
        self.isAskAISending = isAskAISending
        EngineSupervisor.shared.preferredBackendMode = resolvedPreferences.engineBackendMode
        if EngineSupervisor.shared.isRustBinaryAvailable
            && !EngineSupervisor.shared.isPythonLauncherAvailable
            && resolvedPreferences.engineBackendMode == .auto
            && resolvedPreferences.asrProvider.requiresPythonLegacyRuntime {
            self.preferences.asrProvider = .parakeetCoreMLANE
        }
        EngineSupervisor.shared.selectedASRProvider = self.preferences.asrProvider
        loadWorkspace()
    }

    var activeTheme: OmniVoiceTheme {
        let baseTheme: OmniVoiceTheme = if preferences.themeID == .custom {
            .custom(accent: preferences.customAccentColor)
        } else {
            OmniVoiceTheme.builtInTheme(id: preferences.themeID) ?? .defaultTheme
        }

        return baseTheme
            .withLook(preferences.themeLookOverride)
            .withModes(
                waveformMode: preferences.waveformMode,
                commitAnimationMode: preferences.commitAnimationMode,
                engineFrameSide: preferences.engineFrameSide
            )
    }

    var selectedTranscriptionSubject: TranscriptionSubject? {
        guard let selectedTranscriptionSubjectID else { return transcriptionSubjects.first }
        return transcriptionSubjects.first { $0.id == selectedTranscriptionSubjectID } ?? transcriptionSubjects.first
    }

    var selectedTranscriptionNote: TranscriptionNote? {
        guard let subject = selectedTranscriptionSubject else { return nil }
        guard let selectedTranscriptionNoteID else { return subject.notes.first }
        return subject.notes.first { $0.id == selectedTranscriptionNoteID } ?? subject.notes.first
    }

    var selectedEditorDocument: EditorDocument? {
        guard let selectedEditorDocumentID else { return editorDocuments.first }
        return editorDocuments.first { $0.id == selectedEditorDocumentID } ?? editorDocuments.first
    }

    var selectedAskAIThread: AskAIThread? {
        guard let selectedAskAIThreadID else { return askAIThreads.first }
        return askAIThreads.first { $0.id == selectedAskAIThreadID } ?? askAIThreads.first
    }

    func loadWorkspace() {
        do {
            let snapshot = try workspaceStore.load()
            transcriptionSubjects = snapshot.subjects
            editorDocuments = snapshot.editorDocuments
            askAIThreads = snapshot.askAIThreads
            selectedTranscriptionSubjectID = selectedTranscriptionSubjectID ?? transcriptionSubjects.first?.id
            selectedTranscriptionNoteID = selectedTranscriptionNoteID ?? selectedTranscriptionSubject?.notes.first?.id
            selectedEditorDocumentID = selectedEditorDocumentID ?? editorDocuments.first?.id
            selectedAskAIThreadID = selectedAskAIThreadID ?? askAIThreads.first?.id
        } catch {
            statusText = "Workspace load failed"
        }
    }

    func createTranscriptionSubject(title: String = "New subject") {
        let subject = TranscriptionSubject(title: title)
        transcriptionSubjects.insert(subject, at: 0)
        selectedTranscriptionSubjectID = subject.id
        selectedTranscriptionNoteID = nil
        persistWorkspace()
        statusText = "Subject created"
    }

    func selectTranscriptionSubject(_ subjectID: String) {
        selectedTranscriptionSubjectID = subjectID
        selectedTranscriptionNoteID = selectedTranscriptionSubject?.notes.first?.id
        selectExistingAskAIThread(forSubjectID: subjectID)
    }

    func updateSelectedSubjectTitle(_ title: String) {
        guard let subjectID = selectedTranscriptionSubject?.id,
              let index = transcriptionSubjects.firstIndex(where: { $0.id == subjectID }) else { return }
        transcriptionSubjects[index].title = title
        transcriptionSubjects[index].updatedAt = OmniWorkspaceClock.now()
        persistWorkspace()
    }

    func createTranscriptionNote() {
        if transcriptionSubjects.isEmpty {
            createTranscriptionSubject()
        }
        guard let subjectID = selectedTranscriptionSubject?.id,
              let subjectIndex = transcriptionSubjects.firstIndex(where: { $0.id == subjectID }) else { return }
        let note = TranscriptionNote(subjectID: subjectID, title: "Quick note")
        transcriptionSubjects[subjectIndex].notes.insert(note, at: 0)
        transcriptionSubjects[subjectIndex].updatedAt = OmniWorkspaceClock.now()
        selectedTranscriptionNoteID = note.id
        persistWorkspace()
        statusText = "Note created"
    }

    func updateSelectedTranscriptionNote(title: String? = nil, body: String? = nil) {
        guard let subjectID = selectedTranscriptionSubject?.id,
              let noteID = selectedTranscriptionNote?.id,
              let subjectIndex = transcriptionSubjects.firstIndex(where: { $0.id == subjectID }),
              let noteIndex = transcriptionSubjects[subjectIndex].notes.firstIndex(where: { $0.id == noteID }) else { return }
        if let title {
            transcriptionSubjects[subjectIndex].notes[noteIndex].title = title
        }
        if let body {
            transcriptionSubjects[subjectIndex].notes[noteIndex].body = body
        }
        let now = OmniWorkspaceClock.now()
        transcriptionSubjects[subjectIndex].notes[noteIndex].updatedAt = now
        transcriptionSubjects[subjectIndex].updatedAt = now
        persistWorkspace()
    }

    func setLocalPunctuationEngine(_ engine: LocalPunctuationEngine) {
        guard preferences.localStreamPolish.punctuationEngine != engine else { return }
        preferences.localStreamPolish.punctuationEngine = engine
        _ = persistPreferences()
        statusText = "Local punctuation → \(engine.displayName)"
    }

    func setLocalGrammarEngine(_ engine: LocalGrammarEngine) {
        guard preferences.localStreamPolish.grammarEngine != engine else { return }
        preferences.localStreamPolish.grammarEngine = engine
        _ = persistPreferences()
        statusText = "Local grammar → \(engine.displayName)"
    }

    func setLiveStreamPunctuationEnabled(_ enabled: Bool) {
        guard preferences.localStreamPolish.liveStreamPunctuationEnabled != enabled else { return }
        preferences.localStreamPolish.liveStreamPunctuationEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Live-stream punctuation enabled" : "Live-stream punctuation off"
    }

    func setActiveWindowVocabularyEnabled(_ enabled: Bool) {
        guard preferences.localStreamPolish.activeWindowVocabularyEnabled != enabled else { return }
        preferences.localStreamPolish.activeWindowVocabularyEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Active-window vocabulary hints enabled" : "Active-window vocabulary hints off"
    }

    func loadHarperGrammarRules() async {
        guard !isLoadingHarperRules else { return }
        isLoadingHarperRules = true
        defer { isLoadingHarperRules = false }
        if let fetched = try? await engineClient.grammarRules(), !fetched.isEmpty {
            harperGrammarRules = fetched
        }
    }

    func updateLocalStreamPolish(_ mutate: (inout LocalStreamPolishConfiguration) -> Void) {
        var next = preferences.localStreamPolish
        mutate(&next)
        guard next != preferences.localStreamPolish else { return }
        preferences.localStreamPolish = next
        _ = persistPreferences()
    }

    func setHarperRuleOverride(id: String, enabled: Bool, defaultEnabled: Bool) {
        updateLocalStreamPolish { cfg in
            if enabled == defaultEnabled {
                cfg.harperRuleOverrides.removeValue(forKey: id)
            } else {
                cfg.harperRuleOverrides[id] = enabled
            }
        }
    }

    func resetAllLocalPolishRulesToDefaults() {
        updateLocalStreamPolish { cfg in
            cfg.harperRuleOverrides.removeAll()
            cfg.macOSGrammarEnabled = true
            cfg.macOSSpellingEnabled = true
            cfg.macOSAutocorrectEnabled = true
            cfg.macOSProtectCapitalizedWords = true
            cfg.selfCorrectionEnabled = true
            cfg.spokenPunctuationEnabled = true
            cfg.stripHesitationFillersEnabled = true
            cfg.collapseDoubledWordsEnabled = true
            cfg.smartListsAndBulletsEnabled = true
            cfg.introductoryAndClauseCommasEnabled = true
            cfg.autoTerminalPunctuationEnabled = true
        }
        statusText = "Reset all dictation, macOS, and Harper rules to defaults"
    }

    // MARK: - Next-Gen Voice Intelligence Settings (#1–#7)

    func setInstantPasteSilentUpgradeEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.instantPasteSilentUpgradeEnabled != enabled else { return }
        preferences.nextGenVoice.instantPasteSilentUpgradeEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Instant Paste + Silent Upgrade enabled" : "Instant Paste + Silent Upgrade off"
    }

    func setRetroCaptureEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.retroCaptureEnabled != enabled else { return }
        preferences.nextGenVoice.retroCaptureEnabled = enabled
        _ = persistPreferences()
        onRetroCaptureConfigChanged?(enabled, preferences.microphoneID)
        statusText = enabled ? "15s Time Machine buffer active (⌃⌥R)" : "15s Time Machine buffer off (RAM cleared)"
    }

    func setProsodyPunctuationEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.prosodyPunctuationEnabled != enabled else { return }
        preferences.nextGenVoice.prosodyPunctuationEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Prosody-aware punctuation enabled" : "Prosody-aware punctuation off"
    }

    func setCodeSpeakEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.codeSpeakEnabled != enabled else { return }
        preferences.nextGenVoice.codeSpeakEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Live Repo Code Speak enabled" : "Live Repo Code Speak off"
    }

    func setCodeSpeakWrapBackticks(_ enabled: Bool) {
        guard preferences.nextGenVoice.codeSpeakWrapBackticks != enabled else { return }
        preferences.nextGenVoice.codeSpeakWrapBackticks = enabled
        _ = persistPreferences()
        statusText = enabled ? "Code Speak wraps identifiers in backticks" : "Code Speak inserts plain identifiers"
    }

    func setSpeakerVoiceprintsEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.speakerVoiceprintsEnabled != enabled else { return }
        preferences.nextGenVoice.speakerVoiceprintsEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Local speaker voiceprint memory enabled" : "Local speaker voiceprint memory off"
    }

    func deleteSpeakerVoiceprint(id: String) {
        speakerVoiceprintStore.delete(id: id)
        enrolledSpeakerVoiceprints = speakerVoiceprintStore.allVoiceprints()
        statusText = "Speaker voiceprint deleted"
    }

    func deleteAllSpeakerVoiceprints() {
        speakerVoiceprintStore.deleteAll()
        sessionSpeakerEmbeddings.removeAll()
        enrolledSpeakerVoiceprints = []
        statusText = "All local speaker voiceprints deleted"
    }

    func setVoiceActionMacrosEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.voiceActionMacrosEnabled != enabled else { return }
        preferences.nextGenVoice.voiceActionMacrosEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Chained Voice Action Macros enabled" : "Voice Action Macros off"
    }

    func setVoiceActionMacroEnabled(id: String, enabled: Bool) {
        guard let index = preferences.nextGenVoice.voiceActionMacros.firstIndex(where: { $0.id == id }) else {
            return
        }
        guard preferences.nextGenVoice.voiceActionMacros[index].enabled != enabled else { return }
        preferences.nextGenVoice.voiceActionMacros[index].enabled = enabled
        _ = persistPreferences()
        onHotkeysChanged?(preferences)
    }

    func setVoiceActionMacroHotkey(id: String, binding: HotkeyBinding?) {
        guard let index = preferences.nextGenVoice.voiceActionMacros.firstIndex(where: { $0.id == id }) else {
            return
        }
        guard preferences.nextGenVoice.voiceActionMacros[index].hotkey != binding else { return }
        preferences.nextGenVoice.voiceActionMacros[index].hotkey = binding
        guard persistPreferences() else { return }
        onHotkeysChanged?(preferences)
        let name = preferences.nextGenVoice.voiceActionMacros[index].name
        statusText = binding.map { "\(name) hotkey: \($0.displayName)" } ?? "\(name) hotkey cleared"
    }

    func saveVoiceActionMacro(_ macro: VoiceActionMacro) {
        if let index = preferences.nextGenVoice.voiceActionMacros.firstIndex(where: { $0.id == macro.id }) {
            preferences.nextGenVoice.voiceActionMacros[index] = macro
        } else {
            preferences.nextGenVoice.voiceActionMacros.append(macro)
        }
        _ = persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Saved voice flow “\(macro.name)”"
    }

    func deleteVoiceActionMacro(id: String) {
        preferences.nextGenVoice.voiceActionMacros.removeAll { $0.id == id }
        _ = persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Deleted voice flow"
    }

    func setRetroCaptureHotkey(_ binding: HotkeyBinding) {
        guard preferences.nextGenVoice.retroCaptureHotkey != binding else { return }
        preferences.nextGenVoice.retroCaptureHotkey = binding
        guard persistPreferences() else { return }
        onHotkeysChanged?(preferences)
        statusText = "Retro-capture hotkey: \(binding.displayName)"
    }

    func setTargetLockHotkey(_ binding: HotkeyBinding) {
        guard preferences.nextGenVoice.targetLockHotkey != binding else { return }
        preferences.nextGenVoice.targetLockHotkey = binding
        guard persistPreferences() else { return }
        onHotkeysChanged?(preferences)
        statusText = "Target-lock hotkey: \(binding.displayName)"
    }

    func setWalkieTalkieHotkey(_ binding: HotkeyBinding?) {
        guard preferences.nextGenVoice.walkieTalkieHotkey != binding else { return }
        preferences.nextGenVoice.walkieTalkieHotkey = binding
        guard persistPreferences() else { return }
        onHotkeysChanged?(preferences)
        statusText = binding.map { "Ember Walkie-Talkie hotkey: \($0.displayName)" } ?? "Ember Walkie-Talkie hotkey cleared"
    }

    func setCommandModeHotkey(_ binding: HotkeyBinding?) {
        guard preferences.nextGenVoice.commandModeHotkey != binding else { return }
        preferences.nextGenVoice.commandModeHotkey = binding
        guard persistPreferences() else { return }
        onHotkeysChanged?(preferences)
        statusText = binding.map { "Command Mode hotkey: \($0.displayName)" } ?? "Command Mode hotkey cleared"
    }

    func setTargetLockMouseEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.targetLockMouseEnabled != enabled else { return }
        preferences.nextGenVoice.targetLockMouseEnabled = enabled
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = enabled ? "Target-lock mouse button enabled" : "Target-lock mouse button off"
    }

    func setTargetLockMouseButton(_ button: MouseButtonBinding) {
        guard preferences.nextGenVoice.targetLockMouseButton != button else { return }
        preferences.nextGenVoice.targetLockMouseButton = button
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = "Target-lock mouse button: \(button.displayName)"
    }

    func setRetroCaptureMouseEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.retroCaptureMouseEnabled != enabled else { return }
        preferences.nextGenVoice.retroCaptureMouseEnabled = enabled
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = enabled ? "Retro-capture mouse button enabled" : "Retro-capture mouse button off"
    }

    func setRetroCaptureMouseButton(_ button: MouseButtonBinding) {
        guard preferences.nextGenVoice.retroCaptureMouseButton != button else { return }
        preferences.nextGenVoice.retroCaptureMouseButton = button
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = "Retro-capture mouse button: \(button.displayName)"
    }

    func setWalkieTalkieMouseEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.walkieTalkieMouseEnabled != enabled else { return }
        preferences.nextGenVoice.walkieTalkieMouseEnabled = enabled
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = enabled ? "Walkie-Talkie mouse button enabled" : "Walkie-Talkie mouse button off"
    }

    func setWalkieTalkieMouseButton(_ button: MouseButtonBinding) {
        guard preferences.nextGenVoice.walkieTalkieMouseButton != button else { return }
        preferences.nextGenVoice.walkieTalkieMouseButton = button
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = "Walkie-Talkie mouse button: \(button.displayName)"
    }

    func setScrawlHotkey(_ binding: HotkeyBinding?) {
        guard preferences.nextGenVoice.scrawlHotkey != binding else { return }
        preferences.nextGenVoice.scrawlHotkey = binding
        guard persistPreferences() else { return }
        onHotkeysChanged?(preferences)
        statusText = binding.map { "Scrawl HUD hotkey: \($0.displayName)" } ?? "Scrawl HUD hotkey cleared"
    }

    func setScrawlMouseEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.scrawlMouseEnabled != enabled else { return }
        preferences.nextGenVoice.scrawlMouseEnabled = enabled
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = enabled ? "Scrawl mouse button enabled" : "Scrawl mouse button off"
    }

    func setScrawlMouseButton(_ button: MouseButtonBinding) {
        guard preferences.nextGenVoice.scrawlMouseButton != button else { return }
        preferences.nextGenVoice.scrawlMouseButton = button
        guard persistPreferences() else { return }
        onMouseShortcutsChanged?(preferences)
        statusText = "Scrawl mouse button: \(button.displayName)"
    }

    func setScrawlCapturesDirectory(_ path: String) {
        guard preferences.nextGenVoice.scrawlCapturesDirectory != path else { return }
        preferences.nextGenVoice.scrawlCapturesDirectory = path
        _ = persistPreferences()
    }

    func setScrawlPasteAttachesContactSheet(_ enabled: Bool) {
        guard preferences.nextGenVoice.scrawlPasteAttachesContactSheet != enabled else { return }
        preferences.nextGenVoice.scrawlPasteAttachesContactSheet = enabled
        _ = persistPreferences()
    }

    func setScrawlMarkupModifier(_ modifier: ScrawlMarkupModifier) {
        guard preferences.nextGenVoice.scrawlMarkupModifier != modifier else { return }
        preferences.nextGenVoice.scrawlMarkupModifier = modifier
        _ = persistPreferences()
        statusText = "Scrawl markup key: \(modifier.displayName)"
    }

    func setPerTaskAIRoutingEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.perTaskAIRoutingEnabled != enabled else { return }
        preferences.nextGenVoice.perTaskAIRoutingEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Per-task AI routing enabled" : "Using single Default AI Engine everywhere"
    }

    func setCleanupAIRouteOverride(_ route: UnifiedAIRoute?) {
        guard preferences.nextGenVoice.cleanupAIRouteOverride != route else { return }
        preferences.nextGenVoice.cleanupAIRouteOverride = route
        _ = persistPreferences()
    }

    func setAskAIRouteOverride(_ route: UnifiedAIRoute?) {
        guard preferences.nextGenVoice.askAIRouteOverride != route else { return }
        preferences.nextGenVoice.askAIRouteOverride = route
        _ = persistPreferences()
    }

    func setCommandModeAIRouteOverride(_ route: UnifiedAIRoute?) {
        guard preferences.nextGenVoice.commandModeAIRouteOverride != route else { return }
        preferences.nextGenVoice.commandModeAIRouteOverride = route
        _ = persistPreferences()
    }

    func setTranslationAIRouteOverride(_ route: UnifiedAIRoute?) {
        guard preferences.nextGenVoice.translationAIRouteOverride != route else { return }
        preferences.nextGenVoice.translationAIRouteOverride = route
        _ = persistPreferences()
    }

    struct TranslationReadinessStatus {
        let isReady: Bool
        let engineLabel: String
        let detail: String
        let languageCount: Int
    }

    var translationReadinessStatus: TranslationReadinessStatus {
        let langCount = max(translationTargetLanguageOptions.count, 8)
        if preferences.serviceMode.enabled {
            return TranslationReadinessStatus(
                isReady: true,
                engineLabel: "Cloud Service Mode",
                detail: "Ready — translates dictated speech across \(langCount)+ languages via your Service Mode provider.",
                languageCount: langCount
            )
        }
        let selectedTransInstalled = modelStatus(forProviderID: selectedTranslationModelProviderID())?.installed == true
            || !preferences.customTranslationModelPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if selectedTransInstalled {
            return TranslationReadinessStatus(
                isReady: true,
                engineLabel: translationModelLabel(for: selectedTranslationModelProviderID()),
                detail: "Ready — dedicated local TranslateGemma model is installed on-device (\(langCount) languages).",
                languageCount: langCount
            )
        }
        let mlxInstalled = installedMLXModelIDs.contains(preferences.llmCleanupLocalModelID)
            || modelStatus(forProviderID: preferences.llmCleanupLocalModelID)?.installed == true
        if mlxInstalled {
            let modelName = CleanupModelRecommendation(providerID: preferences.llmCleanupLocalModelID).displayName
            return TranslationReadinessStatus(
                isReady: true,
                engineLabel: "Apple Silicon MLX (\(modelName))",
                detail: "Ready — zero-config local translation is active on Apple Silicon across \(langCount)+ languages.",
                languageCount: langCount
            )
        }
        let activeRoute = (preferences.nextGenVoice.perTaskAIRoutingEnabled ? preferences.nextGenVoice.translationAIRouteOverride : nil)
            ?? preferences.defaultAIRoute
        if activeRoute != .localMLX, isUnifiedAIRouteReady(activeRoute) {
            return TranslationReadinessStatus(
                isReady: true,
                engineLabel: "AI Engine (\(resolvedUnifiedAILabel))",
                detail: "Ready — live translation routes through \(resolvedUnifiedAILabel) across \(langCount)+ languages.",
                languageCount: langCount
            )
        }
        return TranslationReadinessStatus(
            isReady: false,
            engineLabel: "No Translation Engine Installed",
            detail: "Download a local Apple Silicon MLX Qwen3 model in Settings → Models (recommended, zero Hugging Face token needed) or configure an AI Agent / API provider in Settings → AI.",
            languageCount: 0
        )
    }

    // MARK: - Custom Dictation Styles

    var activeCustomStyle: CustomDictationStyle? {
        guard let activeID = preferences.nextGenVoice.activeCustomStyleID else { return nil }
        return preferences.nextGenVoice.customDictationStyles.first(where: { $0.id == activeID })
    }

    var activeStyleDisplayName: String {
        activeCustomStyle?.name ?? preferences.style.displayName
    }

    var activeStyleSummary: String {
        activeCustomStyle?.summaryLine ?? preferences.style.cleanupStrategySummary
    }

    func snapshotCurrentSettingsAsCustomStyle(name: String) -> CustomDictationStyle {
        let aiMode: CustomStyleAIMode
        if !preferences.llmCleanupEnabled || preferences.style == .raw {
            aiMode = .zeroLLM
        } else if preferences.style == .neutral {
            aiMode = .smartHybrid
        } else {
            aiMode = .alwaysAI
        }
        return CustomDictationStyle(
            name: name,
            baseStyle: preferences.style,
            aiMode: aiMode,
            customPrompt: "",
            punctuationEngine: preferences.localStreamPolish.punctuationEngine,
            grammarEngine: preferences.localStreamPolish.grammarEngine,
            prosodyPunctuationEnabled: preferences.nextGenVoice.prosodyPunctuationEnabled,
            codeSpeakEnabled: preferences.nextGenVoice.codeSpeakEnabled,
            codeSpeakWrapBackticks: preferences.nextGenVoice.codeSpeakWrapBackticks,
            instantPasteSilentUpgrade: preferences.nextGenVoice.instantPasteSilentUpgradeEnabled
        )
    }

    func selectCustomStyle(id: String) {
        guard let style = preferences.nextGenVoice.customDictationStyles.first(where: { $0.id == id }) else { return }
        preferences.nextGenVoice.activeCustomStyleID = style.id
        preferences.style = style.baseStyle
        _ = persistPreferences()
        statusText = "Style: \(style.name)"
    }

    func saveCustomStyle(_ style: CustomDictationStyle, activate: Bool = true) {
        if let idx = preferences.nextGenVoice.customDictationStyles.firstIndex(where: { $0.id == style.id }) {
            preferences.nextGenVoice.customDictationStyles[idx] = style
        } else {
            preferences.nextGenVoice.customDictationStyles.append(style)
        }
        if activate {
            preferences.nextGenVoice.activeCustomStyleID = style.id
            preferences.style = style.baseStyle
        }
        _ = persistPreferences()
        statusText = activate ? "Active style: \(style.name)" : "Saved style: \(style.name)"
    }

    func deleteCustomStyle(id: String) {
        preferences.nextGenVoice.customDictationStyles.removeAll { $0.id == id }
        if preferences.nextGenVoice.activeCustomStyleID == id {
            preferences.nextGenVoice.activeCustomStyleID = nil
        }
        _ = persistPreferences()
        statusText = "Deleted custom style"
    }

    func setEmberWalkieTalkieAutoSpeakEnabled(_ enabled: Bool) {
        guard preferences.nextGenVoice.emberWalkieTalkieAutoSpeakEnabled != enabled else { return }
        preferences.nextGenVoice.emberWalkieTalkieAutoSpeakEnabled = enabled
        _ = persistPreferences()
        statusText = enabled ? "Ember Walkie-Talkie spoken replies on" : "Ember Walkie-Talkie text-only replies"
    }

    var activeMicVoiceProfile: MicVoiceProfile? {
        preferences.nextGenVoice.profile(forMicrophoneID: preferences.microphoneID)
    }

    var activeMicrophoneDisplayName: String {
        if let uid = preferences.microphoneID,
           let match = microphoneDevices.first(where: { $0.id == uid })
        {
            return match.name
        }
        return microphoneDevices.first(where: \.isDefault)?.name ?? "System Default Microphone"
    }

    func saveMicVoiceProfile(_ profile: MicVoiceProfile, enrollAsMeVoiceprint: Bool = false) {
        preferences.nextGenVoice.micVoiceProfiles.removeAll { $0.id == profile.id }
        preferences.nextGenVoice.micVoiceProfiles.insert(profile, at: 0)
        _ = persistPreferences()

        if enrollAsMeVoiceprint, let embedding = profile.voiceprintEmbedding {
            speakerVoiceprintStore.enroll(displayName: "Me", embedding: embedding)
            enrolledSpeakerVoiceprints = speakerVoiceprintStore.allVoiceprints()
        }
        statusText = "Saved mic profile for \(profile.microphoneName) (\(profile.grade.displayName))"
    }

    func deleteMicVoiceProfile(id: String) {
        preferences.nextGenVoice.micVoiceProfiles.removeAll { $0.id == id }
        _ = persistPreferences()
        statusText = "Deleted mic profile"
    }

    func setCommitTrailSize(_ size: Double) {
        let clamped = min(max(size, 0.4), 1.8)
        guard abs(preferences.nextGenVoice.commitTrailSize - clamped) > 0.005 else { return }
        preferences.nextGenVoice.commitTrailSize = clamped
        _ = persistPreferences()
    }

    func setCommitTrailSpeed(_ speed: Double) {
        let clamped = min(max(speed, 0.5), 2.5)
        guard abs(preferences.nextGenVoice.commitTrailSpeed - clamped) > 0.005 else { return }
        preferences.nextGenVoice.commitTrailSpeed = clamped
        _ = persistPreferences()
    }

    func createMacroNoteDocument(title: String, bodyMarkdown: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let document = EditorDocument(
            title: trimmedTitle.isEmpty ? "Voice Macro Note" : trimmedTitle,
            bodyMarkdown: "# \(trimmedTitle.isEmpty ? "Voice Macro Note" : trimmedTitle)\n\n\(bodyMarkdown)"
        )
        editorDocuments.insert(document, at: 0)
        selectedEditorDocumentID = document.id
        persistWorkspace()
        statusText = "Saved macro note"
    }

    func downloadCoreMLPunctuationModel() async {
        guard !isDownloadingCoreMLPunctuation else { return }
        isDownloadingCoreMLPunctuation = true
        coreMLPunctuationDownloadProgress = 0.02
        coreMLPunctuationStatusMessage = "Starting download…"
        defer { isDownloadingCoreMLPunctuation = false }

        do {
            try await CoreMLPunctuationService.shared.downloadModel { [weak self] progress, message in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.coreMLPunctuationDownloadProgress = progress
                    self.coreMLPunctuationStatusMessage = message
                }
            }
            isCoreMLPunctuationInstalled = CoreMLPunctuationService.isInstalled
            coreMLPunctuationDownloadProgress = 1.0
            coreMLPunctuationStatusMessage = "Installed on Apple Neural Engine"
            statusText = "CoreML ANE Punctuation ready"
        } catch {
            isCoreMLPunctuationInstalled = CoreMLPunctuationService.isInstalled
            coreMLPunctuationStatusMessage = error.localizedDescription
            statusText = "Punctuation model download failed"
        }
    }

    func removeCoreMLPunctuationModel() async {
        do {
            try await CoreMLPunctuationService.shared.removeInstalledModel()
            isCoreMLPunctuationInstalled = false
            coreMLPunctuationDownloadProgress = 0
            coreMLPunctuationStatusMessage = "Removed (using fast built-in rules)"
            statusText = "CoreML punctuation model removed"
        } catch {
            coreMLPunctuationStatusMessage = error.localizedDescription
        }
    }

    func performLocalFastCleanup(
        rawTranscript: String,
        style: StyleProfile,
        ephemeralVocabulary: [String] = [],
        prosodyAnalysis: ProsodyAnalysis? = nil,
        codeSnapshot: RepoCodeSnapshot? = nil
    ) async -> LocalDictationCleanupOutcome {
        let custom = activeCustomStyle
        var effectivePolish = preferences.localStreamPolish
        if let custom {
            effectivePolish.punctuationEngine = custom.punctuationEngine
            effectivePolish.grammarEngine = custom.grammarEngine
        }
        let effectiveProsody = custom?.prosodyPunctuationEnabled ?? preferences.nextGenVoice.prosodyPunctuationEnabled
        let effectiveCodeEnabled = custom?.codeSpeakEnabled ?? preferences.nextGenVoice.codeSpeakEnabled
        let effectiveBackticks = custom?.codeSpeakWrapBackticks ?? preferences.nextGenVoice.codeSpeakWrapBackticks

        return await LocalDictationCleanupService.clean(
            rawTranscript: rawTranscript,
            style: custom?.baseStyle ?? style,
            dictionaryTerms: preferences.dictionaryTerms,
            dictionaryEntries: preferences.dictionaryEntries,
            ephemeralVocabulary: ephemeralVocabulary,
            polishConfig: effectivePolish,
            engineClient: engineClient,
            prosodyAnalysis: effectiveProsody ? prosodyAnalysis : nil,
            prosodyPunctuationEnabled: effectiveProsody,
            codeSnapshot: effectiveCodeEnabled ? codeSnapshot : nil,
            codeSpeakWrapBackticks: effectiveBackticks
        )
    }

    private func enrichedAppContext(_ appContext: String, customStyle: CustomDictationStyle?) -> String {
        guard let prompt = customStyle?.customPrompt.trimmingCharacters(in: .whitespacesAndNewlines),
              !prompt.isEmpty else {
            return appContext
        }
        if appContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Custom Style (\(customStyle?.name ?? "Custom")): \(prompt)"
        }
        return "\(appContext)\nCustom Style (\(customStyle?.name ?? "Custom")): \(prompt)"
    }

    func performLLMUpgradeCleanup(
        rawTranscript: String,
        style: StyleProfile,
        appContext: String = "",
        ephemeralVocabulary: [String] = [],
        codeSnapshot: RepoCodeSnapshot? = nil
    ) async -> CleanupResult? {
        let custom = activeCustomStyle
        let effectiveStyle = custom?.baseStyle ?? style
        if let custom, custom.aiMode == .zeroLLM {
            return nil
        }
        guard preferences.llmCleanupEnabled, (custom?.aiMode == .alwaysAI || effectiveStyle != .raw) else { return nil }
        let effectiveContext = enrichedAppContext(appContext, customStyle: custom)
        let codeVocabulary = codeSnapshot?.vocabularyTerms ?? []
        let mergedEphemeral = LocalDictationCleanupService.mergeVocabularyTerms(ephemeralVocabulary, codeVocabulary)
        let mergedDictionaryTerms = LocalDictationCleanupService.mergeVocabularyTerms(
            preferences.dictionaryTerms,
            mergedEphemeral
        )

        if preferences.serviceMode.enabled {
            let instructions = MLXLocalCleanupService.systemPrompt(
                style: effectiveStyle,
                dictionaryTerms: mergedDictionaryTerms,
                appContext: effectiveContext
            )
            if let response = await runServiceModeLLM(
                systemPrompt: instructions,
                userPrompt: "Transcript:\n\(rawTranscript)",
                isCleanup: true,
                agentTimeoutSeconds: 2.2
            ) {
                let sanitized = MLXLocalCleanupService.sanitizeOutput(response)
                if !sanitized.isEmpty {
                    let finalUpgraded = applyPostLLMCodeSpeakIfNeeded(sanitized, codeSnapshot: codeSnapshot)
                    return CleanupResult(text: finalUpgraded, cleanupApplied: true, llmApplied: true, llmFallbackReason: nil)
                }
            }
            return nil
        }

        do {
            let result: CleanupResult?
            switch preferences.llmCleanupBackend {
            case .aiConfiguration:
                result = try await runDictationCleanup(
                    via: resolvedUnifiedAIRoute(),
                    rawTranscript: rawTranscript,
                    style: effectiveStyle,
                    appContext: effectiveContext,
                    dictionaryTerms: mergedDictionaryTerms
                )
            case .agent:
                result = try await runDictationCleanup(
                    via: .agent(agentID: preferences.llmCleanupAgentID),
                    rawTranscript: rawTranscript,
                    style: effectiveStyle,
                    appContext: effectiveContext,
                    dictionaryTerms: mergedDictionaryTerms
                )
            case .localMLX:
                let cleaned = try await MLXLocalCleanupService.shared.cleanup(
                    rawTranscript: rawTranscript,
                    style: effectiveStyle,
                    dictionaryTerms: mergedDictionaryTerms,
                    appContext: effectiveContext,
                    providerID: preferences.llmCleanupLocalModelID
                )
                result = CleanupResult(text: cleaned, cleanupApplied: true, llmApplied: true, llmFallbackReason: nil)
            case .textLLM:
                result = try await runDictationCleanup(
                    via: .textLLM(provider: preferences.llmCleanupProvider ?? preferences.textLLMDefaultProvider),
                    rawTranscript: rawTranscript,
                    style: effectiveStyle,
                    appContext: effectiveContext,
                    dictionaryTerms: mergedDictionaryTerms
                )
            }
            guard let result, result.llmApplied, !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let finalUpgraded = applyPostLLMCodeSpeakIfNeeded(result.text, codeSnapshot: codeSnapshot)
            return CleanupResult(
                text: finalUpgraded,
                cleanupApplied: true,
                llmApplied: true,
                llmFallbackReason: result.llmFallbackReason
            )
        } catch {
            return nil
        }
    }

    private func applyPostLLMCodeSpeakIfNeeded(_ text: String, codeSnapshot: RepoCodeSnapshot?) -> String {
        guard preferences.nextGenVoice.codeSpeakEnabled, let codeSnapshot else {
            return text
        }
        return CodeSpeakFormatter.format(
            text,
            snapshot: codeSnapshot,
            wrapInBackticks: preferences.nextGenVoice.codeSpeakWrapBackticks
        )
    }

    func performCleanup(
        rawTranscript: String,
        style: StyleProfile,
        appContext: String = "",
        ephemeralVocabulary: [String] = [],
        prosodyAnalysis: ProsodyAnalysis? = nil,
        codeSnapshot: RepoCodeSnapshot? = nil
    ) async throws -> CleanupResult {
        let codeVocabulary = codeSnapshot?.vocabularyTerms ?? []
        let combinedEphemeral = LocalDictationCleanupService.mergeVocabularyTerms(ephemeralVocabulary, codeVocabulary)
        let mergedDictionaryTerms = LocalDictationCleanupService.mergeVocabularyTerms(
            preferences.dictionaryTerms,
            combinedEphemeral
        )

        // Fast on-device, zero-LLM pass: spoken self-correction resolver + configurable local punctuation
        // (CoreML ANE or fast rules) + configurable local grammar (Harper Rust and/or macOS NSSpellChecker)
        // + Live Repo Code Speak (#4) + Prosody-Aware Punctuation (#3).
        let localOutcome = await performLocalFastCleanup(
            rawTranscript: rawTranscript,
            style: style,
            ephemeralVocabulary: ephemeralVocabulary,
            prosodyAnalysis: prosodyAnalysis,
            codeSnapshot: codeSnapshot
        )

        // Tier 1 — Pure / Zero-LLM custom style: always returns instant local self-correction + grammar.
        let customStyle = activeCustomStyle
        if customStyle?.aiMode == .zeroLLM || (customStyle == nil && style == .raw) {
            return CleanupResult(
                text: localOutcome.text,
                cleanupApplied: localOutcome.cleanupApplied,
                llmApplied: false,
                llmFallbackReason: nil
            )
        }

        // Tier 2 — Neutral (Standard) or Smart Hybrid custom style:
        // Handles clean speech locally in <15 ms with zero LLM calls, escalating ONLY on ambiguous repairs.
        let shouldInvokeLLM: Bool
        if let customStyle {
            switch customStyle.aiMode {
            case .zeroLLM:
                shouldInvokeLLM = false
            case .smartHybrid:
                shouldInvokeLLM = preferences.llmCleanupEnabled && localOutcome.needsLLMEscalation
            case .alwaysAI:
                shouldInvokeLLM = preferences.llmCleanupEnabled
            }
        } else if style == .neutral {
            shouldInvokeLLM = preferences.llmCleanupEnabled && localOutcome.needsLLMEscalation
        } else {
            // Tier 3 — Professional / Concise / Expanded: LLM-first style rewriting.
            shouldInvokeLLM = preferences.llmCleanupEnabled
        }

        if !shouldInvokeLLM {
            return CleanupResult(
                text: localOutcome.text,
                cleanupApplied: localOutcome.cleanupApplied,
                llmApplied: false,
                llmFallbackReason: nil
            )
        }

        let effectiveStyle = customStyle?.baseStyle ?? style
        let effectiveContext = enrichedAppContext(appContext, customStyle: customStyle)

        if preferences.serviceMode.enabled {
            let instructions = MLXLocalCleanupService.systemPrompt(
                style: effectiveStyle,
                dictionaryTerms: mergedDictionaryTerms,
                appContext: effectiveContext
            )
            if let response = await runServiceModeLLM(
                systemPrompt: instructions,
                userPrompt: "Transcript:\n\(rawTranscript)",
                isCleanup: true,
                agentTimeoutSeconds: 5.0
            ) {
                let sanitized = MLXLocalCleanupService.sanitizeOutput(response)
                if !sanitized.isEmpty {
                    return CleanupResult(
                        text: sanitized,
                        cleanupApplied: true,
                        llmApplied: true,
                        llmFallbackReason: nil
                    )
                }
            }
            return CleanupResult(
                text: localOutcome.text,
                cleanupApplied: localOutcome.cleanupApplied,
                llmApplied: false,
                llmFallbackReason: "Service Mode LLM fallback to local grammar & self-correction"
            )
        }

        switch preferences.llmCleanupBackend {
        case .aiConfiguration:
            if let result = try await runDictationCleanup(
                via: resolvedUnifiedAIRoute(),
                rawTranscript: rawTranscript,
                style: effectiveStyle,
                appContext: effectiveContext,
                dictionaryTerms: mergedDictionaryTerms
            ) {
                return result
            }

        case .agent:
            if let result = try await runDictationCleanup(
                via: .agent(agentID: preferences.llmCleanupAgentID),
                rawTranscript: rawTranscript,
                style: effectiveStyle,
                appContext: effectiveContext,
                dictionaryTerms: mergedDictionaryTerms
            ) {
                return result
            }

        case .localMLX:
            do {
                let cleaned = try await MLXLocalCleanupService.shared.cleanup(
                    rawTranscript: rawTranscript,
                    style: effectiveStyle,
                    dictionaryTerms: mergedDictionaryTerms,
                    appContext: effectiveContext,
                    providerID: preferences.llmCleanupLocalModelID
                )
                return CleanupResult(
                    text: cleaned,
                    cleanupApplied: true,
                    llmApplied: true,
                    llmFallbackReason: nil
                )
            } catch {
                if let fallback = try? await engineClient.cleanup(
                    CleanupRequest(
                        rawTranscript: rawTranscript,
                        style: effectiveStyle,
                        dictionaryTerms: mergedDictionaryTerms,
                        dictionaryEntries: CleanupRequest.entries(from: preferences.dictionaryEntries),
                        appContext: effectiveContext,
                        llm: preferences.resolvedLLMCleanupConfig()
                    )
                ), fallback.llmApplied {
                    return fallback
                }
                return CleanupResult(
                    text: localOutcome.text,
                    cleanupApplied: localOutcome.cleanupApplied,
                    llmApplied: false,
                    llmFallbackReason: "MLX-Swift: \(error.localizedDescription)"
                )
            }

        case .textLLM:
            if preferences.resolvedLLMCleanupConfig() == nil {
                let unified = resolvedUnifiedAIRoute()
                if case .agent = unified,
                   let result = try await runDictationCleanup(
                       via: unified,
                       rawTranscript: rawTranscript,
                       style: effectiveStyle,
                       appContext: effectiveContext,
                       dictionaryTerms: mergedDictionaryTerms
                   ) {
                    return result
                }
            }
        }

        if let engineResult = try? await engineClient.cleanup(
            CleanupRequest(
                rawTranscript: rawTranscript,
                style: effectiveStyle,
                dictionaryTerms: mergedDictionaryTerms,
                dictionaryEntries: CleanupRequest.entries(from: preferences.dictionaryEntries),
                appContext: appContext,
                llm: preferences.resolvedLLMCleanupConfig()
            )
        ), engineResult.llmApplied {
            return engineResult
        }

        return CleanupResult(
            text: localOutcome.text,
            cleanupApplied: localOutcome.cleanupApplied,
            llmApplied: false,
            llmFallbackReason: nil
        )
    }

    func cleanupSelectedTranscriptionNote() async {
        guard let note = selectedTranscriptionNote else { return }
        do {
            let result = try await performCleanup(
                rawTranscript: note.body,
                style: .neutral,
                appContext: "OmniCadence Notes"
            )
            updateSelectedTranscriptionNote(body: result.text)
            statusText = "Note cleaned"
        } catch {
            statusText = "Note cleanup failed"
        }
    }

    func sendSelectedSubjectToEditor() {
        guard let subject = selectedTranscriptionSubject else { return }
        let document = EditorDocument.from(subject: subject, prompt: "Draft a document using the subject notes as context.")
        editorDocuments.insert(document, at: 0)
        selectedEditorDocumentID = document.id
        editorWorkspaceMode = .documents
        persistWorkspace()
        statusText = "Subject sent to editor"
    }

    @discardableResult
    func sendCurrentConversationToEditor() async -> Bool {
        if let detail = selectedConversationDetail {
            return sendConversationDetailToEditor(detail)
        }
        guard let session = conversationSessions.first else {
            statusText = "No conversation selected"
            return false
        }
        return await sendConversationSessionToEditor(session)
    }

    @discardableResult
    func sendConversationSessionToEditor(_ session: ConversationSession) async -> Bool {
        guard !isConversationRecording else {
            statusText = "Stop recording before editing saved conversations"
            return false
        }

        do {
            let detail: ConversationDetail
            if let currentDetail = selectedConversationDetail, currentDetail.session.id == session.id {
                detail = currentDetail
            } else {
                detail = try await engineClient.conversationDetail(sessionID: session.id)
                selectedConversationDetail = detail
            }
            return sendConversationDetailToEditor(detail)
        } catch {
            statusText = "Conversation unavailable"
            return false
        }
    }

    @discardableResult
    func sendConversationDetailToEditor(_ detail: ConversationDetail) -> Bool {
        let document = EditorDocument.from(conversation: detail)
        editorDocuments.insert(document, at: 0)
        selectedEditorDocumentID = document.id
        persistWorkspace()
        statusText = "\(detail.session.title) sent to editor"
        return true
    }

    func createEditorDocument(title: String = "Untitled") {
        let document = EditorDocument(title: title, bodyMarkdown: "# \(title)\n\n")
        editorDocuments.insert(document, at: 0)
        selectedEditorDocumentID = document.id
        persistWorkspace()
        statusText = "Document created"
    }

    func selectEditorDocument(_ documentID: String) {
        selectedEditorDocumentID = documentID
        if let document = selectedEditorDocument,
           let subjectID = document.sourceSubjectID {
            selectExistingAskAIThread(forSubjectID: subjectID)
        }
    }

    func updateSelectedEditorDocument(title: String? = nil, bodyMarkdown: String? = nil, style: EditorDocumentStyle? = nil) {
        guard let documentID = selectedEditorDocument?.id,
              let index = editorDocuments.firstIndex(where: { $0.id == documentID }) else { return }
        if let title {
            editorDocuments[index].title = title
        }
        if let bodyMarkdown {
            editorDocuments[index].bodyMarkdown = bodyMarkdown
        }
        if let style {
            editorDocuments[index].style = style
        }
        editorDocuments[index].updatedAt = OmniWorkspaceClock.now()
        persistWorkspace()
    }

    func improveSelectedEditorDocumentWithAI(instruction: String = "Improve spelling, grammar, clarity, and formatting. Preserve the author's meaning.") async {
        guard let document = selectedEditorDocument else { return }
        if document.sourceSubjectID != nil {
            prepareAskAIForSelectedEditorDocument()
        }
        let route = effectiveAskAIRoute(for: selectedAskAIThread)
        guard isUnifiedAIRouteReady(route) else {
            statusText = "Configure an AI provider or agent in Settings → AI first"
            return
        }

        statusText = "Editing with AI"
        do {
            let prompt = "\(instruction)\n\nReturn the full revised Markdown document."
            let revised = try await runUnifiedAI(
                messages: [
                    AIChatMessage(role: .system, content: "You are a precise Markdown editor. Return only the full revised Markdown document with no preamble."),
                    AIChatMessage(role: .user, content: "\(prompt)\n\nDocument:\n\(document.aiContext)"),
                ],
                routeOverride: route,
                modelOverride: selectedAskAIThread?.modelOverride
            )
            updateSelectedEditorDocument(bodyMarkdown: revised)
            statusText = "Document updated"
        } catch {
            statusText = "AI edit failed"
        }
    }

    func exportSelectedEditorDocumentMarkdown() {
        guard let document = selectedEditorDocument else { return }
        do {
            let url = try OmniWorkspaceArchive.writeMarkdown(document, rootURL: ConversationArchive.defaultRootURL())
            NSWorkspace.shared.activateFileViewerSelecting([url])
            statusText = "Markdown exported"
        } catch {
            statusText = "Markdown export failed"
        }
    }

    func exportSelectedEditorDocumentDocx() {
        guard let document = selectedEditorDocument else { return }
        do {
            let url = try OmniWorkspaceArchive.writeDocx(document, rootURL: ConversationArchive.defaultRootURL())
            NSWorkspace.shared.activateFileViewerSelecting([url])
            statusText = "DOCX exported"
        } catch {
            statusText = "DOCX export failed"
        }
    }

    func createAskAIThread(title: String = "Ask AI", subjectID: String? = nil) {
        let thread = AskAIThread(
            title: title,
            subjectID: subjectID
        )
        askAIThreads.insert(thread, at: 0)
        selectedAskAIThreadID = thread.id
        askAIPromptDraft = ""
        persistWorkspace()
        statusText = "AI thread created"
    }

    func clearAskAIThreads() {
        let count = askAIThreads.count
        guard count > 0 else {
            statusText = "AI threads already empty"
            return
        }
        askAIThreads.removeAll()
        selectedAskAIThreadID = nil
        askAIPromptDraft = ""
        isAskAISending = false
        persistWorkspace()
        statusText = count == 1 ? "AI thread cleared" : "\(count) AI threads cleared"
    }

    func selectAskAIThread(_ threadID: String) {
        selectedAskAIThreadID = threadID
        guard let thread = askAIThreads.first(where: { $0.id == threadID }),
              let subjectID = thread.subjectID,
              transcriptionSubjects.contains(where: { $0.id == subjectID }) else { return }
        selectedTranscriptionSubjectID = subjectID
        selectedTranscriptionNoteID = selectedTranscriptionSubject?.notes.first?.id
    }

    var askAIProviderChoices: [TextLLMProviderKind] {
        textLLMProviderChoices(selected: selectedAskAIThread?.providerOverride)
    }

    var conversationAIProviderChoices: [TextLLMProviderKind] {
        textLLMProviderChoices(selected: conversationAIProviderOverride)
    }

    var selectedAskAIProvider: TextLLMProviderKind {
        selectedAskAIThread?.providerOverride
            ?? configuredTextLLMConfiguration()?.provider
            ?? preferences.textLLMDefaultProvider
    }

    var selectedAskAIModel: String {
        let threadModel = selectedAskAIThread?.modelOverride?.nilIfEmpty
        if let threadModel {
            return threadModel
        }

        return preferences.textLLMConfiguration(for: selectedAskAIProvider).trimmedModel
    }

    var selectedAskAIWebSearchEnabled: Bool {
        selectedAskAIThread?.webSearchEnabled ?? false
    }

    var selectedConversationAIProvider: TextLLMProviderKind {
        conversationAIProviderOverride
            ?? configuredTextLLMConfiguration()?.provider
            ?? preferences.textLLMDefaultProvider
    }

    var selectedConversationAIModel: String {
        if let model = conversationAIModelOverride?.nilIfEmpty {
            return model
        }
        return preferences.textLLMConfiguration(for: selectedConversationAIProvider).trimmedModel
    }

    func askAIProviderLabel(_ provider: TextLLMProviderKind) -> String {
        preferences.textLLMConfiguration(for: provider).displayName
    }

    func askAIModelChoices(for provider: TextLLMProviderKind) -> [String] {
        let discovered = textLLMModelOptions[provider] ?? []
        let configured = preferences.textLLMConfiguration(for: provider).trimmedModel
        let selected = selectedAskAIProvider == provider ? selectedAskAIModel : ""
        return (discovered + [configured, selected])
            .compactMap(\.nilIfEmpty)
            .uniquePreservingOrder()
    }

    func conversationAIModelChoices(for provider: TextLLMProviderKind) -> [String] {
        let discovered = textLLMModelOptions[provider] ?? []
        let configured = preferences.textLLMConfiguration(for: provider).trimmedModel
        let selected = selectedConversationAIProvider == provider ? selectedConversationAIModel : ""
        return (discovered + [configured, selected])
            .compactMap(\.nilIfEmpty)
            .uniquePreservingOrder()
    }

    func effectiveAskAIRoute(for thread: AskAIThread?) -> UnifiedAIRoute {
        if let routeOverride = thread?.routeOverride {
            return routeOverride
        }
        if let providerOverride = thread?.providerOverride {
            return .textLLM(provider: providerOverride)
        }
        return preferences.defaultAIRoute
    }

    var effectiveConversationAIRoute: UnifiedAIRoute {
        if let routeOverride = conversationAIRouteOverride {
            return routeOverride
        }
        if let providerOverride = conversationAIProviderOverride {
            return .textLLM(provider: providerOverride)
        }
        return preferences.defaultAIRoute
    }

    var selectedAskAIRoutePickerID: String {
        if let route = selectedAskAIThread?.routeOverride {
            return route.pickerID
        }
        if let provider = selectedAskAIThread?.providerOverride {
            return UnifiedAIRoute.textLLM(provider: provider).pickerID
        }
        return "default"
    }

    var selectedConversationAIRoutePickerID: String {
        if let route = conversationAIRouteOverride {
            return route.pickerID
        }
        if let provider = conversationAIProviderOverride {
            return UnifiedAIRoute.textLLM(provider: provider).pickerID
        }
        return "default"
    }

    var resolvedSelectedAskAIRoute: UnifiedAIRoute {
        resolvedUnifiedAIRoute(override: effectiveAskAIRoute(for: selectedAskAIThread))
    }

    var resolvedSelectedConversationAIRoute: UnifiedAIRoute {
        resolvedUnifiedAIRoute(override: effectiveConversationAIRoute)
    }

    func setSelectedAskAIRoutePickerID(_ pickerID: String) {
        guard let index = ensureAskAIThreadForCurrentSelection() else { return }
        if pickerID == "default" {
            askAIThreads[index].routeOverride = nil
            askAIThreads[index].providerOverride = nil
            askAIThreads[index].modelOverride = nil
            askAIThreads[index].updatedAt = OmniWorkspaceClock.now()
            persistWorkspace()
            statusText = "Ask AI → AI Configuration (\(resolvedUnifiedAILabel))"
            return
        }
        let route = UnifiedAIRoute(pickerID: pickerID)
        askAIThreads[index].routeOverride = route
        if case .textLLM(let provider) = route {
            askAIThreads[index].providerOverride = provider
            askAIThreads[index].modelOverride = preferences.textLLMConfiguration(for: provider).trimmedModel.nilIfEmpty
        } else {
            askAIThreads[index].providerOverride = nil
            askAIThreads[index].modelOverride = nil
        }
        askAIThreads[index].updatedAt = OmniWorkspaceClock.now()
        persistWorkspace()
        statusText = "Ask AI → \(unifiedAIRouteLabel(route))"
    }

    func setSelectedConversationAIRoutePickerID(_ pickerID: String) {
        if pickerID == "default" {
            conversationAIRouteOverride = nil
            conversationAIProviderOverride = nil
            conversationAIModelOverride = nil
            statusText = "Conversation AI → AI Configuration (\(resolvedUnifiedAILabel))"
            return
        }
        let route = UnifiedAIRoute(pickerID: pickerID)
        conversationAIRouteOverride = route
        if case .textLLM(let provider) = route {
            conversationAIProviderOverride = provider
            conversationAIModelOverride = preferences.textLLMConfiguration(for: provider).trimmedModel.nilIfEmpty
        } else {
            conversationAIProviderOverride = nil
            conversationAIModelOverride = nil
        }
        statusText = "Conversation AI → \(unifiedAIRouteLabel(route))"
    }

    func setSelectedAskAIProvider(_ provider: TextLLMProviderKind) {
        setSelectedAskAIRoutePickerID(UnifiedAIRoute.textLLM(provider: provider).pickerID)
    }

    func setSelectedAskAIModel(_ modelName: String) {
        guard let index = ensureAskAIThreadForCurrentSelection() else { return }

        askAIThreads[index].modelOverride = modelName.nilIfEmpty
        askAIThreads[index].updatedAt = OmniWorkspaceClock.now()
        persistWorkspace()
        statusText = modelName.nilIfEmpty.map { "Ask AI model: \($0)" } ?? "Ask AI model cleared"
    }

    func setSelectedAskAIWebSearchEnabled(_ enabled: Bool) {
        guard let index = ensureAskAIThreadForCurrentSelection() else { return }

        guard askAIThreads[index].webSearchEnabled != enabled else { return }
        askAIThreads[index].webSearchEnabled = enabled
        askAIThreads[index].updatedAt = OmniWorkspaceClock.now()
        persistWorkspace()
        statusText = enabled ? "Ask AI web search on" : "Ask AI web search off"
    }

    func setSelectedConversationAIProvider(_ provider: TextLLMProviderKind) {
        setSelectedConversationAIRoutePickerID(UnifiedAIRoute.textLLM(provider: provider).pickerID)
    }

    func setSelectedConversationAIModel(_ modelName: String) {
        conversationAIModelOverride = modelName.nilIfEmpty
        statusText = modelName.nilIfEmpty.map { "Conversation AI model: \($0)" } ?? "Conversation AI model cleared"
    }

    func setSelectedConversationAIWebSearchEnabled(_ enabled: Bool) {
        guard conversationAIWebSearchEnabled != enabled else { return }
        conversationAIWebSearchEnabled = enabled
        statusText = enabled ? "Conversation AI web search on" : "Conversation AI web search off"
    }

    var conversationAIContextSummary: String {
        if let activeConversation {
            return "\(activeConversation.title) / live transcript"
        }
        if let selectedConversationDetail {
            return "\(selectedConversationDetail.session.title) / saved transcript"
        }
        return "Open or record a conversation to ask about it"
    }

    func clearConversationAIChat() {
        conversationAIMessages = []
        conversationAIPromptDraft = ""
        conversationAIContextSessionID = nil
        statusText = "Conversation AI cleared"
    }

    func sendConversationAIMessage() async {
        let prompt = conversationAIPromptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        guard !isConversationAISending else { return }
        let route = effectiveConversationAIRoute
        guard isUnifiedAIRouteReady(route) else {
            statusText = "Configure an AI provider or agent in Settings → AI first"
            return
        }
        guard let detail = await conversationDetailForAIChat() else {
            statusText = "No conversation selected"
            return
        }
        guard detail.segments.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            statusText = "No transcript yet"
            return
        }

        if conversationAIContextSessionID != detail.session.id {
            conversationAIMessages = []
            conversationAIContextSessionID = detail.session.id
        }

        let history = conversationAIMessages
        conversationAIPromptDraft = ""
        isConversationAISending = true
        conversationAIMessages.append(AskAIMessage(role: .user, text: prompt))
        statusText = "Asking conversation AI"
        defer { isConversationAISending = false }

        do {
            let reply = try await OmniAIToolExecutor.runConversationWithTools(
                messages: ConversationAIChatContext.messages(history: history, question: prompt),
                attachments: [ConversationAIChatContext.transcriptAttachment(for: detail)],
                webSearchEnabled: conversationAIWebSearchEnabled,
                surface: .conversationChat,
                routeOverride: route,
                modelOverride: conversationAIModelOverride,
                model: self
            )
            conversationAIMessages.append(AskAIMessage(role: .assistant, text: reply))
            statusText = "Conversation AI replied"
        } catch {
            conversationAIMessages.append(AskAIMessage(role: .assistant, text: "AI request failed: \(error.localizedDescription)"))
            statusText = "Conversation AI failed"
        }
    }

    func prepareAskAIForSelectedSubject() {
        guard let subject = selectedTranscriptionSubject else { return }
        let index = selectOrCreateAskAIThread(for: subject)
        upsertSubjectContext(subject, inThreadAt: index)
        persistWorkspace()
    }

    func prepareAskAIForSelectedEditorDocument() {
        guard let document = selectedEditorDocument,
              let subject = subject(forID: document.sourceSubjectID) else { return }
        let index = selectOrCreateAskAIThread(for: subject)
        upsertSubjectContext(subject, inThreadAt: index)
        persistWorkspace()
    }

    func addSelectedSubjectToAskAI() {
        guard let subject = selectedTranscriptionSubject else { return }
        let index = selectOrCreateAskAIThread(for: subject)
        upsertSubjectContext(subject, inThreadAt: index)
        persistWorkspace()
        statusText = "\(subject.title) AI session ready"
    }

    func addSelectedTranscriptionNoteToAskAI() {
        guard let note = selectedTranscriptionNote,
              let subject = selectedTranscriptionSubject else { return }
        let index = selectOrCreateAskAIThread(for: subject)
        upsertSubjectContext(subject, inThreadAt: index)
        addAttachment(
            AskAIContextAttachment(
                kind: .transcript,
                title: note.title,
                text: "# \(note.title)\n\n\(note.body.trimmingCharacters(in: .whitespacesAndNewlines))"
            ),
            toThreadAt: index,
            status: "\(note.title) added to \(subject.title)"
        )
    }

    func addSelectedEditorDocumentToAskAI() {
        guard let document = selectedEditorDocument else { return }
        if let subject = subject(forID: document.sourceSubjectID) {
            let index = selectOrCreateAskAIThread(for: subject)
            upsertSubjectContext(subject, inThreadAt: index)
            addAttachment(
                AskAIContextAttachment(document: document),
                toThreadAt: index,
                status: "\(document.title) added to \(subject.title)"
            )
            return
        }
        addAttachmentToSelectedAskAIThread(AskAIContextAttachment(document: document))
    }

    @discardableResult
    func addConversationToAskAI(_ detail: ConversationDetail) -> Bool {
        addAttachmentToSelectedAskAIThread(AskAIContextAttachment(conversation: detail))
        return true
    }

    @discardableResult
    func addCurrentConversationToAskAI() async -> Bool {
        if let detail = selectedConversationDetail {
            return addConversationToAskAI(detail)
        }
        guard let session = conversationSessions.first else {
            statusText = "No conversation selected"
            return false
        }
        return await addConversationSessionToAskAI(session)
    }

    @discardableResult
    func addConversationSessionToAskAI(_ session: ConversationSession) async -> Bool {
        guard !isConversationRecording else {
            statusText = "Stop recording before adding saved conversations to AI"
            return false
        }

        do {
            let detail: ConversationDetail
            if let currentDetail = selectedConversationDetail, currentDetail.session.id == session.id {
                detail = currentDetail
            } else {
                detail = try await engineClient.conversationDetail(sessionID: session.id)
                selectedConversationDetail = detail
            }
            addConversationToAskAI(detail)
            statusText = "\(detail.session.title) added to Ask AI"
            return true
        } catch {
            statusText = "Conversation unavailable"
            return false
        }
    }

    func addTranscriptToAskAI(_ transcript: EngineTranscriptRecord) {
        addAttachmentToSelectedAskAIThread(AskAIContextAttachment(transcript: transcript))
        statusText = "Transcript added to Ask AI"
    }

    func addLatestTranscriptToAskAI() {
        guard let transcript = transcripts.first else {
            statusText = "No transcripts available"
            return
        }
        addTranscriptToAskAI(transcript)
    }

    func addURLToAskAI(url: URL) {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let attachment = AskAIAttachmentLoader.attachment(for: url)
        addAttachmentToSelectedAskAIThread(attachment)
        statusText = "\(attachment.title) added to Ask AI"
    }

    func addFileToAskAI(url: URL) {
        addURLToAskAI(url: url)
    }

    func addImageToAskAI(url: URL) {
        addURLToAskAI(url: url)
    }

    func addAudioToAskAI(url: URL) {
        addURLToAskAI(url: url)
    }

    func sendAskAIMessage() async {
        let prompt = askAIPromptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        if askAIThreads.isEmpty {
            createAskAIThread()
        }
        guard let threadID = selectedAskAIThread?.id,
              let index = askAIThreads.firstIndex(where: { $0.id == threadID }) else {
            statusText = "Configure an AI provider or agent in Settings → AI first"
            return
        }
        let delegateToEmber = isEmberDelegationActive
            && askAIThreads[index].routeOverride == nil
            && askAIThreads[index].providerOverride == nil
        let route = effectiveAskAIRoute(for: askAIThreads[index])
        guard delegateToEmber || isUnifiedAIRouteReady(route) else {
            statusText = "Configure an AI provider or agent in Settings → AI first"
            return
        }

        askAIPromptDraft = ""
        isAskAISending = true
        let userMessage = AskAIMessage(role: .user, text: prompt)
        askAIThreads[index].messages.append(userMessage)
        if askAIThreads[index].subjectID == nil, askAIThreads[index].messages.count == 1 {
            askAIThreads[index].title = String(prompt.prefix(54))
        }
        askAIThreads[index].updatedAt = OmniWorkspaceClock.now()
        persistWorkspace()

        do {
            let reply: String
            if delegateToEmber {
                let attachmentSummary = askAIThreads[index].attachments
                    .map { "[\($0.title)]\n\($0.text.prefix(1_200))" }
                    .joined(separator: "\n\n")
                let combinedPrompt = attachmentSummary.isEmpty
                    ? prompt
                    : "\(prompt)\n\nAttached context:\n\(attachmentSummary)"
                reply = try await EmberClient.sendMessage(
                    prompt: combinedPrompt,
                    config: preferences.emberDelegation,
                    apiToken: effectiveEmberAPIToken
                )
            } else {
                var outboundMessages: [AIChatMessage] = [
                    AIChatMessage(role: .system, content: AskPromptBuilder.agenticSystemPrompt),
                ]
                outboundMessages.append(contentsOf: askAIThreads[index].messages.map {
                    AIChatMessage(role: $0.role, content: $0.text)
                })
                let outboundAttachments = askAIThreads[index].attachments.map(AIChatAttachment.init)
                reply = try await OmniAIToolExecutor.runConversationWithTools(
                    messages: outboundMessages,
                    attachments: outboundAttachments,
                    webSearchEnabled: askAIThreads[index].webSearchEnabled,
                    surface: .askAIWorkspace,
                    routeOverride: route,
                    modelOverride: askAIThreads[index].modelOverride,
                    model: self
                )
            }
            if let updatedIndex = askAIThreads.firstIndex(where: { $0.id == threadID }) {
                askAIThreads[updatedIndex].messages.append(AskAIMessage(role: .assistant, text: reply))
                askAIThreads[updatedIndex].updatedAt = OmniWorkspaceClock.now()
            }
            statusText = delegateToEmber ? "Ember replied" : "AI replied"
        } catch {
            if let updatedIndex = askAIThreads.firstIndex(where: { $0.id == threadID }) {
                askAIThreads[updatedIndex].messages.append(AskAIMessage(role: .assistant, text: "AI request failed: \(error.localizedDescription)"))
                askAIThreads[updatedIndex].updatedAt = OmniWorkspaceClock.now()
            }
            statusText = "AI request failed"
        }
        isAskAISending = false
        persistWorkspace()
    }

    private func addAttachmentToSelectedAskAIThread(_ attachment: AskAIContextAttachment) {
        guard let index = ensureAskAIThreadForCurrentSelection() else { return }
        addAttachment(attachment, toThreadAt: index)
    }

    private func addAttachment(_ attachment: AskAIContextAttachment, toThreadAt index: Int, status: String = "Context added") {
        guard askAIThreads.indices.contains(index) else { return }
        askAIThreads[index].attachments.append(attachment)
        askAIThreads[index].updatedAt = OmniWorkspaceClock.now()
        persistWorkspace()
        statusText = status
    }

    var askAIProviderSummary: String {
        let subject = selectedAskAIThread.flatMap { subjectLabel(for: $0) }.map { "\($0) • " } ?? ""
        let resolved = resolvedSelectedAskAIRoute
        switch resolved {
        case .textLLM(let provider):
            let cfg = preferences.textLLMConfiguration(for: provider)
            let modelName = selectedAskAIModel.isEmpty ? (cfg.trimmedModel.isEmpty ? "No model selected" : cfg.trimmedModel) : selectedAskAIModel
            let web = selectedAskAIWebSearchEnabled ? " • Web search" : ""
            return "\(subject)\(cfg.displayName) • \(modelName)\(web)"
        case .agent, .localMLX, .auto:
            return "\(subject)\(concreteAIRouteLabel(resolved))"
        }
    }

    var conversationAIProviderSummary: String {
        let resolved = resolvedSelectedConversationAIRoute
        switch resolved {
        case .textLLM(let provider):
            let cfg = preferences.textLLMConfiguration(for: provider)
            let modelName = selectedConversationAIModel.isEmpty ? (cfg.trimmedModel.isEmpty ? "No model selected" : cfg.trimmedModel) : selectedConversationAIModel
            let web = conversationAIWebSearchEnabled ? " • Web search" : ""
            return "\(cfg.displayName) • \(modelName)\(web)"
        case .agent, .localMLX, .auto:
            return concreteAIRouteLabel(resolved)
        }
    }

    func askAIThreadSubtitle(_ thread: AskAIThread) -> String {
        let subject = subjectLabel(for: thread).map { "\($0) • " } ?? ""
        return "\(subject)\(thread.messages.count) messages, \(thread.attachments.count) context"
    }

    private func ensureAskAIThreadForCurrentSelection() -> Int? {
        if let threadID = selectedAskAIThread?.id,
           let index = askAIThreads.firstIndex(where: { $0.id == threadID }) {
            return index
        }

        if let subject = selectedTranscriptionSubject {
            let index = selectOrCreateAskAIThread(for: subject)
            upsertSubjectContext(subject, inThreadAt: index)
            persistWorkspace()
            return index
        }

        createAskAIThread()
        guard let threadID = selectedAskAIThread?.id else { return nil }
        return askAIThreads.firstIndex(where: { $0.id == threadID })
    }

    @discardableResult
    private func selectOrCreateAskAIThread(for subject: TranscriptionSubject) -> Int {
        if let index = askAIThreads.firstIndex(where: { $0.subjectID == subject.id }) {
            selectedAskAIThreadID = askAIThreads[index].id
            return index
        }

        let configuration = configuredTextLLMConfiguration()
        let thread = AskAIThread(
            title: subject.title,
            subjectID: subject.id,
            providerOverride: configuration?.provider,
            modelOverride: configuration?.trimmedModel.nilIfEmpty,
            attachments: [AskAIContextAttachment(subject: subject)]
        )
        askAIThreads.insert(thread, at: 0)
        selectedAskAIThreadID = thread.id
        askAIPromptDraft = ""
        return 0
    }

    private func selectExistingAskAIThread(forSubjectID subjectID: String) {
        if let thread = askAIThreads.first(where: { $0.subjectID == subjectID }) {
            selectedAskAIThreadID = thread.id
        }
    }

    private func upsertSubjectContext(_ subject: TranscriptionSubject, inThreadAt index: Int) {
        guard askAIThreads.indices.contains(index) else { return }
        askAIThreads[index].title = subject.title
        askAIThreads[index].subjectID = subject.id
        askAIThreads[index].attachments.removeAll { $0.kind == .subject }
        askAIThreads[index].attachments.insert(AskAIContextAttachment(subject: subject), at: 0)
        askAIThreads[index].updatedAt = OmniWorkspaceClock.now()
    }

    private func subject(forID subjectID: String?) -> TranscriptionSubject? {
        guard let subjectID else { return nil }
        return transcriptionSubjects.first { $0.id == subjectID }
    }

    private func subjectLabel(for thread: AskAIThread) -> String? {
        guard let subjectID = thread.subjectID else { return nil }
        return subject(forID: subjectID)?.title ?? "Subject"
    }

    func configuredTextLLMConfiguration() -> TextLLMProviderConfiguration? {
        let preferred = preferences.textLLMConfiguration(for: preferences.textLLMDefaultProvider)
        if preferred.isConfigured {
            return preferred
        }
        return preferences.textLLMProviders.first { $0.isConfigured }
    }

    private func textLLMProviderChoices(selected: TextLLMProviderKind?) -> [TextLLMProviderKind] {
        preferences.textLLMProviders.providerSelectionChoices(
            selected: selected,
            defaultProvider: preferences.textLLMDefaultProvider
        )
    }

    func configuredConversationTextLLMConfiguration() -> TextLLMProviderConfiguration? {
        let provider = selectedConversationAIProvider
        var configuration = preferences.textLLMConfiguration(for: provider)
        if let modelOverride = selectedConversationAIModel.nilIfEmpty {
            configuration.model = modelOverride
        }
        if configuration.isConfigured {
            return configuration.normalized()
        }
        guard conversationAIProviderOverride == nil, conversationAIModelOverride == nil else {
            return nil
        }
        return configuredTextLLMConfiguration()
    }

    private func configuredTextLLMConfiguration(for thread: AskAIThread?) -> TextLLMProviderConfiguration? {
        let provider = thread?.providerOverride ?? configuredTextLLMConfiguration()?.provider ?? preferences.textLLMDefaultProvider
        var configuration = preferences.textLLMConfiguration(for: provider)
        if let modelOverride = thread?.modelOverride?.nilIfEmpty {
            configuration.model = modelOverride
        }
        if configuration.isConfigured {
            return configuration.normalized()
        }
        return configuredTextLLMConfiguration()
    }

    private func persistWorkspace() {
        do {
            try workspaceStore.save(
                OmniWorkspaceSnapshot(
                    subjects: transcriptionSubjects,
                    editorDocuments: editorDocuments,
                    askAIThreads: askAIThreads
                )
            )
        } catch {
            statusText = "Workspace save failed"
        }
    }

    func cycleStyle() {
        setStyle(preferences.style.next())
    }

    func cycleASRProvider() {
        preferences.cycleASRProvider()
        if preferences.asrProvider == .appleSpeech, !AppleSpeechAvailability.isSupported {
            preferences.cycleASRProvider()
        }
        EngineSupervisor.shared.selectedASRProvider = preferences.asrProvider
        persistPreferences()
        statusText = "ASR: \(preferences.asrProvider.rawValue)"
    }

    func setStyle(_ style: StyleProfile) {
        preferences.nextGenVoice.activeCustomStyleID = nil
        preferences.style = style
        persistPreferences()
        statusText = "Style: \(style.displayName)"
    }

    func setLLMCleanupEnabled(_ enabled: Bool) {
        guard preferences.llmCleanupEnabled != enabled else { return }
        preferences.llmCleanupEnabled = enabled
        guard persistPreferences() else { return }
        statusText = enabled ? "Smart AI cleanup enabled" : "Smart AI cleanup disabled"
        warmUpConfiguredACPAgents()
    }

    func setLLMCleanupBackend(_ backend: CleanupLLMBackend) {
        guard preferences.llmCleanupBackend != backend else { return }
        preferences.llmCleanupBackend = backend
        guard persistPreferences() else { return }
        statusText = "Cleanup backend: \(backend.displayName)"
        warmUpConfiguredACPAgents()
    }

    func setLLMCleanupLocalModelID(_ modelID: String) {
        let normalized = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = normalized.isEmpty ? CleanupModelRecommendation.defaultProviderID : normalized
        guard preferences.llmCleanupLocalModelID != target else { return }
        preferences.llmCleanupLocalModelID = target
        guard persistPreferences() else { return }
        statusText = "Cleanup model: \(CleanupModelRecommendation(providerID: target).displayName)"
    }

    func setLLMCleanupAgentID(_ agentID: String) {
        let normalized = agentID.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = normalized.isEmpty ? "antigravity" : normalized
        guard preferences.llmCleanupAgentID != target else { return }
        preferences.llmCleanupAgentID = target
        guard persistPreferences() else { return }
        let registry = AgentRegistry(custom: preferences.customAgents)
        let name = registry.all.first(where: { $0.id == target })?.displayName ?? target
        statusText = "Cleanup agent: \(name)"
        warmUpConfiguredACPAgents()
    }

    func setIdleMLXAutoUnloadMinutes(_ minutes: Int) {
        let clamped = max(0, min(minutes, 240))
        guard preferences.idleMLXAutoUnloadMinutes != clamped else { return }
        preferences.idleMLXAutoUnloadMinutes = clamped
        guard persistPreferences() else { return }
        Task {
            await MLXLocalCleanupService.shared.setIdleAutoUnload(minutes: clamped)
        }
        statusText = clamped == 0
            ? "Local MLX idle cooldown off"
            : "Local MLX auto-unloads after \(clamped) min idle"
    }

    func setLLMCleanupProvider(_ provider: TextLLMProviderKind?) {
        guard preferences.llmCleanupProvider != provider else { return }
        preferences.llmCleanupProvider = provider
        guard persistPreferences() else { return }
        let label = provider?.displayName ?? "Default Text LLM"
        statusText = "Cleanup LLM: \(label)"
    }

    func downloadSelectedCleanupModel() async {
        let providerID = preferences.llmCleanupLocalModelID
        do {
            let download = try await engineClient.downloadModel(
                providerID: providerID,
                huggingFaceToken: huggingFaceTokenForRequest()
            )
            modelDownloadStatus = download
            statusText = download.message ?? "Cleanup model download queued"
            await pollModelDownload(providerID: providerID)
            await refreshProviderAndModelStatus()
        } catch {
            statusText = "Cleanup model download failed"
        }
    }

    func setRecordingSoundCuesEnabled(_ enabled: Bool) {
        guard preferences.recordingSoundCuesEnabled != enabled else { return }

        preferences.recordingSoundCuesEnabled = enabled
        guard persistPreferences() else {
            return
        }

        statusText = enabled ? "Recording sound cues enabled" : "Recording sound cues disabled"
    }

    func setMuteBackgroundAudioWhileDictating(_ enabled: Bool) {
        guard preferences.muteBackgroundAudioWhileDictating != enabled else { return }

        preferences.muteBackgroundAudioWhileDictating = enabled
        guard persistPreferences() else {
            return
        }

        statusText = enabled
            ? "Background audio will mute while dictating"
            : "Background audio mute while dictating disabled"
    }

    func setRecordingCueTiming(_ timing: RecordingCueTiming) {
        guard preferences.recordingCueTiming != timing else { return }

        preferences.recordingCueTiming = timing
        guard persistPreferences() else {
            return
        }

        statusText = "Recording cues: \(timing.displayName)"
    }

    func setRecordingCueSet(_ cueSet: RecordingCueSet) {
        guard preferences.recordingCueSet != cueSet else { return }

        preferences.recordingCueSet = cueSet
        guard persistPreferences() else {
            return
        }

        statusText = "Recording cue: \(cueSet.displayName)"
    }

    func setRecordingCueVolume(_ volume: Double) {
        let clampedVolume = OmniVoicePreferences.clampedRecordingCueVolume(volume)
        guard preferences.recordingCueVolume != clampedVolume else { return }

        preferences.recordingCueVolume = clampedVolume
        persistPreferencesDebounced()
        statusText = "Recording cue volume: \(Int((clampedVolume * 100).rounded()))%"
    }

    func previewRecordingCue(_ kind: RecordingCuePlayer.CueKind) {
        switch kind {
        case .start:
            recordingCuePlayer.preview(.start, preferences: preferences)
            statusText = "Previewing start cue"
        case .stop:
            recordingCuePlayer.preview(.stop, preferences: preferences)
            statusText = "Previewing stop cue"
        case .empty:
            recordingCuePlayer.preview(.empty, preferences: preferences)
            statusText = "Previewing empty/error cue"
        }
    }

    func setASRProvider(_ provider: ASRProviderKind) {
        let normalizedProvider = provider.normalizedForUserSelection
        preferences.asrProvider = normalizedProvider
        EngineSupervisor.shared.selectedASRProvider = normalizedProvider
        persistPreferences()
        modelUpdateInfo = nil
        modelDownloadStatus = nil
        translationCapabilities = nil
        statusText = "ASR: \(normalizedProvider.rawValue)"
        Task {
            if normalizedProvider != .parakeetCoreMLANE {
                await CoreMLParakeetTranscriber.shared.unload()
            }
            await refreshLoadedModelMemoryState()
            await refreshTranslationCapabilities()
        }
    }

    var activeEngineBackendLabel: String {
        EngineSupervisor.shared.activeBackendLabel
    }

    func setEngineBackendMode(_ mode: EngineBackendMode) {
        guard preferences.engineBackendMode != mode else { return }
        preferences.engineBackendMode = mode
        if mode == .rustNative && preferences.asrProvider.requiresPythonLegacyRuntime {
            preferences.asrProvider = .parakeetCoreMLANE
        }
        EngineSupervisor.shared.preferredBackendMode = mode
        EngineSupervisor.shared.selectedASRProvider = preferences.asrProvider
        persistPreferences()
        statusText = "Engine runtime: \(mode.displayName)"
        Task {
            await restartEngine(forceExternal: true)
        }
    }

    var isLfm3AudioInstalled: Bool {
        modelStatus(for: .lfm3Omni2B)?.installed == true
            || modelStatus(for: .lfm3Audio2B)?.installed == true
    }

    var isLfm3OmniInstalled: Bool {
        modelStatus(for: .lfm3Omni2B)?.installed == true
    }

    var isLfm3AudioOnlyInstalled: Bool {
        modelStatus(for: .lfm3Audio2B)?.installed == true
    }

    @MainActor
    func refreshLoadedModelMemoryState() async {
        let parakeetLoaded = await CoreMLParakeetTranscriber.shared.isLoadedInMemory
        let mlxLoaded = await MLXLocalCleanupService.shared.isLoaded(providerID: preferences.llmCleanupLocalModelID)
        let omniStatus = try? await engineClient.omniStatus()
        isParakeetLoadedInRAM = parakeetLoaded
        isMLXCleanupLoadedInRAM = mlxLoaded
        isOmniModelLoadedInRAM = omniStatus?.loaded == true
        isOmniVisionLoadedInRAM = omniStatus?.visionLoaded == true
        omniLoadedProviderID = omniStatus?.providerID
        if let omniStatus {
            DataPathMonitor.shared.syncStatus(omniStatus, memoryCount: omniMemories.count)
        }
    }

    @MainActor
    func unloadParakeetFromRAM() async {
        await CoreMLParakeetTranscriber.shared.unload()
        await refreshLoadedModelMemoryState()
        statusText = "Unloaded Parakeet CoreML from RAM"
    }

    @MainActor
    func unloadMLXCleanupFromRAM() async {
        await MLXLocalCleanupService.shared.unload()
        await refreshLoadedModelMemoryState()
        statusText = "Unloaded local MLX weights from RAM"
    }

    @MainActor
    func refreshOmniMemories() async {
        if let fetched = try? await engineClient.omniMemories() {
            omniMemories = fetched
        }
    }

    @MainActor
    func saveOmniMemory(category: String = "fact", content: String, tags: [String] = [], importance: Int = 4) async {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            _ = try await engineClient.saveOmniMemory(
                category: category,
                content: trimmed,
                tags: tags,
                source: "user",
                importance: importance
            )
            await refreshOmniMemories()
            statusText = "Saved to Omni memory"
        } catch {
            statusText = "Failed to save memory: \(error.localizedDescription)"
        }
    }

    @MainActor
    func deleteOmniMemory(id: String) async {
        do {
            _ = try await engineClient.deleteOmniMemory(id: id)
            omniMemories.removeAll { $0.id == id }
        } catch {
            statusText = "Failed to delete memory: \(error.localizedDescription)"
        }
    }

    @MainActor
    func clearOmniMemories() async {
        do {
            _ = try await engineClient.clearOmniMemories()
            omniMemories = []
            statusText = "Cleared saved memories"
        } catch {
            statusText = "Failed to clear memories: \(error.localizedDescription)"
        }
    }

    func setOmniSmartRouterEnabled(_ enabled: Bool) {
        preferences.nextGenVoice.omniSmartRouterEnabled = enabled
        persistPreferences()
        statusText = enabled ? "LFM3 Smart Complexity Router enabled" : "LFM3 Smart Complexity Router disabled"
    }

    func setOmniSpeakSimpleRepliesEnabled(_ enabled: Bool) {
        preferences.nextGenVoice.omniSpeakSimpleRepliesEnabled = enabled
        persistPreferences()
        statusText = enabled ? "LFM3 spoken replies enabled (24 kHz)" : "LFM3 spoken replies disabled"
    }

    func setModularSystemGraph(_ graph: ModularSystemGraph) {
        preferences.nextGenVoice.modularSystemGraph = graph
        persistPreferences()
    }

    func resetModularSystemGraph() {
        preferences.nextGenVoice.modularSystemGraph = .defaultCopilotGraph
        persistPreferences()
        statusText = "Reset Modular System Graph to Copilot preset"
    }

    @MainActor
    func unloadLfm3AudioFromRAM() async {
        do {
            let unloaded = try await engineClient.omniUnload()
            await refreshLoadedModelMemoryState()
            statusText = unloaded ? "Unloaded LFM3 ONNX from RAM" : "LFM3 ONNX was already idle"
        } catch {
            statusText = "Failed to unload LFM3 ONNX: \(error.localizedDescription)"
        }
    }

    func completeFirstRunSetup() {
        preferences.firstRunSetupCompleted = true
        persistPreferences()
        statusText = "Setup guide completed"
    }

    func setMicrophoneID(_ microphoneID: String?) {
        preferences.microphoneID = microphoneID
        persistPreferences()
        statusText = "Microphone: \(microphoneLabel(for: microphoneID))"
    }

    func setThemeID(_ themeID: OmniVoiceThemeID) {
        let presetTheme = themeID == .custom ? nil : OmniVoiceTheme.builtInTheme(id: themeID)
        let waveformMode = presetTheme?.waveformMode ?? preferences.waveformMode
        let commitAnimationMode = presetTheme?.commitAnimationMode ?? preferences.commitAnimationMode
        let engineFrameSide = presetTheme?.engineFrameSide ?? preferences.engineFrameSide

        guard preferences.themeID != themeID ||
            preferences.waveformMode != waveformMode ||
            preferences.commitAnimationMode != commitAnimationMode ||
            preferences.engineFrameSide != engineFrameSide else {
            return
        }

        preferences.themeID = themeID
        preferences.waveformMode = waveformMode
        preferences.commitAnimationMode = commitAnimationMode
        preferences.engineFrameSide = engineFrameSide
        guard persistPreferences() else {
            return
        }

        statusText = "Theme: \(activeTheme.name)"
        notifyThemeChanged()
    }

    func setThemeLookOverride(_ look: ThemeLook?) {
        guard preferences.themeLookOverride != look else {
            return
        }
        preferences.themeLookOverride = look
        guard persistPreferences() else {
            return
        }
        statusText = "Look: \(activeTheme.look.displayName)"
        notifyThemeChanged()
    }

    func applySignatureLook(_ look: ThemeLook) {
        let targetID = look.signatureThemeID
        let presetTheme = OmniVoiceTheme.builtInTheme(id: targetID)
        preferences.themeID = targetID
        preferences.themeLookOverride = look
        if let presetTheme {
            preferences.waveformMode = presetTheme.waveformMode
            preferences.commitAnimationMode = presetTheme.commitAnimationMode
            preferences.engineFrameSide = presetTheme.engineFrameSide
        }
        guard persistPreferences() else {
            return
        }
        statusText = "Theme: \(look.displayName)"
        notifyThemeChanged()
    }

    func setCustomAccentColor(_ color: ThemeColor) {
        guard preferences.customAccentColor != color || preferences.themeID != .custom else {
            return
        }

        preferences.customAccentColor = color
        preferences.themeID = .custom
        guard persistPreferences() else {
            return
        }

        statusText = "Custom accent: \(color.hex)"
        notifyThemeChanged()
    }

    func setAppearanceMode(_ mode: AppAppearanceMode) {
        guard preferences.appearanceMode != mode else {
            return
        }

        preferences.appearanceMode = mode
        guard persistPreferences() else {
            return
        }

        statusText = "Appearance: \(mode.displayName)"
        notifyThemeChanged()
    }

    func setWaveformMode(_ mode: WaveformMode) {
        guard preferences.waveformMode != mode else {
            return
        }

        preferences.waveformMode = mode
        guard persistPreferences() else {
            return
        }

        statusText = "Waveform: \(mode.displayName)"
    }

    func setCommitAnimationMode(_ mode: CommitAnimationMode) {
        guard preferences.commitAnimationMode != mode else {
            return
        }

        preferences.commitAnimationMode = mode
        guard persistPreferences() else {
            return
        }

        statusText = "Commit effect: \(mode.displayName)"
    }

    func setEngineFrameSide(_ side: EngineFrameSide) {
        guard preferences.engineFrameSide != side else {
            return
        }

        preferences.engineFrameSide = side
        guard persistPreferences() else {
            return
        }

        statusText = "Engine frame: \(side.displayName)"
    }

    func setEngineFrameHandlePosition(_ position: Double) {
        let clamped = OmniVoicePreferences.clampedHandlePosition(position)
        guard abs(preferences.engineFrameHandlePosition - clamped) > 0.005 else {
            return
        }

        preferences.engineFrameHandlePosition = clamped
        persistPreferencesDebounced()
        statusText = "History handle moved"
    }

    func setCustomSpeechModelPath(_ path: String) {
        guard preferences.customSpeechModelPath != path else {
            return
        }

        preferences.customSpeechModelPath = path
        guard persistPreferences() else {
            return
        }

        statusText = path.isEmpty ? "Custom speech model cleared" : "Custom speech model selected"
    }

    func setCustomTranslationModelPath(_ path: String) {
        guard preferences.customTranslationModelPath != path else {
            return
        }

        preferences.customTranslationModelPath = path
        guard persistPreferences() else {
            return
        }

        translationCapabilities = nil
        statusText = path.isEmpty ? "Translation model cleared" : "Translation model selected"
        Task {
            await refreshTranslationCapabilities()
        }
    }

    func setTranslationProvider(_ provider: TranslationProviderKind) {
        guard preferences.translationProvider != provider else {
            return
        }

        preferences.translationProvider = provider
        guard persistPreferences() else {
            return
        }

        translationCapabilities = nil
        statusText = "Translation: \(provider.displayName)"
        Task {
            await refreshTranslationCapabilities()
        }
    }

    func setTranslationModelProviderID(_ providerID: String) {
        let trimmed = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? TranslationModelRecommendation.defaultProviderID : trimmed
        let shouldUseMLXTranslator = preferences.translationProvider != .translateGemmaMLX
        guard preferences.translationModelProviderID != resolved || shouldUseMLXTranslator else {
            return
        }

        preferences.translationModelProviderID = resolved
        preferences.translationProvider = .translateGemmaMLX
        guard persistPreferences() else {
            return
        }

        modelUpdateInfo = nil
        modelDownloadStatus = nil
        translationCapabilities = nil
        statusText = "Translation model: \(translationModelLabel(for: resolved))"
        Task {
            await refreshTranslationCapabilities()
        }
    }

    func translationModelLabel(for providerID: String) -> String {
        modelStatus(forProviderID: providerID)?.label
            ?? TranslationModelRecommendation(providerID: providerID).displayName
    }

    func selectedTranslationModelProviderID() -> String {
        let trimmed = preferences.translationModelProviderID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? TranslationModelRecommendation.defaultProviderID : trimmed
    }

    func effectiveTranslationModelPath() -> String {
        let customPath = preferences.customTranslationModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customPath.isEmpty {
            return customPath
        }

        return modelStatus(forProviderID: selectedTranslationModelProviderID())?.localPath ?? ""
    }

    var translationSourceLanguageOptions: [TranslationLanguageOption] {
        translationCapabilities?.sourceLanguages ?? [TranslationLanguageOption(code: "en", name: "English", isDefault: true)]
    }

    var translationTargetLanguageOptions: [TranslationLanguageOption] {
        let curatedDefaultLanguages: [TranslationLanguageOption] = [
            TranslationLanguageOption(code: "en", name: "English"),
            TranslationLanguageOption(code: "es", name: "Spanish", isDefault: true),
            TranslationLanguageOption(code: "fr", name: "French"),
            TranslationLanguageOption(code: "de", name: "German"),
            TranslationLanguageOption(code: "ja", name: "Japanese"),
            TranslationLanguageOption(code: "zh", name: "Chinese"),
            TranslationLanguageOption(code: "ko", name: "Korean"),
            TranslationLanguageOption(code: "it", name: "Italian"),
            TranslationLanguageOption(code: "pt", name: "Portuguese"),
            TranslationLanguageOption(code: "nl", name: "Dutch"),
            TranslationLanguageOption(code: "ru", name: "Russian"),
            TranslationLanguageOption(code: "ar", name: "Arabic"),
            TranslationLanguageOption(code: "hi", name: "Hindi"),
            TranslationLanguageOption(code: "tr", name: "Turkish"),
            TranslationLanguageOption(code: "pl", name: "Polish"),
            TranslationLanguageOption(code: "sv", name: "Swedish"),
            TranslationLanguageOption(code: "no", name: "Norwegian"),
            TranslationLanguageOption(code: "da", name: "Danish"),
            TranslationLanguageOption(code: "fi", name: "Finnish"),
            TranslationLanguageOption(code: "cs", name: "Czech"),
            TranslationLanguageOption(code: "el", name: "Greek"),
            TranslationLanguageOption(code: "he", name: "Hebrew"),
            TranslationLanguageOption(code: "vi", name: "Vietnamese"),
            TranslationLanguageOption(code: "th", name: "Thai"),
            TranslationLanguageOption(code: "id", name: "Indonesian"),
            TranslationLanguageOption(code: "uk", name: "Ukrainian"),
            TranslationLanguageOption(code: "ro", name: "Romanian"),
            TranslationLanguageOption(code: "hu", name: "Hungarian"),
            TranslationLanguageOption(code: "ca", name: "Catalan"),
            TranslationLanguageOption(code: "ms", name: "Malay"),
        ]
        if let options = translationCapabilities?.targetLanguages, options.count >= curatedDefaultLanguages.count {
            return options
        }
        return curatedDefaultLanguages
    }

    func translationLanguageLabel(for code: String, in options: [TranslationLanguageOption]) -> String {
        if let option = options.first(where: { $0.code == code }) {
            return "\(option.name) (\(option.code))"
        }
        return code
    }

    func setConversationDiarizationProvider(_ providerID: String) {
        let trimmed = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? Self.noDiarizationProviderID : trimmed
        let resolvedPrecision = Self.mlxSortformerProviderIDs.contains(resolved)
            ? DiarizationPrecision(providerID: resolved)
            : preferences.conversationDiarizationPrecision
        guard preferences.conversationDiarizationProvider != resolved
                || preferences.conversationDiarizationPrecision != resolvedPrecision else {
            return
        }

        preferences.conversationDiarizationProvider = resolved
        preferences.conversationDiarizationPrecision = resolvedPrecision
        guard persistPreferences() else {
            return
        }

        modelUpdateInfo = nil
        modelDownloadStatus = nil
        statusText = "Diarization: \(diarizationLabel(for: resolved))"
    }

    func setConversationDiarizationEnabled(_ enabled: Bool) {
        let providerID = enabled ? preferences.conversationDiarizationPrecision.providerID : Self.noDiarizationProviderID
        setConversationDiarizationProvider(providerID)
    }

    func disableConversationDiarizationWhenIdle(preserveStatus: Bool = true) {
        guard !isConversationRecording, !isConversationFinalizing else {
            return
        }

        // Idle resource management must not rewrite the user's selected provider.
        // The engine loads Sortformer lazily for conversation finalization; changing
        // the saved provider here causes the next recording to start with diarization off.
        if !preserveStatus {
            statusText = conversationDiarizationEnabled
                ? "Diarization ready: \(diarizationLabel(for: preferences.conversationDiarizationProvider))"
                : "Diarization off"
        }
    }

    func setConversationDiarizationPrecision(_ precision: DiarizationPrecision) {
        if conversationDiarizationEnabled {
            setConversationDiarizationProvider(precision.providerID)
            return
        }

        guard preferences.conversationDiarizationPrecision != precision else {
            return
        }

        preferences.conversationDiarizationPrecision = precision
        guard persistPreferences() else {
            return
        }

        modelUpdateInfo = nil
        modelDownloadStatus = nil
        statusText = "Diarization precision: \(precision.displayName)"
    }

    func setLiveTranslationEnabled(_ enabled: Bool) {
        guard preferences.liveTranslationEnabled != enabled else {
            return
        }

        if enabled, !isEntitled(to: .liveTranslation) {
            presentPaywall(for: .liveTranslation)
            return
        }

        preferences.liveTranslationEnabled = enabled
        guard persistPreferences() else {
            return
        }

        statusText = enabled ? "Live translation enabled" : "Live translation disabled"
    }

    func setLiveDraftInsertionEnabled(_ enabled: Bool) {
        guard preferences.liveDraftInsertionEnabled != enabled else {
            return
        }

        preferences.liveDraftInsertionEnabled = enabled
        guard persistPreferences() else {
            return
        }

        statusText = enabled ? "Live draft typing enabled" : "Live draft typing disabled"
    }

    func setConversationArchiveFolderPath(_ path: String) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = trimmed.isEmpty ? ConversationArchive.defaultRootURL().path : trimmed
        guard preferences.conversationArchiveFolderPath != resolved else {
            return
        }

        preferences.conversationArchiveFolderPath = resolved
        guard persistPreferences() else {
            return
        }

        statusText = "Conversation archive folder updated"
    }

    func setAutomaticallyArchiveConversations(_ enabled: Bool) {
        guard preferences.automaticallyArchiveConversations != enabled else {
            return
        }

        preferences.automaticallyArchiveConversations = enabled
        guard persistPreferences() else {
            return
        }

        statusText = enabled ? "Conversation archiving enabled" : "Conversation archiving disabled"
    }

    func setTranslationSourceLanguage(_ language: String) {
        let normalized = normalizedLanguageCode(language, fallback: "en")
        guard preferences.translationSourceLanguage != normalized else {
            return
        }

        preferences.translationSourceLanguage = normalized
        guard persistPreferences() else {
            return
        }

        statusText = "Translation source: \(normalized)"
    }

    func setTranslationTargetLanguage(_ language: String) {
        let normalized = normalizedLanguageCode(language, fallback: "es")
        guard preferences.translationTargetLanguage != normalized else {
            return
        }

        preferences.translationTargetLanguage = normalized
        guard persistPreferences() else {
            return
        }

        statusText = "Translation target: \(normalized)"
    }

    func setTranslationQuickTargetLanguage(_ language: String, slot: Int) {
        guard slot >= 0, slot < OmniVoicePreferences.translationQuickTargetLanguageSlotCount else { return }

        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.isEmpty ? "" : normalizedLanguageCode(trimmed, fallback: OmniVoicePreferences.defaultTranslationQuickTargetLanguages[0])
        var languages = preferences.translationQuickTargetLanguages
        while languages.count < OmniVoicePreferences.translationQuickTargetLanguageSlotCount {
            languages.append("")
        }
        languages[slot] = normalized

        let updated = OmniVoicePreferences.normalizedTranslationQuickTargetLanguages(languages)
        guard preferences.translationQuickTargetLanguages != updated else {
            return
        }

        preferences.translationQuickTargetLanguages = updated
        guard persistPreferences() else {
            return
        }

        statusText = normalized.isEmpty
            ? "Hot language \(slot + 1): Not used"
            : "Hot language \(slot + 1): \(translationLanguageLabel(for: normalized, in: translationTargetLanguageOptions))"
    }

    func cycleQuickTranslationTargetLanguage() {
        let quickTargets = quickTranslationTargetLanguagesForCurrentModel()
        guard !quickTargets.isEmpty else {
            statusText = "No translation languages available"
            return
        }

        let current = normalizedLanguageCode(preferences.translationTargetLanguage, fallback: quickTargets[0])
        let next: String
        if let currentIndex = quickTargets.firstIndex(of: current) {
            next = quickTargets[(currentIndex + 1) % quickTargets.count]
        } else {
            next = quickTargets[0]
        }

        guard preferences.translationTargetLanguage != next else {
            statusText = "Translation target: \(translationLanguageLabel(for: next, in: translationTargetLanguageOptions))"
            return
        }

        preferences.translationTargetLanguage = next
        guard persistPreferences() else {
            return
        }

        statusText = "Translation target: \(translationLanguageLabel(for: next, in: translationTargetLanguageOptions))"
    }

    func selectQuickTranslationTargetLanguage(slot: Int) {
        let quickTargets = preferences.normalizedTranslationQuickTargetLanguages()
        guard quickTargets.indices.contains(slot) else {
            statusText = "Hot language \(slot + 1) is not configured"
            return
        }

        let target = quickTargets[slot]
        let supportedCodes = Set(translationTargetLanguageOptions.map(\.code))
        guard supportedCodes.isEmpty || supportedCodes.contains(target) else {
            statusText = "\(translationLanguageLabel(for: target, in: translationTargetLanguageOptions)) is not supported by this model"
            return
        }

        guard preferences.translationTargetLanguage != target else {
            statusText = "Translation target: \(translationLanguageLabel(for: target, in: translationTargetLanguageOptions))"
            return
        }

        preferences.translationTargetLanguage = target
        guard persistPreferences() else {
            return
        }

        statusText = "Translation target: \(translationLanguageLabel(for: target, in: translationTargetLanguageOptions))"
    }

    func hotMenuActionLabel(_ action: HotMenuAction) -> String {
        preferences.hotMenuStatusLabel(for: action, targetLanguageOptions: translationTargetLanguageOptions)
    }

    func loadHuggingFaceTokenFromKeychain() {
        huggingFaceTokenDraft = huggingFaceTokenStore.load() ?? ""
        statusText = huggingFaceTokenDraft.isEmpty ? "No Hugging Face token in Keychain" : "Hugging Face token loaded"
    }

    func saveHuggingFaceTokenToKeychain() {
        do {
            try huggingFaceTokenStore.save(huggingFaceTokenDraft)
            statusText = huggingFaceTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Hugging Face token cleared"
                : "Hugging Face token saved"
        } catch {
            statusText = "Hugging Face token save failed"
        }
    }

    func clearHuggingFaceToken() {
        do {
            try huggingFaceTokenStore.delete()
            huggingFaceTokenDraft = ""
            huggingFaceAuthStatus = nil
            statusText = "Hugging Face token cleared"
        } catch {
            statusText = "Hugging Face token clear failed"
        }
    }

    func validateHuggingFaceAccess() async {
        statusText = "Validating Hugging Face access..."
        do {
            let result = try await engineClient.validateHuggingFaceAccess(
                HuggingFaceTokenValidationRequest(
                    token: huggingFaceTokenForRequest(),
                    providerID: selectedTranslationModelProviderID()
                )
            )
            huggingFaceAuthStatus = result
            statusText = result.message
        } catch {
            huggingFaceAuthStatus = HuggingFaceAuthStatus(
                connected: false,
                source: "app-keychain",
                providerID: selectedTranslationModelProviderID(),
                accessGranted: false,
                message: error.localizedDescription
            )
            statusText = "Hugging Face validation failed"
        }
    }

    func openSelectedTranslationModelAgreement() {
        let providerID = selectedTranslationModelProviderID()
        let urlString = modelStatus(forProviderID: providerID)?.agreementURL
            ?? TranslationModelRecommendation(providerID: providerID).agreementURL
        guard let urlString, let url = URL(string: urlString) else {
            statusText = "No agreement URL for selected model"
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openHuggingFaceTokenSettings() {
        guard let url = URL(string: "https://huggingface.co/settings/tokens") else { return }
        NSWorkspace.shared.open(url)
    }

    func huggingFaceTokenForRequest() -> String {
        let draft = huggingFaceTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !draft.isEmpty {
            return draft
        }
        return huggingFaceTokenStore.load() ?? ""
    }

    func setTextLLMDefaultProvider(_ provider: TextLLMProviderKind) {
        preferences.setTextLLMDefaultProvider(provider)
        setDefaultAIRoute(.textLLM(provider: provider))
    }

    func setTextLLMConfiguration(_ configuration: TextLLMProviderConfiguration) {
        let normalized = configuration.normalized()
        guard preferences.textLLMConfiguration(for: normalized.provider) != normalized else {
            return
        }

        preferences.setTextLLMConfiguration(normalized)
        guard persistPreferences() else {
            return
        }

        statusText = "\(normalized.provider.displayName) settings updated"
    }

    func addTextLLMProvider(_ provider: TextLLMProviderKind) {
        var configuration = preferences.textLLMConfiguration(for: provider)
        configuration.enabled = true
        configuration.manuallyAdded = true
        if provider == .custom, configuration.customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configuration.customName = "Custom"
        }

        preferences.setTextLLMConfiguration(configuration)
        preferences.setTextLLMDefaultProvider(provider)
        guard persistPreferences() else {
            return
        }

        statusText = "\(provider.displayName) provider added"
    }

    func removeTextLLMProvider(_ provider: TextLLMProviderKind) {
        preferences.setTextLLMConfiguration(TextLLMProviderConfiguration(provider: provider, enabled: false))
        if preferences.textLLMDefaultProvider == provider {
            let replacement = preferences.textLLMProviders
                .first { $0.provider != provider && $0.isVisibleInSettings }?
                .provider
            preferences.setTextLLMDefaultProvider(replacement ?? .custom)
        }

        guard persistPreferences() else {
            return
        }

        textLLMModelOptions[provider] = nil
        textLLMModelDiscoveryStatus[provider] = nil
        textLLMOAuthStatus[provider] = nil
        statusText = "\(provider.displayName) provider removed"
    }

    func refreshTextLLMModels(_ provider: TextLLMProviderKind) async {
        let configuration = preferences.textLLMConfiguration(for: provider)
        let baseURL = configuration.resolvedBaseURL
        guard provider.requiresOAuth || !baseURL.isEmpty else {
            textLLMModelDiscoveryStatus[provider] = "\(provider.displayName) needs a base URL before model refresh."
            statusText = "\(provider.displayName) model refresh needs endpoint"
            return
        }

        if provider.requiresOAuth, configuration.trimmedOAuthAccessToken.isEmpty {
            textLLMModelDiscoveryStatus[provider] = "\(provider.displayName) needs auth before model refresh."
            statusText = "\(provider.displayName) model refresh needs auth"
            return
        }

        textLLMModelDiscoveryStatus[provider] = "Refreshing models..."
        statusText = "Refreshing \(provider.displayName) models"

        do {
            let response = try await engineClient.textLLMModels(
                TextLLMModelListRequest(
                    provider: provider.rawValue,
                    baseURL: baseURL,
                    apiKey: configuration.trimmedAPIKey,
                    transport: configuration.transport,
                    oauthAccessToken: configuration.trimmedOAuthAccessToken,
                    headers: configuration.resolvedHeaders
                )
            )
            textLLMModelOptions[provider] = response.models
            textLLMModelDiscoveryStatus[provider] = response.models.isEmpty
                ? "Provider returned no models."
                : "\(response.models.count) models loaded from provider."
            statusText = "\(provider.displayName) models refreshed"

            if configuration.trimmedModel.isEmpty, response.models.count == 1 {
                var updated = configuration
                updated.model = response.models[0]
                setTextLLMConfiguration(updated)
            }
        } catch {
            textLLMModelDiscoveryStatus[provider] = "Model refresh failed: \(error.localizedDescription)"
            statusText = "\(provider.displayName) model refresh failed"
        }
    }

    func authorizeTextLLMProvider(_ provider: TextLLMProviderKind) async {
        switch provider {
        case .githubCopilot:
            await startGitHubDeviceAuth()
        case .codex:
            authorizeCodexFromCLI()
        case .claude, .openRouter, .openAI, .custom:
            textLLMOAuthStatus[provider] = "\(provider.displayName) uses API key auth."
        }
    }

    private func startGitHubDeviceAuth() async {
        let provider = TextLLMProviderKind.githubCopilot
        let configuration = preferences.textLLMConfiguration(for: provider)
        let clientID = configuration.resolvedOAuthClientID
        guard !clientID.isEmpty else {
            textLLMOAuthStatus[provider] = "GitHub device auth is unavailable because no OAuth client is configured."
            statusText = "GitHub auth unavailable"
            return
        }

        do {
            textLLMOAuthStatus[provider] = "Requesting GitHub device code..."
            statusText = "Starting GitHub device auth"
            let deviceCode = try await requestGitHubDeviceCode(clientID: clientID)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(deviceCode.userCode, forType: .string)

            if let url = URL(string: deviceCode.verificationUriComplete ?? deviceCode.verificationUri) {
                NSWorkspace.shared.open(url)
            }

            textLLMOAuthStatus[provider] = "Code \(deviceCode.userCode) copied. GitHub device page opened; waiting for approval."
            statusText = "GitHub code: \(deviceCode.userCode)"
            try await pollGitHubDeviceAuth(clientID: clientID, deviceCode: deviceCode)
        } catch {
            textLLMOAuthStatus[provider] = "GitHub auth failed: \(error.localizedDescription)"
            statusText = "GitHub auth failed"
        }
    }

    private func requestGitHubDeviceCode(clientID: String) async throws -> GitHubDeviceCodeResponse {
        var request = URLRequest(url: Self.githubDeviceCodeEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formURLEncodedBody([
            "client_id": clientID,
            "scope": Self.githubDeviceScope,
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateOAuthResponse(response, data: data)
        return try EngineCoding.decoder.decode(GitHubDeviceCodeResponse.self, from: data)
    }

    private func pollGitHubDeviceAuth(clientID: String, deviceCode: GitHubDeviceCodeResponse) async throws {
        let provider = TextLLMProviderKind.githubCopilot
        let expiresAt = Date().addingTimeInterval(TimeInterval(deviceCode.expiresIn))
        var interval = max(deviceCode.interval ?? 5, 5)

        while Date() < expiresAt {
            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            let tokenResponse = try await requestGitHubDeviceToken(clientID: clientID, deviceCode: deviceCode.deviceCode)

            if let accessToken = tokenResponse.accessToken?.trimmingCharacters(in: .whitespacesAndNewlines),
               !accessToken.isEmpty {
                var configuration = preferences.textLLMConfiguration(for: provider)
                configuration.enabled = true
                configuration.oauthAccessToken = accessToken
                configuration.oauthRefreshToken = tokenResponse.refreshToken ?? ""
                setTextLLMConfiguration(configuration)
                textLLMOAuthStatus[provider] = "GitHub device auth connected."
                statusText = "GitHub auth connected"
                await refreshTextLLMModels(provider)
                return
            }

            switch tokenResponse.error {
            case "authorization_pending":
                textLLMOAuthStatus[provider] = "Waiting for GitHub approval with code \(deviceCode.userCode)."
            case "slow_down":
                interval += 5
                textLLMOAuthStatus[provider] = "GitHub asked us to slow down; still waiting."
            case "expired_token":
                throw OAuthFlowError.message("GitHub code expired. Start device sync again.")
            case "access_denied":
                throw OAuthFlowError.message("GitHub authorization was denied.")
            case let error?:
                throw OAuthFlowError.message(tokenResponse.errorDescription ?? error)
            case nil:
                textLLMOAuthStatus[provider] = "Waiting for GitHub approval with code \(deviceCode.userCode)."
            }
        }

        throw OAuthFlowError.message("GitHub code expired. Start device sync again.")
    }

    private func requestGitHubDeviceToken(clientID: String, deviceCode: String) async throws -> GitHubDeviceTokenResponse {
        var request = URLRequest(url: Self.githubDeviceTokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formURLEncodedBody([
            "client_id": clientID,
            "device_code": deviceCode,
            "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
        ])

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateOAuthResponse(response, data: data)
        return try EngineCoding.decoder.decode(GitHubDeviceTokenResponse.self, from: data)
    }

    private func authorizeCodexFromCLI() {
        let provider = TextLLMProviderKind.codex
        do {
            let authFile = try loadCodexCLIAuthFile()
            guard let tokens = authFile.usableTokens else {
                throw OAuthFlowError.message("No Codex CLI access token found.")
            }

            var configuration = preferences.textLLMConfiguration(for: provider)
            configuration.enabled = true
            configuration.oauthAccessToken = tokens.trimmedAccessToken
            configuration.oauthRefreshToken = tokens.trimmedRefreshToken
            setTextLLMConfiguration(configuration)

            let accountSuffix = tokens.accountId?.suffix(6).map(String.init).joined() ?? ""
            textLLMOAuthStatus[provider] = accountSuffix.isEmpty
                ? "Codex auth imported from ~/.codex/auth.json."
                : "Codex auth imported for account ending \(accountSuffix)."
            statusText = "Codex auth imported"
        } catch {
            textLLMOAuthStatus[provider] = "No Codex CLI token found. Sign in with Codex, then click Authorize again."
            statusText = "Codex auth needs sign-in"
            NSWorkspace.shared.open(Self.codexAuthHelpURL)
        }
    }

    private func loadCodexCLIAuthFile() throws -> CodexCLIAuthFile {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".codex")
            .appending(path: "auth.json")
        let data = try Data(contentsOf: url)
        return try EngineCoding.decoder.decode(CodexCLIAuthFile.self, from: data)
    }

    private func formURLEncodedBody(_ fields: [String: String]) -> Data {
        var components = URLComponents()
        components.queryItems = fields.map { key, value in
            URLQueryItem(name: key, value: value)
        }
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    private func validateOAuthResponse(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else {
            return
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw OAuthFlowError.message(detail?.isEmpty == false ? detail! : "OAuth request failed with HTTP \(http.statusCode).")
        }
    }

    func addCustomAgent(_ agent: AgentConfiguration) {
        preferences.customAgents.append(agent)
        guard persistPreferences() else {
            return
        }
        onCustomAgentsChanged?(preferences.customAgents)
        statusText = "\(agent.displayName) agent added"
    }

    func removeCustomAgent(id: String) {
        preferences.customAgents.removeAll { $0.id == id }
        guard persistPreferences() else {
            return
        }
        onCustomAgentsChanged?(preferences.customAgents)
        statusText = "Agent removed"
    }

    func addKeywordBinding(_ binding: AskKeywordBinding) {
        preferences.askKeywordBindings.append(binding)
        guard persistPreferences() else {
            return
        }
        onCustomAgentsChanged?(preferences.customAgents)
    }

    func updateKeywordBinding(_ binding: AskKeywordBinding) {
        if let i = preferences.askKeywordBindings.firstIndex(where: { $0.id == binding.id }) {
            preferences.askKeywordBindings[i] = binding
        }
        guard persistPreferences() else {
            return
        }
        onCustomAgentsChanged?(preferences.customAgents)
    }

    func removeKeywordBinding(id: String) {
        preferences.askKeywordBindings.removeAll { $0.id == id }
        guard persistPreferences() else {
            return
        }
        onCustomAgentsChanged?(preferences.customAgents)
    }

    var defaultAskTarget: AskTarget? {
        preferences.askKeywordBindings.first {
            $0.keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "ai"
        }?.target
    }

    func selectAgentForDefaultAsk(_ agent: DiscoveredAgent) {
        setDefaultAIRoute(.agent(agentID: agent.id))
    }

    func discoverSystemAgents() async {
        guard !isScanningAgents else { return }
        isScanningAgents = true
        defer { isScanningAgents = false }

        let found = await Task.detached(priority: .utility) {
            ExecutableResolver.discoverInstalledAgents()
        }.value

        discoveredAgents = found

        // Prune retired Inferno CLI auto-bindings / routes so stale preferences never leave broken selections.
        var prefsDirty = false
        let prunedBindings = preferences.askKeywordBindings.filter {
            $0.id != "auto-agent-inferno" && !($0.target.kind == .agent && $0.target.id == "inferno")
        }
        if prunedBindings != preferences.askKeywordBindings {
            preferences.askKeywordBindings = prunedBindings
            prefsDirty = true
        }
        if preferences.defaultAIRoute == .agent(agentID: "inferno") {
            preferences.defaultAIRoute = .auto
            prefsDirty = true
        }
        if preferences.llmCleanupAgentID == "inferno" {
            preferences.llmCleanupAgentID = AgentRegistry.defaultAgentID
            prefsDirty = true
        }
        if preferences.nextGenVoice.cleanupAIRouteOverride == .agent(agentID: "inferno") {
            preferences.nextGenVoice.cleanupAIRouteOverride = nil
            prefsDirty = true
        }
        if preferences.nextGenVoice.askAIRouteOverride == .agent(agentID: "inferno") {
            preferences.nextGenVoice.askAIRouteOverride = nil
            prefsDirty = true
        }
        if preferences.nextGenVoice.commandModeAIRouteOverride == .agent(agentID: "inferno") {
            preferences.nextGenVoice.commandModeAIRouteOverride = nil
            prefsDirty = true
        }
        if preferences.nextGenVoice.translationAIRouteOverride == .agent(agentID: "inferno") {
            preferences.nextGenVoice.translationAIRouteOverride = nil
            prefsDirty = true
        }

        let merged = AgentRegistry.mergedAskKeywordBindings(
            existing: preferences.askKeywordBindings,
            discovered: found
        )
        if merged != preferences.askKeywordBindings {
            preferences.askKeywordBindings = merged
            prefsDirty = true
        }
        if prefsDirty {
            _ = persistPreferences()
        }
        onCustomAgentsChanged?(preferences.customAgents)
        warmUpConfiguredACPAgents()
        await refreshEmberInfernoEnvironment()
    }

    func testTextLLMProvider(_ provider: TextLLMProviderKind) async {
        let configuration = preferences.textLLMConfiguration(for: provider)
        guard configuration.isConfigured else {
            lastTestResult = "\(provider.displayName) needs a base URL and model."
            statusText = "\(provider.displayName) not configured"
            return
        }

        do {
            let result = try await engineClient.aiHandoff(
                AIHandoffRequest(
                    prompt: "Reply with exactly: OmniCadence AI OK.",
                    provider: provider.rawValue,
                    baseURL: configuration.resolvedBaseURL,
                    model: configuration.trimmedModel,
                    apiKey: configuration.trimmedAPIKey,
                    transport: configuration.transport,
                    oauthAccessToken: configuration.trimmedOAuthAccessToken,
                    headers: configuration.resolvedHeaders
                )
            )
            lastTestResult = "\(provider.displayName): \(result.text)"
            statusText = "\(provider.displayName) test passed"
        } catch {
            lastTestResult = "\(provider.displayName) test failed: \(error.localizedDescription)"
            statusText = "\(provider.displayName) test failed"
        }
    }

    func setDictationHotkey(_ binding: HotkeyBinding) {
        guard binding != preferences.styleHotkey,
              binding != preferences.hotMenuHotkey,
              binding != preferences.transcriptCacheHotkey,
              !preferences.additionalDictationHotkeys.contains(binding) else {
            statusText = "Hotkeys must be different"
            return
        }
        preferences.dictationHotkey = binding
        preferences.additionalDictationHotkeys = OmniVoicePreferences.normalizedAdditionalDictationHotkeys(
            preferences.additionalDictationHotkeys,
            primary: binding
        )
        persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Dictation hotkey: \(binding.displayName)"
    }

    func setStyleHotkey(_ binding: HotkeyBinding) {
        guard binding != preferences.dictationHotkey,
              binding != preferences.hotMenuHotkey,
              binding != preferences.transcriptCacheHotkey,
              !preferences.additionalDictationHotkeys.contains(binding) else {
            statusText = "Hotkeys must be different"
            return
        }
        preferences.styleHotkey = binding
        persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Style hotkey: \(binding.displayName)"
    }

    func setHotMenuHotkey(_ binding: HotkeyBinding) {
        guard binding != preferences.dictationHotkey,
              binding != preferences.styleHotkey,
              binding != preferences.transcriptCacheHotkey,
              !preferences.additionalDictationHotkeys.contains(binding) else {
            statusText = "Hotkeys must be different"
            return
        }
        preferences.hotMenuHotkey = binding
        persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Hot menu: \(binding.displayName)"
    }

    func setTranscriptCacheHotkey(_ binding: HotkeyBinding) {
        guard binding != preferences.dictationHotkey,
              !preferences.additionalDictationHotkeys.contains(binding),
              binding != preferences.styleHotkey,
              binding != preferences.hotMenuHotkey else {
            statusText = "Hotkeys must be different"
            return
        }

        preferences.transcriptCacheHotkey = binding
        persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Transcript cache hotkey: \(binding.displayName)"
    }

    func addAdditionalDictationHotkey() {
        guard preferences.additionalDictationHotkeys.count < OmniVoicePreferences.maxAdditionalDictationHotkeys else {
            statusText = "Dictation hotkey limit reached"
            return
        }
        guard let candidate = nextAdditionalDictationHotkeyCandidate() else {
            statusText = "No available dictation shortcut preset"
            return
        }

        preferences.additionalDictationHotkeys.append(candidate)
        preferences.additionalDictationHotkeys = OmniVoicePreferences.normalizedAdditionalDictationHotkeys(
            preferences.additionalDictationHotkeys,
            primary: preferences.dictationHotkey
        )
        persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Added dictation hotkey: \(candidate.displayName)"
    }

    func setAdditionalDictationHotkey(_ binding: HotkeyBinding, at index: Int) {
        guard preferences.additionalDictationHotkeys.indices.contains(index) else { return }
        guard binding != preferences.dictationHotkey,
              binding != preferences.styleHotkey,
              binding != preferences.hotMenuHotkey,
              binding != preferences.transcriptCacheHotkey else {
            statusText = "Hotkeys must be different"
            return
        }
        guard !preferences.additionalDictationHotkeys.enumerated().contains(where: { offset, existing in
            offset != index && existing == binding
        }) else {
            statusText = "Dictation hotkeys must be different"
            return
        }

        preferences.additionalDictationHotkeys[index] = binding
        preferences.additionalDictationHotkeys = OmniVoicePreferences.normalizedAdditionalDictationHotkeys(
            preferences.additionalDictationHotkeys,
            primary: preferences.dictationHotkey
        )
        persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Dictation hotkey \(index + 2): \(binding.displayName)"
    }

    func removeAdditionalDictationHotkey(at index: Int) {
        guard preferences.additionalDictationHotkeys.indices.contains(index) else { return }

        let removed = preferences.additionalDictationHotkeys.remove(at: index)
        persistPreferences()
        onHotkeysChanged?(preferences)
        statusText = "Removed dictation hotkey: \(removed.displayName)"
    }

    private func nextAdditionalDictationHotkeyCandidate() -> HotkeyBinding? {
        let candidates = Array(HotkeyBinding.dictationPresets.dropFirst()) + [
            HotkeyBinding(keyCode: 46, modifiers: 2_304),
            HotkeyBinding(keyCode: 31, modifiers: 2_304),
            HotkeyBinding(keyCode: 49, modifiers: HotkeyBinding.carbonModifiers(command: true, shift: true)),
        ]
        return candidates.first { isHotkeyAvailableForAdditionalDictation($0) }
    }

    private func isHotkeyAvailableForAdditionalDictation(_ binding: HotkeyBinding) -> Bool {
        binding != preferences.dictationHotkey
            && binding != preferences.styleHotkey
            && binding != preferences.hotMenuHotkey
            && binding != preferences.transcriptCacheHotkey
            && !preferences.additionalDictationHotkeys.contains(binding)
    }

    func setMousePushToTalkEnabled(_ enabled: Bool) {
        guard preferences.mousePushToTalkEnabled != enabled else { return }

        preferences.mousePushToTalkEnabled = enabled
        persistPreferences()
        onMouseShortcutsChanged?(preferences)
        statusText = enabled ? "Mouse push-to-talk enabled" : "Mouse push-to-talk disabled"
    }

    func setMousePushToTalkButton(_ binding: MouseButtonBinding) {
        guard binding.isUsableShortcut else {
            statusText = "Use an extra mouse button"
            return
        }
        guard binding != preferences.transcriptCacheMouseButton else {
            statusText = "Mouse shortcuts must be different"
            return
        }

        preferences.mousePushToTalkButton = binding
        persistPreferences()
        onMouseShortcutsChanged?(preferences)
        statusText = "Mouse push-to-talk: \(binding.displayName)"
    }

    func setTranscriptCacheMouseEnabled(_ enabled: Bool) {
        guard preferences.transcriptCacheMouseEnabled != enabled else { return }

        preferences.transcriptCacheMouseEnabled = enabled
        persistPreferences()
        onMouseShortcutsChanged?(preferences)
        statusText = enabled ? "Transcript cache mouse picker enabled" : "Transcript cache mouse picker disabled"
    }

    func setTranscriptCacheMouseButton(_ binding: MouseButtonBinding) {
        guard binding.isUsableShortcut else {
            statusText = "Use an extra mouse button"
            return
        }
        guard binding != preferences.mousePushToTalkButton else {
            statusText = "Mouse shortcuts must be different"
            return
        }

        preferences.transcriptCacheMouseButton = binding
        persistPreferences()
        onMouseShortcutsChanged?(preferences)
        statusText = "Transcript cache: \(binding.displayName)"
    }

    func setHotMenuAction(_ action: HotMenuAction, for direction: HotMenuDirection) {
        preferences.setHotMenuActions([action], for: direction)

        persistPreferences()
        statusText = "\(direction.displayName): \(action.displayName)"
    }

    func setHotMenuAction(_ action: HotMenuAction, for direction: HotMenuDirection, slot: Int) {
        guard slot >= 0, slot < HotMenuAction.visibleSlotCount else { return }

        var actions = preferences.hotMenuActions(for: direction)
        while actions.count < HotMenuAction.visibleSlotCount {
            actions.append(.none)
        }
        actions[slot] = action
        preferences.setHotMenuActions(actions, for: direction)

        persistPreferences()
        statusText = "\(direction.displayName) \(slot + 1): \(action.displayName)"
    }

    func setDictionaryTermsText(_ text: String) {
        // Rebuild the manual entries from the text box, preserving learned entries.
        let previousManualCanonicals = Set(
            preferences.dictionaryEntries
                .filter { $0.source == .manual }
                .map { $0.canonical.lowercased() }
        )
        let canonicals = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let now = Date()
        let manual = canonicals.map { DictionaryEntry(manualTerm: $0, at: now) }
        let learned = preferences.dictionaryEntries.filter { $0.source == .learned }
        preferences.dictionaryEntries = manual + learned
        persistPreferences()
        statusText = "Dictionary updated"
        if let newestAdded = manual.last(where: { !previousManualCanonicals.contains($0.canonical.lowercased()) }) {
            onDictionaryEntryAdded?(newestAdded)
        }
    }

    /// Learn a correction (or merge its alias into an existing entry). Returns both the affected
    /// entry and any pre-existing entry snapshot so Undo can cleanly revert merges or deletions.
    @discardableResult
    func upsertLearnedCorrectionWithPrevious(_ correction: LearnedCorrection) -> (entry: DictionaryEntry, previous: DictionaryEntry?)? {
        let existingByCanonical = preferences.dictionaryEntries.first {
            $0.canonical.lowercased() == correction.to.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        let (updated, id) = DictionaryStore.upsert(
            correction,
            into: preferences.dictionaryEntries,
            now: Date(),
            makeID: { UUID().uuidString }
        )
        preferences.dictionaryEntries = updated
        guard persistPreferences(),
              let entry = preferences.dictionaryEntries.first(where: { $0.id == id })
        else { return nil }
        return (entry, existingByCanonical)
    }

    /// Learn a correction (or merge its alias into an existing entry). Returns the affected
    /// entry so the undo toast can reference it by id.
    @discardableResult
    func upsertLearnedCorrection(_ correction: LearnedCorrection) -> DictionaryEntry? {
        upsertLearnedCorrectionWithPrevious(correction)?.entry
    }

    func undoDictionaryEntry(id: String, restoring previous: DictionaryEntry?) {
        if let previous {
            if let index = preferences.dictionaryEntries.firstIndex(where: { $0.id == id }) {
                preferences.dictionaryEntries[index] = previous
            } else {
                preferences.dictionaryEntries.append(previous)
            }
        } else {
            preferences.dictionaryEntries.removeAll { $0.id == id }
        }
        guard persistPreferences() else { return }
        statusText = "Undid dictionary addition"
    }

    func removeDictionaryEntry(id: String) {
        preferences.dictionaryEntries.removeAll { $0.id == id }
        guard persistPreferences() else { return }
    }

    func updateDictionaryEntry(_ entry: DictionaryEntry) {
        guard let index = preferences.dictionaryEntries.firstIndex(where: { $0.id == entry.id }) else { return }
        preferences.dictionaryEntries[index] = entry
        guard persistPreferences() else { return }
    }

    func setAutoLearnEnabled(_ enabled: Bool) {
        guard preferences.autoLearnCorrectionsEnabled != enabled else { return }
        preferences.autoLearnCorrectionsEnabled = enabled
        guard persistPreferences() else { return }
        statusText = enabled ? "Auto-learn on" : "Auto-learn off"
    }

    func refreshEngineStatus() async {
        engineState = .checking
        await loadEngineStatus(startEngineIfOffline: true)
        await refreshStartupChecks()
    }

    func restartEngine(forceExternal: Bool = false) async {
        engineState = .checking
        statusText = "Restarting engine"

        EngineSupervisor.shared.preferredBackendMode = preferences.engineBackendMode
        EngineSupervisor.shared.selectedASRProvider = preferences.asrProvider
        let startResult = await EngineSupervisor.shared.restart(forceExternal: forceExternal)
        switch startResult {
        case .alreadyOnline, .started:
            await loadEngineStatus(startEngineIfOffline: false)
        case .stillStarting, .unavailable, .failed:
            providerStatuses = []
            modelStatuses = []
            diarizationProviderStatuses = []
            translationProviderStatuses = []
            transcripts = []
            engineState = .offline(startResult.detail)
            statusText = startResult.detail
        }
        await refreshStartupChecks()
    }

    func refreshStartupChecks() async {
        startupChecks = [
            StartupCheckItem(
                id: "preflight",
                title: "Startup preflight",
                detail: "Checking app, permissions, engine, and model state.",
                state: .checking,
                action: nil
            )
        ]

        async let launchServicesCount = Self.omniVoiceLaunchServicesRegistrationCount()
        async let localSigningIdentityCount = Self.omniVoiceSigningIdentityCount()

        let currentAppPath = Bundle.main.bundleURL.path
        // Dev builds install to ~/Applications; the DMG installs to /Applications.
        let expectedAppPath = "\(NSHomeDirectory())/Applications/OmniCadence.app"
        let acceptedAppPaths: Set<String> = [expectedAppPath, "/Applications/OmniCadence.app"]
        let appPathState: StartupCheckState = acceptedAppPaths.contains(currentAppPath) ? .passed : .failed

        let registrationCount = await launchServicesCount
        let registrationState: StartupCheckState = registrationCount == 1 ? .passed : .failed

        let signingIdentityCount = await localSigningIdentityCount
        let signingState: StartupCheckState = signingIdentityCount == 1 ? .passed : .warning
        let signingDetail: String
        if signingIdentityCount == 1 {
            signingDetail = "One OmniCadence signing identity is visible."
        } else if signingIdentityCount == 0 {
            signingDetail = "No OmniCadence signing identity is visible to the user keychain search list."
        } else {
            signingDetail = "\(signingIdentityCount) OmniCadence signing identities are visible. The launcher will probe signing and fall back if Apple blocks one."
        }

        let selectedModel = modelStatus(for: preferences.asrProvider)
        let selectedProvider = providerInfo(for: preferences.asrProvider)
        let selectedDiarizationProvider = diarizationProviderInfo(for: preferences.conversationDiarizationProvider)
            ?? (preferences.conversationDiarizationProvider.hasPrefix("mlx-sortformer")
                ? diarizationProviderInfo(for: "sortformer-coreml-ane")
                : nil)
        let modelState: StartupCheckState
        let modelDetail: String
        if isServiceModeReady {
            modelState = .passed
            modelDetail = "Service Mode active: \(serviceModeStatusSummary)."
        } else if isServiceModeEnabled {
            modelState = .warning
            modelDetail = "Service Mode enabled — add your Deepgram API key in Settings → Models."
        } else if preferences.asrProvider == .fake {
            modelState = .warning
            modelDetail = "Fake ASR is selected for testing."
        } else if preferences.asrProvider == .parakeetCoreMLANE {
            if CoreMLParakeetTranscriber().isModelCached {
                modelState = .passed
                modelDetail = "Parakeet TDT v3 (CoreML ANE) is installed on-device."
            } else {
                modelState = .passed
                modelDetail = "Parakeet TDT v3 (CoreML ANE) ready (auto-downloads on first dictation)."
            }
        } else if preferences.asrProvider == .appleSpeech {
            modelState = .passed
            modelDetail = "Apple Speech (built-in macOS on-device recognizer) is ready."
        } else if let selectedProvider, !selectedProvider.available {
            modelState = .failed
            modelDetail = selectedProvider.reason ?? "\(selectedProvider.label) is unavailable."
        } else if let selectedModel, selectedModel.installed {
            modelState = .passed
            modelDetail = "\(selectedModel.label) is installed."
        } else if let selectedModel {
            modelState = .failed
            modelDetail = "\(selectedModel.label) is missing: \(selectedModel.missingFiles.joined(separator: ", "))"
        } else {
            modelState = .warning
            modelDetail = "Model status has not loaded yet."
        }

        let diarizationState: StartupCheckState
        let diarizationDetail: String
        if isServiceModeReady && preferences.serviceMode.deepgramDiarize {
            diarizationState = .passed
            diarizationDetail = "Deepgram cloud diarization active (zero local models loaded)."
        } else if !conversationDiarizationEnabled {
            diarizationState = .passed
            diarizationDetail = "Speaker diarization is off. Conversation transcription still uses Parakeet."
        } else if let selectedDiarizationProvider, selectedDiarizationProvider.available {
            diarizationState = .passed
            diarizationDetail = "\(selectedDiarizationProvider.label) is ready."
        } else if let selectedDiarizationProvider {
            diarizationState = .failed
            diarizationDetail = selectedDiarizationProvider.reason ?? "\(selectedDiarizationProvider.label) is unavailable."
        } else if preferences.conversationDiarizationProvider == "sortformer-coreml-ane"
            || preferences.conversationDiarizationProvider.hasPrefix("mlx-sortformer") {
            diarizationState = .passed
            diarizationDetail = "Sortformer (CoreML ANE) is built-in and ready for meetings."
        } else {
            diarizationState = .warning
            diarizationDetail = "Diarization provider status has not loaded yet."
        }

        startupChecks = [
            StartupCheckItem(
                id: "app-path",
                title: "Stable app path",
                detail: appPathState == .passed ? currentAppPath : "Running from \(currentAppPath); expected \(expectedAppPath) or /Applications/OmniCadence.app.",
                state: appPathState,
                action: .refresh
            ),
            StartupCheckItem(
                id: "launch-services",
                title: "Apple app registry",
                detail: registrationCount == 1
                    ? "One OmniCadence registration is active."
                    : "\(registrationCount) OmniCadence registrations are active. Relaunch through the OmniCadence launcher to repair this.",
                state: registrationState,
                action: .refresh
            ),
            StartupCheckItem(
                id: "signing",
                title: "Signing identity",
                detail: signingDetail,
                state: signingState,
                action: .refresh
            ),
            StartupCheckItem(
                id: "accessibility",
                title: "Accessibility",
                detail: accessibilityTrusted
                    ? "Allowed for cursor detection and text insertion."
                    : "Required for cursor detection and final text insertion. If it still shows required after allowing it, reset the OmniCadence Accessibility record.",
                state: accessibilityTrusted ? .passed : .failed,
                action: accessibilityTrusted ? nil : .accessibility
            ),
            StartupCheckItem(
                id: "microphone",
                title: "Microphone",
                detail: microphoneAuthorized ? "Allowed for recording." : "Required for dictation.",
                state: microphoneAuthorized ? .passed : .failed,
                action: microphoneAuthorized ? nil : .microphone
            ),
            StartupCheckItem(
                id: "engine",
                title: "Engine",
                detail: engineState.detail,
                state: engineState == .online ? .passed : .failed,
                action: engineState == .online ? nil : .engine
            ),
            StartupCheckItem(
                id: "model",
                title: "Selected model",
                detail: modelDetail,
                state: modelState,
                action: modelState == .failed ? .model : nil
            ),
            StartupCheckItem(
                id: "diarization",
                title: "Speaker diarization",
                detail: diarizationDetail,
                state: diarizationState,
                action: diarizationState == .failed ? .diarizationModel : nil
            )
        ]
    }

    private func loadEngineStatus(startEngineIfOffline: Bool) async {
        do {
            _ = try await engineClient.health()
            let fetchedProviderStatuses = try await engineClient.providers()
            let expectPythonProviders = !EngineSupervisor.shared.isUsingRustBackend
                && !preferences.prefersRustEngine(rustBinaryAvailable: EngineSupervisor.shared.isRustBinaryAvailable)
            let missingProviderIDs = expectPythonProviders
                ? EngineProviderContract.missingRequiredASRProviderIDs(in: fetchedProviderStatuses)
                : []
            if !missingProviderIDs.isEmpty {
                if startEngineIfOffline {
                    statusText = "Restarting outdated engine"
                    let startResult = await EngineSupervisor.shared.restart(forceExternal: true)
                    switch startResult {
                    case .alreadyOnline, .started:
                        await loadEngineStatus(startEngineIfOffline: false)
                        return
                    case .stillStarting, .unavailable, .failed:
                        providerStatuses = []
                        diarizationProviderStatuses = []
                        translationProviderStatuses = []
                        modelStatuses = []
                        transcripts = []
                        engineState = .offline(startResult.detail)
                        statusText = startResult.detail
                        return
                    }
                }

                providerStatuses = fetchedProviderStatuses
                diarizationProviderStatuses = []
                translationProviderStatuses = []
                modelStatuses = []
                transcripts = []
                let missing = missingProviderIDs.joined(separator: ", ")
                engineState = .offline("Engine is outdated. Missing providers: \(missing)")
                statusText = "Engine restart required"
                return
            }

            providerStatuses = fetchedProviderStatuses
            diarizationProviderStatuses = try await engineClient.diarizationProviders()
            translationProviderStatuses = try await engineClient.translationProviders()
            modelStatuses = try await engineClient.models()
            await refreshTranslationCapabilities()
            transcripts = (try? await engineClient.transcripts(limit: 100)) ?? transcripts
            omniMemories = (try? await engineClient.omniMemories()) ?? omniMemories
            engineRuntimeStatus = try? await engineClient.engineStatus()
            engineVoiceProfiles = (try? await engineClient.voiceSettingsProfiles()) ?? engineVoiceProfiles
            engineEvents = (try? await engineClient.events(limit: 10)) ?? engineEvents
            engineState = .online
            statusText = "Engine online"
        } catch {
            if startEngineIfOffline {
                let errText = error.localizedDescription.lowercased()
                let isAuthMismatch = errText.contains("401") || errText.contains("unauthorized")
                let startResult: EngineStartResult
                if isAuthMismatch {
                    statusText = "Re-syncing engine auth token…"
                    startResult = await EngineSupervisor.shared.restart(forceExternal: true)
                } else {
                    startResult = await EngineSupervisor.shared.startIfNeeded()
                }
                switch startResult {
                case .alreadyOnline, .started:
                    await loadEngineStatus(startEngineIfOffline: false)
                    return
                case .stillStarting, .unavailable, .failed:
                    providerStatuses = []
                    diarizationProviderStatuses = []
                    translationProviderStatuses = []
                    modelStatuses = []
                    transcripts = []
                    engineState = .offline(startResult.detail)
                    statusText = startResult.detail
                    return
                }
            }
            providerStatuses = []
            diarizationProviderStatuses = []
            translationProviderStatuses = []
            modelStatuses = []
            transcripts = []
            engineState = .offline(error.localizedDescription)
            statusText = "Engine offline"
        }
    }

    func refreshTranscripts(updateStatus: Bool = true) async {
        do {
            let fetched = try await engineClient.transcripts(limit: 100)
            // Preserve any locally-recorded optimistic transcripts that haven't synced to the engine yet,
            // and guarantee newest -> oldest top-down ordering.
            var mergedByID: [String: EngineTranscriptRecord] = [:]
            for record in fetched {
                mergedByID[record.id] = record
            }
            for local in transcripts where local.id.hasPrefix("local-") && mergedByID[local.id] == nil {
                mergedByID[local.id] = local
            }
            transcripts = Array(EngineTranscriptRecord.sortedNewestFirst(Array(mergedByID.values)).prefix(200))
            if updateStatus {
                statusText = "Conversation history refreshed"
            }
        } catch {
            if updateStatus {
                statusText = "Conversation history unavailable"
            }
        }
    }

    /// Immediately prepends a completed dictation to Transcript History (index 0 = newest at top)
    /// and persists it to the local engine database (`POST /api/transcripts`) so CoreML, Deepgram,
    /// Apple Speech, and local zero-LLM dictations are always captured in History & Transcript Cache.
    func recordDictationTranscript(
        rawText: String,
        cleanedText: String,
        source: String = "dictation",
        provider: String? = nil,
        style: String? = nil,
        durationMs: Int? = nil
    ) async {
        let trimmedRaw = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCleaned = cleanedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty || !trimmedCleaned.isEmpty else { return }

        let effectiveRaw = trimmedRaw.isEmpty ? trimmedCleaned : trimmedRaw
        let effectiveCleaned = trimmedCleaned.isEmpty ? effectiveRaw : trimmedCleaned
        let effectiveProvider = provider ?? (isServiceModeReady ? "deepgram" : preferences.asrProvider.rawValue)
        let effectiveStyle = style ?? preferences.style.rawValue

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let localID = "local-\(UUID().uuidString)"
        let optimistic = EngineTranscriptRecord(
            id: localID,
            createdAt: formatter.string(from: Date()),
            source: source,
            rawText: effectiveRaw,
            cleanedText: effectiveCleaned,
            provider: effectiveProvider,
            style: effectiveStyle,
            durationMs: durationMs
        )

        transcripts.insert(optimistic, at: 0)
        if transcripts.count > 200 {
            transcripts = Array(transcripts.prefix(200))
        }

        let request = EngineTranscriptCreateRequest(
            source: source,
            rawText: effectiveRaw,
            cleanedText: effectiveCleaned,
            provider: effectiveProvider,
            style: effectiveStyle,
            durationMs: durationMs
        )
        if let saved = try? await engineClient.recordTranscript(request) {
            transcripts.removeAll { $0.id == localID || $0.id == saved.id }
            transcripts.insert(saved, at: 0)
            transcripts = Array(EngineTranscriptRecord.sortedNewestFirst(transcripts).prefix(200))
        }
    }

    /// Updates the most recent matching transcript in-place after a #1 Silent AI Upgrade.
    func updateLatestTranscriptText(from previousText: String, to upgradedText: String) {
        guard let idx = transcripts.firstIndex(where: { $0.displayText == previousText }) else { return }
        let existing = transcripts[idx]
        transcripts[idx] = EngineTranscriptRecord(
            id: existing.id,
            createdAt: existing.createdAt,
            source: existing.source,
            rawText: existing.rawText,
            cleanedText: upgradedText,
            provider: existing.provider,
            style: existing.style,
            audioBytes: existing.audioBytes,
            sampleRate: existing.sampleRate,
            durationMs: existing.durationMs
        )
    }

    func loadConversations() async {
        do {
            conversationSessions = try await engineClient.conversations(limit: 100)
        } catch {
            statusText = "Conversation history unavailable"
        }
    }

    func loadConversationDetail(_ session: ConversationSession) async {
        guard !isConversationRecording else {
            statusText = "Stop recording before opening saved conversations"
            return
        }

        do {
            selectedConversationDetail = try await engineClient.conversationDetail(sessionID: session.id)
            statusText = "Conversation loaded"
        } catch {
            statusText = "Conversation unavailable"
        }
    }

    func updateConversation(sessionID: String, request: ConversationDetailUpdateRequest) async {
        // #5 Opt-in local speaker voiceprint enrollment when the user renames a speaker
        if preferences.nextGenVoice.speakerVoiceprintsEnabled,
           let cachedForSession = sessionSpeakerEmbeddings[sessionID]
        {
            var enrolledAny = false
            for (speakerID, displayName) in request.speakerNames {
                let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty,
                      !Self.isGenericSpeakerLabel(trimmedName),
                      let embedding = cachedForSession[speakerID]
                else { continue }
                speakerVoiceprintStore.enroll(displayName: trimmedName, embedding: embedding)
                enrolledAny = true
            }
            if enrolledAny {
                enrolledSpeakerVoiceprints = speakerVoiceprintStore.allVoiceprints()
            }
        }

        do {
            let detail = try await engineClient.updateConversation(sessionID: sessionID, request: request)
            selectedConversationDetail = detail
            if let index = conversationSessions.firstIndex(where: { $0.id == sessionID }) {
                conversationSessions[index] = detail.session
            }
            if preferences.automaticallyArchiveConversations {
                archiveConversation(detail)
            } else {
                statusText = "Conversation updated"
            }
        } catch {
            statusText = "Conversation update failed"
        }
    }

    func deleteConversation(_ session: ConversationSession) async {
        guard activeConversation?.id != session.id else {
            statusText = "Stop recording before deleting"
            return
        }

        do {
            try await engineClient.deleteConversation(sessionID: session.id)
            conversationSessions.removeAll { $0.id == session.id }
            if selectedConversationDetail?.session.id == session.id {
                selectedConversationDetail = nil
            }
            statusText = "Conversation deleted"
        } catch {
            statusText = "Conversation delete failed"
        }
    }

    func deleteConversations(sessionIDs: Set<String>) async {
        let requestedIDs = sessionIDs.filter { activeConversation?.id != $0 }
        guard !requestedIDs.isEmpty else {
            statusText = "No deletable conversations selected"
            return
        }

        var deletedIDs = Set<String>()
        var failedCount = 0
        for sessionID in requestedIDs {
            do {
                try await engineClient.deleteConversation(sessionID: sessionID)
                deletedIDs.insert(sessionID)
            } catch {
                failedCount += 1
            }
        }

        if !deletedIDs.isEmpty {
            conversationSessions.removeAll { deletedIDs.contains($0.id) }
            if let selectedConversationDetail, deletedIDs.contains(selectedConversationDetail.session.id) {
                self.selectedConversationDetail = nil
                if !isConversationRecording {
                    conversationSegments = []
                    conversationAssistCards = []
                }
            }
        }

        if failedCount == 0 {
            statusText = deletedIDs.count == 1 ? "Conversation deleted" : "\(deletedIDs.count) conversations deleted"
        } else if deletedIDs.isEmpty {
            statusText = "Conversation delete failed"
        } else {
            statusText = "\(deletedIDs.count) deleted, \(failedCount) failed"
        }
    }

    func clearConversationDatabase() async {
        guard !isConversationRecording, activeConversation == nil else {
            statusText = "Stop recording before clearing conversations"
            return
        }

        do {
            let sessions = try await engineClient.conversations(limit: 1000)
            guard !sessions.isEmpty else {
                conversationSessions = []
                selectedConversationDetail = nil
                conversationSegments = []
                conversationAssistCards = []
                statusText = "Conversation database already empty"
                return
            }

            var deletedCount = 0
            var failedCount = 0
            for session in sessions {
                do {
                    try await engineClient.deleteConversation(sessionID: session.id)
                    deletedCount += 1
                } catch {
                    failedCount += 1
                }
            }

            await loadConversations()
            if conversationSessions.isEmpty {
                selectedConversationDetail = nil
                conversationSegments = []
                conversationAssistCards = []
            }

            if failedCount == 0 {
                statusText = deletedCount == 1 ? "Conversation database cleared" : "\(deletedCount) conversations cleared"
            } else {
                statusText = "\(deletedCount) cleared, \(failedCount) failed"
            }
        } catch {
            statusText = "Conversation clear failed"
        }
    }

    func syncConversationArchiveToDatabase() async {
        guard !isConversationRecording else {
            statusText = "Stop recording before syncing conversations"
            return
        }

        let conversationsURL = conversationArchiveRootURL.appending(path: "Conversations", directoryHint: .isDirectory)
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: conversationsURL.path(percentEncoded: false)) else {
            statusText = "No archived conversations found"
            return
        }

        do {
            let folderURLs = try fileManager.contentsOfDirectory(
                at: conversationsURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )

            var details: [ConversationDetail] = []
            var failedCount = 0
            for folderURL in folderURLs {
                guard (try? folderURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    continue
                }
                let transcriptURL = folderURL.appending(path: "transcript.json")
                guard fileManager.fileExists(atPath: transcriptURL.path(percentEncoded: false)) else {
                    continue
                }
                do {
                    let data = try Data(contentsOf: transcriptURL)
                    let detail = try EngineCoding.decoder.decode(ConversationDetail.self, from: data)
                    details.append(detail)
                } catch {
                    failedCount += 1
                }
            }

            guard !details.isEmpty else {
                statusText = failedCount == 0 ? "No archived conversations found" : "\(failedCount) archives could not be read"
                return
            }

            var createdCount = 0
            var updatedCount = 0
            for detail in details.sorted(by: { $0.session.startedAt < $1.session.startedAt }) {
                do {
                    let result = try await engineClient.importConversation(detail)
                    if result.status == "created" {
                        createdCount += 1
                    } else {
                        updatedCount += 1
                    }
                } catch {
                    failedCount += 1
                }
            }

            await loadConversations()
            var parts: [String] = []
            if createdCount > 0 {
                parts.append("\(createdCount) imported")
            }
            if updatedCount > 0 {
                parts.append("\(updatedCount) updated")
            }
            if failedCount > 0 {
                parts.append("\(failedCount) failed")
            }
            statusText = parts.isEmpty ? "Conversation archive already synced" : "Archive sync: \(parts.joined(separator: ", "))"
        } catch {
            statusText = "Archive sync failed"
        }
    }

    func createConversationSession(
        captureMode: ConversationCaptureMode = .microphoneOnly,
        title: String = "Conversation"
    ) async -> ConversationSession? {
        do {
            let session = try await engineClient.createConversation(
                ConversationSessionCreateRequest(
                    title: title,
                    captureMode: captureMode,
                    asrProvider: preferences.asrProvider.rawValue,
                    diarizationProvider: effectiveConversationDiarizationProviderID(),
                    externalProcessingEnabled: false
                )
            )
            activeConversation = session
            conversationSegments = []
            conversationAssistCards = []
            selectedConversationDetail = nil
            isConversationRecording = true
            isConversationFinalizing = false
            statusText = "Conversation recording"
            return session
        } catch {
            isConversationFinalizing = false
            statusText = "Conversation start failed"
            return nil
        }
    }

    func appendConversationSegment(_ request: ConversationSegmentCreateRequest) async {
        guard isConversationRecording, let activeConversation, activeConversation.isActive else { return }
        let sessionID = activeConversation.id

        if request.state == .live {
            updateLiveConversationSegment(request, sessionID: sessionID)
            requestLiveConversationDiarizationPreviewIfNeeded(request, sessionID: sessionID)
            return
        }

        // Drop speaker bleed before it is persisted, so the saved transcript
        // never contains the far side's words twice.
        if isEchoOfSystemAudio(request) {
            removeLiveConversationSegment(sessionID: sessionID)
            return
        }

        // #5 Opt-in local-only speaker voiceprint matching & in-memory caching for speaker enrollment
        var effectiveRequest = request
        if preferences.nextGenVoice.speakerVoiceprintsEnabled,
           let embedding = Self.extractVoiceprintEmbedding(
               fromFloat32Base64: request.audioPcmFloat32Base64,
               sampleRate: request.audioSampleRate
           )
        {
            let speakerKey = request.speakerId ?? request.speakerDisplayName ?? "unknown"
            cacheSessionSpeakerEmbedding(embedding, sessionID: sessionID, speakerID: speakerKey)

            let currentLabel = request.speakerDisplayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if (currentLabel.isEmpty || Self.isGenericSpeakerLabel(currentLabel)),
               let match = speakerVoiceprintStore.match(embedding: embedding)
            {
                let audioData = request.audioPcmFloat32Base64.flatMap { Data(base64Encoded: $0) }
                effectiveRequest = ConversationSegmentCreateRequest(
                    speakerID: request.speakerId,
                    speakerDisplayName: match.displayName,
                    audioStartMs: request.audioStartMs,
                    startMs: request.startMs,
                    endMs: request.endMs,
                    text: request.text,
                    state: request.state,
                    confidence: request.confidence,
                    audioPCMFloat32: audioData,
                    audioSampleRate: request.audioSampleRate
                )
            }
        }

        do {
            let segment = try await engineClient.addConversationSegment(sessionID: sessionID, request: effectiveRequest)
            guard isConversationRecording, self.activeConversation?.id == sessionID else { return }
            removeLiveConversationSegment(sessionID: sessionID)
            // Two lanes finalize independently, so arrival order isn't
            // chronological; keep the live transcript sorted by start time.
            ConversationSegmentOrdering.insert(segment, into: &conversationSegments)
            if preferences.meetingLiveCopilotEnabled {
                onMeetingCopilotTalkTimeChanged?(MeetingTalkTimeStats.compute(from: conversationSegments))
                if MeetingQuestionDetector.looksLikeQuestion(segment.text),
                   answeredQuestionSegmentIDs.insert(segment.id).inserted {
                    Task { @MainActor [weak self] in
                        await self?.answerLiveMeetingQuestion(segment: segment)
                    }
                }
                if let promise = MeetingCommitmentDetector.extractCommitment(
                    from: segment.text,
                    speakerID: segment.speakerID,
                    speakerDisplayName: segment.speakerDisplayName
                ) {
                    Task { @MainActor [weak self] in
                        await self?.recordMeetingPromise(promise)
                    }
                }
                let newJargon = MeetingJargonDetector.extractAcronyms(
                    from: segment.text,
                    excluding: decodedJargonTerms
                )
                if !newJargon.isEmpty {
                    let batch = Array(newJargon.prefix(2))
                    for term in batch { decodedJargonTerms.insert(term) }
                    Task { @MainActor [weak self] in
                        await self?.decodeLiveMeetingJargon(terms: batch)
                    }
                }
            }
        } catch {
            statusText = "Conversation segment failed"
        }
    }

    func appendConversationAssistCard(_ request: ConversationAssistCardCreateRequest) async {
        guard isConversationRecording, let activeConversation, activeConversation.isActive else { return }
        let sessionID = activeConversation.id

        do {
            let card = try await engineClient.addConversationAssistCard(sessionID: sessionID, request: request)
            guard isConversationRecording, self.activeConversation?.id == sessionID else { return }
            conversationAssistCards.append(card)
        } catch {
            statusText = "Assist card failed"
        }
    }

    func generateConversationInsights() async {
        guard !isGeneratingConversationInsights else { return }
        let route = effectiveConversationAIRoute
        guard isUnifiedAIRouteReady(route) else {
            statusText = "Configure an AI provider or agent in Settings → AI first"
            return
        }
        guard let detail = await conversationDetailForInsightGeneration() else {
            statusText = "No conversation selected"
            return
        }
        guard detail.segments.contains(where: { $0.state != .live && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            statusText = "No transcript yet"
            return
        }

        isGeneratingConversationInsights = true
        statusText = "Generating insights"
        defer { isGeneratingConversationInsights = false }

        do {
            let reply = try await runUnifiedAI(
                messages: [
                    AIChatMessage(role: .system, content: ConversationInsightSynthesis.systemPrompt),
                    AIChatMessage(role: .user, content: ConversationInsightSynthesis.userPrompt(for: detail)),
                ],
                attachments: [],
                webSearchEnabled: conversationAIWebSearchEnabled,
                routeOverride: route,
                modelOverride: conversationAIModelOverride
            )

            let requests = nonDuplicateInsightRequests(
                ConversationInsightSynthesis.cardRequests(from: reply),
                existingCards: detail.assistCards
            )
            guard !requests.isEmpty else {
                statusText = "No new insights"
                return
            }

            var cards: [ConversationAssistCard] = []
            for request in requests {
                let card = try await engineClient.addConversationAssistCard(sessionID: detail.session.id, request: request)
                cards.append(card)
            }
            mergeGeneratedConversationAssistCards(cards, sessionID: detail.session.id)
            statusText = cards.count == 1 ? "Generated 1 insight" : "Generated \(cards.count) insights"
        } catch {
            statusText = "Insight AI failed"
        }
    }

    func stopConversationSession() async {
        guard let activeConversation else {
            isConversationRecording = false
            isConversationFinalizing = false
            return
        }
        let sessionID = activeConversation.id

        do {
            let stopped = try await engineClient.stopConversation(sessionID: sessionID)
            guard self.activeConversation?.id == sessionID else { return }
            conversationSessions.insert(stopped, at: 0)
            self.activeConversation = nil
            isConversationRecording = false
            isConversationFinalizing = false
            await loadConversations()
            await loadAndArchiveStoppedConversation(sessionID: sessionID)
            disableConversationDiarizationWhenIdle()
        } catch {
            isConversationFinalizing = false
            statusText = "Conversation stop failed"
        }
    }

    /// The capture mode this machine can actually honor: system-audio taps need
    /// macOS 14.2+; below that the preference quietly records mic-only.
    private func resolvedConversationCaptureMode() -> ConversationCaptureMode {
        guard preferences.conversationCaptureMode == .microphoneAndSystemAudio else {
            return .microphoneOnly
        }
        if #available(macOS 14.2, *) {
            return .microphoneAndSystemAudio
        }
        return .microphoneOnly
    }

    func setConversationCaptureMode(_ mode: ConversationCaptureMode) {
        guard preferences.conversationCaptureMode != mode else { return }
        preferences.conversationCaptureMode = mode
        _ = persistPreferences()
        statusText = mode == .microphoneAndSystemAudio
            ? "Conversations capture mic + system audio"
            : "Conversations capture microphone only"
    }

    /// Starts the "Them" lane on the system-audio tap. A failure here (most
    /// likely the user declining the System Audio Recording permission) keeps
    /// the mic lane recording rather than aborting the session.
    private func startSystemAudioLane(sessionID: String, provider: ASRProviderKind, referenceDate: Date) async {
        guard #available(macOS 14.2, *) else { return }
        let recorder = ConversationRecorderService(
            audioCapture: SystemAudioCaptureService(),
            streamingClient: EngineStreamingClient()
        )
        systemConversationRecorder = recorder
        let deepgramSystemConfig: ConversationRecorderService.DeepgramStreamConfig? = isServiceModeReady
            ? ConversationRecorderService.DeepgramStreamConfig(
                config: preferences.serviceMode,
                apiKey: effectiveDeepgramAPIKey,
                diarize: preferences.serviceMode.deepgramDiarize
            )
            : nil
        do {
            try await recorder.start(
                sessionID: sessionID,
                provider: provider,
                microphoneID: nil,
                liveDiarizationEnabled: false,
                speakerOverride: (deepgramSystemConfig?.diarize == true) ? nil : .them,
                deepgram: deepgramSystemConfig,
                referenceDate: referenceDate,
                onSegment: { [weak self] request in
                    await self?.appendConversationSegment(request)
                },
                onAssistCard: { [weak self] request in
                    await self?.appendConversationAssistCard(request)
                }
            )
        } catch {
            systemConversationRecorder = nil
            statusText = "System audio unavailable (\(error.localizedDescription)) — recording mic only"
        }
    }

    /// True when a settled mic segment only repeats what the system lane already
    /// captured — the speakers bleeding into the microphone during two-track
    /// capture without headphones. Only applies while the system lane is
    /// actually running, so a mic-only session never suppresses anything.
    private static func isGenericSpeakerLabel(_ label: String) -> Bool {
        let lower = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return true }
        if lower == "me" || lower == "you" || lower == "them" || lower == "other" || lower == "unknown" || lower == "speaker" {
            return true
        }
        if lower.hasPrefix("speaker ") || lower.hasPrefix("speaker_") || lower.hasPrefix("spk_") {
            return true
        }
        return false
    }

    private static func extractVoiceprintEmbedding(fromFloat32Base64 base64: String?, sampleRate: Int?) -> [Float]? {
        guard let base64, !base64.isEmpty, let data = Data(base64Encoded: base64), data.count >= 4 else {
            return nil
        }
        let sampleCount = data.count / MemoryLayout<Float>.size
        var samples = [Float](repeating: 0, count: sampleCount)
        _ = samples.withUnsafeMutableBytes { dst in
            data.copyBytes(to: dst, count: sampleCount * MemoryLayout<Float>.size)
        }
        let rate = Double(sampleRate ?? 16_000)
        return SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: samples, sampleRate: rate)
    }

    private func cacheSessionSpeakerEmbedding(_ embedding: [Float], sessionID: String, speakerID: String) {
        var sessionMap = sessionSpeakerEmbeddings[sessionID] ?? [:]
        if let existing = sessionMap[speakerID], existing.count == embedding.count {
            var blended = [Float](repeating: 0, count: embedding.count)
            var normSq: Float = 0
            for i in 0..<embedding.count {
                let value = existing[i] * 0.7 + embedding[i] * 0.3
                blended[i] = value
                normSq += value * value
            }
            let norm = sqrt(normSq)
            if norm > 1e-6 {
                for i in 0..<blended.count { blended[i] /= norm }
                sessionMap[speakerID] = blended
            }
        } else {
            sessionMap[speakerID] = embedding
        }
        sessionSpeakerEmbeddings[sessionID] = sessionMap
        sessionSpeakerEmbeddingOrder.removeAll { $0 == sessionID }
        sessionSpeakerEmbeddingOrder.append(sessionID)
        while sessionSpeakerEmbeddingOrder.count > 16 {
            let evicted = sessionSpeakerEmbeddingOrder.removeFirst()
            sessionSpeakerEmbeddings.removeValue(forKey: evicted)
        }
    }

    private func isEchoOfSystemAudio(_ request: ConversationSegmentCreateRequest) -> Bool {
        guard systemConversationRecorder != nil,
              request.speakerID == TwoTrackSpeaker.me.speakerID else { return false }

        return EchoSuppression.isEchoOfSystemAudio(
            micText: request.text,
            micStartMs: request.startMs,
            micEndMs: request.endMs,
            segments: conversationSegments
        )
    }

    private func stopSystemAudioLane() async {
        guard let recorder = systemConversationRecorder else { return }
        systemConversationRecorder = nil
        try? await recorder.stop()
    }

    private func cancelSystemAudioLane() {
        systemConversationRecorder?.cancel()
        systemConversationRecorder = nil
    }

    func setMeetingAutoDetectEnabled(_ enabled: Bool) {
        guard preferences.meetingAutoDetectEnabled != enabled else { return }
        preferences.meetingAutoDetectEnabled = enabled
        _ = persistPreferences()
    }

    func setMeetingAutoStartWithoutPrompt(_ enabled: Bool) {
        guard preferences.meetingAutoStartWithoutPrompt != enabled else { return }
        preferences.meetingAutoStartWithoutPrompt = enabled
        _ = persistPreferences()
    }

    func setMeetingLiveCopilotEnabled(_ enabled: Bool) {
        guard preferences.meetingLiveCopilotEnabled != enabled else { return }
        preferences.meetingLiveCopilotEnabled = enabled
        _ = persistPreferences()
        if !enabled {
            stopMeetingCopilotLoop(keepPinnedModals: false)
        } else if isConversationRecording, let active = activeConversation {
            startMeetingCopilotLoop(title: active.title)
        }
    }

    func setMeetingCopilotCorner(_ corner: MeetingCopilotCorner) {
        guard preferences.meetingCopilotCorner != corner else { return }
        preferences.meetingCopilotCorner = corner
        _ = persistPreferences()
        onThemeChanged?(activeTheme, preferences.appearanceMode)
    }

    func toggleMeetingCopilotCorner() {
        setMeetingCopilotCorner(preferences.meetingCopilotCorner == .topRight ? .topLeft : .topRight)
    }

    func setMeetingStealthModeEnabled(_ enabled: Bool) {
        guard preferences.meetingStealthModeEnabled != enabled else { return }
        preferences.meetingStealthModeEnabled = enabled
        _ = persistPreferences()
        onThemeChanged?(activeTheme, preferences.appearanceMode)
    }

    func setMeetingAutoStopOnCallEnd(_ enabled: Bool) {
        guard preferences.meetingAutoStopOnCallEnd != enabled else { return }
        preferences.meetingAutoStopOnCallEnd = enabled
        _ = persistPreferences()
    }

    // Service Mode, Productivity, and Meeting Co-Pilot methods are modularized in:
    // - AppModel+ServiceMode.swift
    // - AppModel+Productivity.swift
    // - AppModel+MeetingCopilot.swift

    func startConversationRecording(
        title: String = "Conversation",
        calendarContext: MeetingCalendarContext? = nil
    ) async {
        if !isEntitled(to: .conversationMode) {
            presentPaywall(for: .conversationMode)
            return
        }
        guard !isConversationStartInFlight, !isConversationRecording, !isConversationFinalizing,
              !conversationRecorder.recordingActive, systemConversationRecorder?.recordingActive != true else {
            statusText = isConversationFinalizing ? "Conversation finalizing" : "Conversation already recording"
            return
        }
        isConversationStartInFlight = true
        deferredConversationAction = nil
        liveDiarizationPreviewGeneration = 0
        lastCopilotAnalyzedSegmentCount = 0
        answeredQuestionSegmentIDs.removeAll()
        decodedJargonTerms.removeAll()
        activeMeetingPromises.removeAll()
        let resolvedCalendar = calendarContext ?? calendarService.currentMeetingContext()
        activeMeetingCalendarContext = resolvedCalendar
        let resolvedTitle = (title == "Conversation" ? resolvedCalendar?.title : nil) ?? title
        defer { isConversationStartInFlight = false }

        let captureMode = resolvedConversationCaptureMode()
        let twoTrack = captureMode == .microphoneAndSystemAudio
        // Conversation lanes stream through the engine; apple-speech is native-only,
        // so fall back to the default engine model for conversations.
        let conversationProvider = preferences.asrProvider.requiresPythonLegacyRuntime
            ? preferences.asrProvider
            : .parakeetTDTMLX

        guard let session = await createConversationSession(captureMode: captureMode, title: resolvedTitle) else {
            return
        }

        if let deferredConversationAction {
            await completeDeferredConversationAction(deferredConversationAction, sessionID: session.id, recorderStarted: false)
            return
        }

        // One clock origin for both lanes: their segment timestamps interleave
        // chronologically with no cross-track offset arithmetic.
        let referenceDate = Date()
        let deepgramMicConfig: ConversationRecorderService.DeepgramStreamConfig? = isServiceModeReady
            ? ConversationRecorderService.DeepgramStreamConfig(
                config: preferences.serviceMode,
                apiKey: effectiveDeepgramAPIKey,
                diarize: !twoTrack && preferences.serviceMode.deepgramDiarize
            )
            : nil
        do {
            try await conversationRecorder.start(
                sessionID: session.id,
                provider: conversationProvider,
                microphoneID: preferences.microphoneID,
                liveDiarizationEnabled: usesLiveConversationDiarizationStream && !twoTrack,
                speakerOverride: twoTrack ? .me : nil,
                deepgram: deepgramMicConfig,
                referenceDate: referenceDate,
                onBeforeAudioStart: { [recordingCuePlayer, preferences] in
                    recordingCuePlayer.playStartCue(preferences: preferences)
                },
                onSegment: { [weak self] request in
                    await self?.appendConversationSegment(request)
                },
                onAssistCard: { [weak self] request in
                    await self?.appendConversationAssistCard(request)
                }
            )
            if let deferredConversationAction {
                await completeDeferredConversationAction(deferredConversationAction, sessionID: session.id, recorderStarted: true)
                return
            }
            if twoTrack {
                await startSystemAudioLane(
                    sessionID: session.id,
                    provider: conversationProvider,
                    referenceDate: referenceDate
                )
            }
            if preferences.meetingLiveCopilotEnabled {
                startMeetingCopilotLoop(title: session.title)
            }
            statusText = "Conversation recording"
        } catch {
            deferredConversationAction = nil
            await bestEffortStopConversation(session.id)
            activeConversation = nil
            isConversationRecording = false
            isConversationFinalizing = false
            selectedConversationDetail = nil
            conversationSegments = []
            conversationAssistCards = []
            statusText = error.localizedDescription
        }
    }

    func stopConversationRecording() async {
        guard !isConversationStartInFlight else {
            deferredConversationAction = .stop
            isConversationFinalizing = true
            statusText = "Stopping conversation"
            return
        }

        guard !isConversationStopInFlight else { return }
        isConversationStopInFlight = true
        isConversationFinalizing = true
        liveDiarizationPreviewGeneration += 1
        statusText = "Finalizing conversation"
        defer { isConversationStopInFlight = false }

        var recorderError: Error?
        do {
            try await conversationRecorder.stop()
        } catch {
            recorderError = error
        }
        let wrapUpTitle = activeConversation?.title ?? "Meeting"
        let wrapUpSegments = conversationSegments.filter {
            $0.state != .live && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let wrapUpCalendar = activeMeetingCalendarContext
        let wrapUpPromises = activeMeetingPromises
        meetingStartedByAutoDetect = false

        await stopSystemAudioLane()
        stopMeetingCopilotLoop(keepPinnedModals: true)
        recordingCuePlayer.playStopCue(preferences: preferences)

        await stopConversationSession()
        if let recorderError {
            statusText = "Conversation saved; recorder warning: \(recorderError.localizedDescription)"
        }

        if preferences.meetingLiveCopilotEnabled, !wrapUpSegments.isEmpty {
            Task { @MainActor [weak self] in
                await self?.generateMeetingWrapUp(
                    title: wrapUpTitle,
                    segments: wrapUpSegments,
                    promises: wrapUpPromises,
                    calendarContext: wrapUpCalendar
                )
            }
        }
    }

    func cancelConversationRecording() {
        if isConversationStartInFlight {
            deferredConversationAction = .cancel
            isConversationFinalizing = false
            statusText = "Conversation cancelled"
            return
        }

        let sessionID = activeConversation?.id
        liveDiarizationPreviewGeneration += 1
        conversationRecorder.cancel()
        cancelSystemAudioLane()
        stopMeetingCopilotLoop(keepPinnedModals: false)
        recordingCuePlayer.playStopCue(preferences: preferences)
        activeConversation = nil
        isConversationRecording = false
        isConversationFinalizing = false
        selectedConversationDetail = nil
        conversationSegments = []
        conversationAssistCards = []
        statusText = "Conversation cancelled"
        disableConversationDiarizationWhenIdle()

        if let sessionID {
            Task {
                await bestEffortStopConversation(sessionID)
            }
        }
    }

    private func completeDeferredConversationAction(
        _ action: DeferredConversationAction,
        sessionID: String,
        recorderStarted: Bool
    ) async {
        deferredConversationAction = nil

        switch action {
        case .stop:
            isConversationFinalizing = true
            statusText = "Finalizing conversation"
            var recorderError: Error?
            if recorderStarted {
                do {
                    try await conversationRecorder.stop()
                } catch {
                    recorderError = error
                }
                await stopSystemAudioLane()
                recordingCuePlayer.playStopCue(preferences: preferences)
            }
            await stopConversationSession()
            if let recorderError {
                statusText = "Conversation saved; recorder warning: \(recorderError.localizedDescription)"
            }
        case .cancel:
            if recorderStarted {
                conversationRecorder.cancel()
                cancelSystemAudioLane()
                recordingCuePlayer.playStopCue(preferences: preferences)
            }
            _ = try? await engineClient.stopConversation(sessionID: sessionID)
            activeConversation = nil
            isConversationRecording = false
            isConversationFinalizing = false
            selectedConversationDetail = nil
            conversationSegments = []
            conversationAssistCards = []
            statusText = "Conversation cancelled"
            disableConversationDiarizationWhenIdle()
        }
    }

    private func updateLiveConversationSegment(_ request: ConversationSegmentCreateRequest, sessionID: String) {
        let liveID = liveConversationSegmentID(sessionID: sessionID)
        let existing = conversationSegments.first { $0.id == liveID }
        let speakerTurns = existing?.speakerTurns ?? []
        let liveWindow = ConversationLiveSegmentWindow.merge(
            existingStartMs: existing?.startMs,
            existingEndMs: existing?.endMs,
            incomingStartMs: request.startMs,
            incomingEndMs: request.endMs,
            speakerTurns: speakerTurns
        )
        let segment = ConversationSegment(
            id: liveID,
            sessionID: sessionID,
            speakerID: request.speakerID ?? existing?.speakerID ?? "pending-speaker",
            speakerDisplayName: request.speakerDisplayName ?? existing?.speakerDisplayName ?? "Identifying speaker",
            startMs: liveWindow.startMs,
            endMs: liveWindow.endMs,
            text: request.text,
            state: .live,
            confidence: request.confidence ?? existing?.confidence,
            speakerTurns: speakerTurns,
            speakerLines: existing?.speakerLines ?? []
        )

        if let index = conversationSegments.firstIndex(where: { $0.id == liveID }) {
            conversationSegments[index] = segment
        } else {
            conversationSegments.append(segment)
        }
    }

    private func requestLiveConversationDiarizationPreviewIfNeeded(
        _ request: ConversationSegmentCreateRequest,
        sessionID: String
    ) {
        guard usesLiveConversationDiarizationStream,
              request.audioPCMFloat32Base64 != nil,
              request.audioSampleRate != nil else {
            return
        }

        liveDiarizationPreviewGeneration += 1
        let generation = liveDiarizationPreviewGeneration
        Task { [weak self] in
            await self?.updateLiveConversationDiarizationPreview(
                request,
                sessionID: sessionID,
                generation: generation
            )
        }
    }

    private func updateLiveConversationDiarizationPreview(
        _ request: ConversationSegmentCreateRequest,
        sessionID: String,
        generation: Int
    ) async {
        do {
            let segment = try await engineClient.previewConversationSegment(sessionID: sessionID, request: request)
            guard liveDiarizationPreviewGeneration == generation,
                  isConversationRecording,
                  activeConversation?.id == sessionID else {
                return
            }

            let liveID = liveConversationSegmentID(sessionID: sessionID)
            if let index = conversationSegments.firstIndex(where: { $0.id == liveID }) {
                let current = conversationSegments[index]
                let speakerTurns = ConversationSpeakerTurnMerge.merge(
                    existing: current.speakerTurns,
                    preview: segment.speakerTurns,
                    replacingStartMs: request.audioStartMs,
                    replacingEndMs: request.endMs
                )
                let speakerLines = ConversationSpeakerLineMerge.merge(
                    existing: current.speakerLines,
                    preview: segment.speakerLines,
                    replacingStartMs: request.audioStartMs,
                    replacingEndMs: request.endMs
                )
                let liveWindow = ConversationLiveSegmentWindow.merge(
                    existingStartMs: current.startMs,
                    existingEndMs: current.endMs,
                    incomingStartMs: request.startMs,
                    incomingEndMs: request.endMs,
                    speakerTurns: speakerTurns
                )
                conversationSegments[index] = ConversationSegment(
                    id: liveID,
                    sessionID: sessionID,
                    speakerID: segment.speakerID,
                    speakerDisplayName: segment.speakerDisplayName,
                    startMs: liveWindow.startMs,
                    endMs: liveWindow.endMs,
                    text: current.text,
                    state: .live,
                    confidence: segment.confidence ?? current.confidence,
                    speakerTurns: speakerTurns,
                    speakerLines: speakerLines
                )
            }
        } catch {
            guard liveDiarizationPreviewGeneration == generation else {
                return
            }
            statusText = "Live diarization skipped"
        }
    }

    private func removeLiveConversationSegment(sessionID: String) {
        let liveID = liveConversationSegmentID(sessionID: sessionID)
        conversationSegments.removeAll { $0.id == liveID }
    }

    private func conversationDetailForInsightGeneration() async -> ConversationDetail? {
        if let activeConversation {
            return ConversationDetail(
                session: activeConversation,
                segments: conversationSegments.filter { $0.state != .live },
                assistCards: conversationAssistCards
            )
        }

        if let selectedConversationDetail {
            return selectedConversationDetail
        }

        guard let session = conversationSessions.first else {
            return nil
        }

        do {
            let detail = try await engineClient.conversationDetail(sessionID: session.id)
            selectedConversationDetail = detail
            return detail
        } catch {
            statusText = "Conversation unavailable"
            return nil
        }
    }

    private func conversationDetailForAIChat() async -> ConversationDetail? {
        if let activeConversation {
            return ConversationDetail(
                session: activeConversation,
                segments: conversationSegments,
                assistCards: conversationAssistCards
            )
        }

        if let selectedConversationDetail {
            return selectedConversationDetail
        }

        guard let session = conversationSessions.first else {
            return nil
        }

        do {
            let detail = try await engineClient.conversationDetail(sessionID: session.id)
            selectedConversationDetail = detail
            return detail
        } catch {
            statusText = "Conversation unavailable"
            return nil
        }
    }

    func nonDuplicateInsightRequests(
        _ requests: [ConversationAssistCardCreateRequest],
        existingCards: [ConversationAssistCard]
    ) -> [ConversationAssistCardCreateRequest] {
        var seen = Set(existingCards.map { insightKey(kind: $0.kind, title: $0.title, body: $0.body) })
        var unique: [ConversationAssistCardCreateRequest] = []

        for request in requests {
            let key = insightKey(kind: request.kind, title: request.title, body: request.body)
            guard !seen.contains(key) else {
                continue
            }
            seen.insert(key)
            unique.append(request)
        }

        return unique
    }

    private func insightKey(kind: ConversationAssistCardKind, title: String, body: String) -> String {
        [
            kind.rawValue,
            title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
        ].joined(separator: "|")
    }

    private func mergeGeneratedConversationAssistCards(_ cards: [ConversationAssistCard], sessionID: String) {
        guard !cards.isEmpty else { return }

        if activeConversation?.id == sessionID {
            conversationAssistCards.append(contentsOf: cards)
        }

        if let detail = selectedConversationDetail, detail.session.id == sessionID {
            selectedConversationDetail = ConversationDetail(
                session: detail.session,
                segments: detail.segments,
                assistCards: detail.assistCards + cards
            )
        }
    }

    func archiveConversation(_ detail: ConversationDetail, revealInFinder: Bool = false) {
        do {
            let folder = try ConversationArchive.write(detail, rootURL: conversationArchiveRootURL)
            if revealInFinder {
                revealArchiveFolder(folder)
                statusText = "Conversation exported and revealed: \(folder.lastPathComponent)"
            } else {
                statusText = "Conversation archived: \(folder.lastPathComponent)"
            }
        } catch {
            statusText = "Conversation archive failed: \(error.localizedDescription)"
        }
    }

    private func revealArchiveFolder(_ folder: URL) {
        let didSelect = NSWorkspace.shared.selectFile(
            folder.path(percentEncoded: false),
            inFileViewerRootedAtPath: conversationArchiveRootURL.path(percentEncoded: false)
        )

        if !didSelect {
            NSWorkspace.shared.open(folder)
        }
    }

    var conversationArchiveRootURL: URL {
        let path = preferences.conversationArchiveFolderPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.isEmpty {
            return ConversationArchive.defaultRootURL()
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    private func loadAndArchiveStoppedConversation(sessionID: String) async {
        do {
            let detail = try await engineClient.conversationDetail(sessionID: sessionID)
            selectedConversationDetail = detail
            if preferences.automaticallyArchiveConversations {
                archiveConversation(detail)
            } else {
                statusText = "Conversation saved"
            }
        } catch {
            statusText = "Conversation saved; archive unavailable"
        }
    }

    private func liveConversationSegmentID(sessionID: String) -> String {
        "live-\(sessionID)"
    }

    func refreshModelStatus() async {
        do {
            modelStatuses = try await engineClient.models()
        } catch {
            statusText = "Model status refresh failed"
        }
    }

    func refreshProviderAndModelStatus() async {
        do {
            providerStatuses = try await engineClient.providers()
            diarizationProviderStatuses = try await engineClient.diarizationProviders()
            translationProviderStatuses = try await engineClient.translationProviders()
            modelStatuses = try await engineClient.models()
            await refreshTranslationCapabilities()
        } catch {
            statusText = "Provider status refresh failed"
        }
    }

    func refreshTranslationCapabilities() async {
        do {
            let capabilities = try await engineClient.translationCapabilities(
                providerID: preferences.translationProvider.rawValue,
                modelProviderID: selectedTranslationModelProviderID(),
                modelPath: effectiveTranslationModelPath(),
                asrProviderID: preferences.asrProvider.rawValue
            )
            translationCapabilities = capabilities
            reconcileTranslationLanguages(with: capabilities)
        } catch {
            translationCapabilities = nil
            statusText = "Translation languages unavailable"
        }
    }

    func refreshMicrophones() {
        microphoneDevices = MicrophoneDeviceService.inputDevices()
        if let microphoneID = preferences.microphoneID,
           !microphoneDevices.contains(where: { $0.id == microphoneID }) {
            statusText = "Selected microphone is not connected"
        } else {
            statusText = "Microphones refreshed"
        }
    }

    func checkSelectedModelUpdate() async {
        await checkModelUpdate(providerID: preferences.asrProvider.rawValue)
    }

    func checkModelUpdate(providerID: String) async {
        guard providerID != ASRProviderKind.fake.rawValue else {
            statusText = "Fake ASR has no model download"
            return
        }

        do {
            let update = try await engineClient.checkModelUpdate(providerID: providerID)
            modelUpdateInfo = update
            let label = modelLabel(forProviderID: providerID)
            statusText = update.updateAvailable ? "\(label) update available" : "\(label) is current"
        } catch {
            statusText = "Model update check failed"
        }
    }

    func checkSelectedDiarizationModelUpdate() async {
        let providerID = preferences.conversationDiarizationProvider
        guard conversationDiarizationEnabled else {
            statusText = "Turn on speaker diarization first"
            return
        }

        do {
            let update = try await engineClient.checkModelUpdate(providerID: providerID)
            modelUpdateInfo = update
            statusText = update.updateAvailable ? "Diarization model update available" : "Diarization model is current"
        } catch {
            statusText = "Diarization update check failed"
        }
    }

    func checkSelectedTranslationModelUpdate() async {
        let providerID = selectedTranslationModelProviderID()

        do {
            let update = try await engineClient.checkModelUpdate(providerID: providerID, huggingFaceToken: huggingFaceTokenForRequest())
            modelUpdateInfo = update
            statusText = update.updateAvailable ? "Translation model update available" : "Translation model is current"
        } catch {
            statusText = "Translation update check failed"
        }
    }

    func downloadSelectedModel() async {
        await downloadModel(providerID: preferences.asrProvider.rawValue)
    }

    func installSelectedProviderRuntime() async {
        guard preferences.asrProvider == .canaryQwen25B else {
            statusText = "No runtime installer for selected model"
            return
        }

        engineState = .checking
        statusText = "Installing Canary runtime"
        let startResult = await EngineSupervisor.shared.installCanaryRuntime()
        switch startResult {
        case .alreadyOnline, .started:
            await loadEngineStatus(startEngineIfOffline: false)
            statusText = "Canary runtime install finished"
        case .stillStarting, .unavailable, .failed:
            providerStatuses = []
            modelStatuses = []
            diarizationProviderStatuses = []
            translationProviderStatuses = []
            transcripts = []
            engineState = .offline(startResult.detail)
            statusText = startResult.detail
        }
        await refreshStartupChecks()
    }

    func downloadModel(providerID: String) async {
        guard providerID != ASRProviderKind.fake.rawValue else {
            statusText = "Fake ASR has no model download"
            return
        }

        activeLocalDownloads.insert(providerID)
        localDownloadProgress[providerID] = 0.02
        localDownloadMessages[providerID] = "Starting download..."
        defer {
            activeLocalDownloads.remove(providerID)
        }

        if providerID == ASRProviderKind.parakeetCoreMLANE.rawValue {
            localDownloadMessages[providerID] = "Downloading & preparing CoreML Neural Engine model..."
            statusText = "Preparing CoreML Neural Engine model..."
            do {
                try await CoreMLParakeetTranscriber().prepareIfNeeded()
                localDownloadProgress[providerID] = 1.0
                localDownloadMessages[providerID] = "CoreML Neural Engine model ready on-device."
                statusText = "Parakeet TDT CoreML (Neural Engine) ready"
            } catch {
                localDownloadProgress.removeValue(forKey: providerID)
                localDownloadMessages[providerID] = "Download failed: \(error.localizedDescription)"
                statusText = "CoreML model download failed: \(error.localizedDescription)"
            }
            return
        }

        if providerID == CleanupModelRecommendation.qwen3_1_7BMLX4Bit.providerID
            || providerID == CleanupModelRecommendation.qwen3_4BInstructMLX4Bit.providerID {
            let label = CleanupModelRecommendation(providerID: providerID).displayName
            localDownloadMessages[providerID] = "Downloading \(label) from Hugging Face (MLX-Swift)..."
            statusText = "Downloading \(label) (MLX-Swift)..."
            do {
                try await MLXLocalCleanupService.shared.prepareModel(providerID: providerID) { [weak self] fraction in
                    let clamped = min(max(fraction, 0.01), 1.0)
                    let pct = Int((clamped * 100).rounded())
                    Task { @MainActor [weak self] in
                        self?.localDownloadProgress[providerID] = clamped
                        self?.localDownloadMessages[providerID] = pct >= 100
                            ? "Loading \(label) onto Apple Silicon GPU..."
                            : "Downloading \(label) (\(pct)%)..."
                        self?.statusText = "Downloading \(label) (\(pct)%)..."
                    }
                }
                installedMLXModelIDs.insert(providerID)
                localDownloadProgress[providerID] = 1.0
                localDownloadMessages[providerID] = "\(label) installed and loaded on Apple Silicon MLX."
                statusText = "\(label) ready (Apple Silicon MLX)"
            } catch {
                localDownloadProgress.removeValue(forKey: providerID)
                localDownloadMessages[providerID] = "Download failed: \(error.localizedDescription)"
                statusText = "\(label) download failed: \(error.localizedDescription)"
            }
            return
        }

        do {
            localDownloadMessages[providerID] = "Requesting download from engine..."
            let download = try await engineClient.downloadModel(
                providerID: providerID,
                huggingFaceToken: huggingFaceTokenForRequest()
            )
            modelDownloadStatus = download
            let initialMessage = download.message ?? "Model download queued"
            localDownloadMessages[providerID] = initialMessage
            statusText = initialMessage
            await pollModelDownload(providerID: providerID)
            if let finalStatus = modelDownloadStatus, finalStatus.providerID == providerID {
                if finalStatus.state == "completed" {
                    localDownloadProgress[providerID] = 1.0
                } else {
                    localDownloadProgress.removeValue(forKey: providerID)
                }
                if let finalMessage = finalStatus.message, !finalMessage.isEmpty {
                    localDownloadMessages[providerID] = finalMessage
                }
            }
        } catch {
            localDownloadProgress.removeValue(forKey: providerID)
            localDownloadMessages[providerID] = "Download failed: \(error.localizedDescription)"
            statusText = "Model download failed: \(error.localizedDescription)"
        }
    }

    func deleteModel(providerID: String) async {
        do {
            let status = try await engineClient.deleteModel(providerID: providerID)
            upsertModelStatus(status)
            modelDownloadStatus = nil
            modelUpdateInfo = nil
            statusText = "\(status.label) deleted"
            await refreshProviderAndModelStatus()
        } catch {
            statusText = "Model delete failed"
        }
    }

    func downloadSelectedDiarizationModel() async {
        let providerID = preferences.conversationDiarizationProvider
        guard conversationDiarizationEnabled else {
            statusText = "Turn on speaker diarization first"
            return
        }

        do {
            let download = try await engineClient.downloadModel(providerID: providerID)
            modelDownloadStatus = download
            statusText = download.message ?? "Diarization model download queued"
            await pollModelDownload(providerID: providerID)
            await refreshProviderAndModelStatus()
        } catch {
            statusText = "Diarization model download failed"
        }
    }

    func downloadSelectedTranslationModel() async {
        let providerID = selectedTranslationModelProviderID()
        if preferences.translationProvider != .translateGemmaMLX {
            preferences.translationProvider = .translateGemmaMLX
            _ = persistPreferences()
        }

        do {
            let download = try await engineClient.downloadModel(providerID: providerID, huggingFaceToken: huggingFaceTokenForRequest())
            modelDownloadStatus = download
            statusText = download.message ?? "Translation model download queued"
            await pollModelDownload(providerID: providerID)
            await refreshProviderAndModelStatus()
        } catch {
            statusText = "Translation model download failed"
        }
    }

    func runCleanupTest() async {
        lastTestResult = "Running..."
        do {
            let result = try await performCleanup(
                rawTranscript: "I am going to the store. No wait, I am going to the house.",
                style: preferences.style,
                appContext: "OmniCadence Test"
            )
            lastTestResult = result.text
            if result.llmApplied {
                statusText = "AI cleanup test passed"
            } else if let reason = result.llmFallbackReason, !reason.isEmpty {
                statusText = "Cleanup passed (AI fallback: \(reason))"
            } else {
                statusText = "Cleanup test passed"
            }
        } catch {
            lastTestResult = error.localizedDescription
            statusText = "Cleanup test failed"
        }
    }

    func runTranslationTest() async {
        translationTestResult = "Translating sample phrase…"
        lastTestResult = "Translating…"
        let readiness = translationReadinessStatus
        if !readiness.isReady {
            translationTestResult = "No translation engine ready. Download Qwen3 MLX in Models or select an AI Agent / API provider in AI."
            lastTestResult = translationTestResult
            statusText = "Translation engine not ready"
            return
        }

        let targetCode = preferences.translationTargetLanguage
        let targetName = InlineTranslationParser.languageInfo(forCode: targetCode)?.name ?? targetCode.uppercased()
        if let translated = await translateTextZeroConfig(
            "Hello, thank you for coming.",
            targetLanguageCode: targetCode,
            targetLanguageName: targetName
        ) {
            translationTestResult = "[\(readiness.engineLabel) → \(targetName)] \(translated)"
            lastTestResult = translated
            statusText = "Translation test passed"
        } else {
            translationTestResult = "Translation failed with \(readiness.engineLabel). Download Qwen3 MLX in Models or check Settings → AI."
            lastTestResult = translationTestResult
            statusText = "Translation test failed"
        }
    }

    func runTranslationLanguageValidation() async {
        translationTestResult = "Validating Quick Bar languages…"
        lastTestResult = "Validating translation languages…"
        let readiness = translationReadinessStatus
        if !readiness.isReady {
            translationTestResult = "No translation engine ready. Download Qwen3 MLX in Models first."
            lastTestResult = translationTestResult
            statusText = "Translation engine not ready"
            return
        }

        let codes = preferences.translationQuickTargetLanguages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        let targets = codes.isEmpty ? [preferences.translationTargetLanguage] : codes
        var passedCount = 0
        var summaries: [String] = []
        for code in targets.prefix(4) {
            let name = InlineTranslationParser.languageInfo(forCode: code)?.name ?? code.uppercased()
            if let result = await translateTextZeroConfig("Hello, thank you for coming.", targetLanguageCode: code, targetLanguageName: name) {
                passedCount += 1
                summaries.append("\(code.uppercased()): \(result)")
            } else {
                summaries.append("\(code.uppercased()): failed")
            }
        }
        translationTestResult = "Validated \(passedCount)/\(targets.prefix(4).count) via \(readiness.engineLabel) — " + summaries.joined(separator: " · ")
        lastTestResult = translationTestResult
        statusText = passedCount == targets.prefix(4).count ? "Language validation passed" : "Language validation found issues"
    }

    func providerInfo(for provider: ASRProviderKind) -> EngineProviderInfo? {
        providerStatuses.first { $0.id == provider.rawValue }
    }

    func diarizationProviderInfo(for providerID: String) -> EngineProviderInfo? {
        diarizationProviderStatuses.first { $0.id == providerID }
    }

    func translationProviderInfo(for provider: TranslationProviderKind) -> TranslationProviderInfo? {
        translationProviderStatuses.first { $0.id == provider.rawValue }
    }

    func modelStatus(for provider: ASRProviderKind) -> EngineModelStatus? {
        modelStatuses.first { $0.providerID == provider.rawValue }
    }

    func modelStatus(forProviderID providerID: String) -> EngineModelStatus? {
        modelStatuses.first { $0.providerID == providerID }
    }

    func modelLabel(forProviderID providerID: String) -> String {
        modelStatus(forProviderID: providerID)?.label
            ?? ASRProviderKind(rawValue: providerID)?.displayName
            ?? SpeechModelRecommendation(providerID: providerID).displayName
    }

    private func upsertModelStatus(_ status: EngineModelStatus) {
        if let index = modelStatuses.firstIndex(where: { $0.providerID == status.providerID }) {
            modelStatuses[index] = status
        } else {
            modelStatuses.append(status)
        }
    }

    func diarizationLabel(for providerID: String) -> String {
        diarizationProviderInfo(for: providerID)?.label
            ?? modelStatus(forProviderID: providerID)?.label
            ?? providerID
    }

    var conversationDiarizationEnabled: Bool {
        DiarizationProviderResolution.isEnabledProviderID(preferences.conversationDiarizationProvider)
    }

    var usesLiveConversationDiarizationStream: Bool {
        DiarizationProviderResolution.usesLiveConversationStream(
            preferred: preferences.conversationDiarizationProvider,
            knownProvider: diarizationProviderInfo(for: preferences.conversationDiarizationProvider)
        )
    }

    var conversationDiarizationPrecision: DiarizationPrecision {
        preferences.conversationDiarizationPrecision
    }

    func effectiveConversationDiarizationProviderID() -> String {
        DiarizationProviderResolution.effectiveProviderID(
            preferred: preferences.conversationDiarizationProvider,
            knownProvider: diarizationProviderInfo(for: preferences.conversationDiarizationProvider)
        )
    }

    var selectedDiarizationProviderIssue: ProviderRecoveryIssue? {
        let providerID = preferences.conversationDiarizationProvider
        guard conversationDiarizationEnabled else {
            return nil
        }

        if let info = diarizationProviderInfo(for: providerID), !info.available {
            return ProviderRecoveryIssue(
                title: "\(info.label) unavailable",
                detail: info.reason ?? "The selected diarization provider is unavailable."
            )
        }

        if let status = modelStatus(forProviderID: providerID), !status.installed, !status.missingFiles.isEmpty {
            return ProviderRecoveryIssue(
                title: "\(status.label) model missing",
                detail: "Missing files: \(status.missingFiles.joined(separator: ", "))"
            )
        }

        return nil
    }

    var selectedProviderIssue: ProviderRecoveryIssue? {
        providerIssue(for: preferences.asrProvider)
    }

    var selectedProviderRuntimeInstallAvailable: Bool {
        providerRuntimeInstallAvailable(for: preferences.asrProvider)
    }

    func providerRuntimeInstallAvailable(for provider: ASRProviderKind) -> Bool {
        guard provider == .canaryQwen25B,
              modelStatus(for: provider)?.installed == true,
              let info = providerInfo(for: provider),
              !info.available else {
            return false
        }
        return (info.reason ?? "").localizedCaseInsensitiveContains("runtime")
    }

    func providerIssue(for provider: ASRProviderKind) -> ProviderRecoveryIssue? {
        guard provider.isEngineBacked else {
            return nil
        }
        if let info = providerInfo(for: provider), !info.available {
            return ProviderRecoveryIssue(
                title: "\(info.label) unavailable",
                detail: info.reason ?? "The selected speech model is not available."
            )
        }

        if let status = modelStatus(for: provider), !status.installed, !status.missingFiles.isEmpty {
            return ProviderRecoveryIssue(
                title: "\(status.label) model missing",
                detail: "Missing files: \(status.missingFiles.joined(separator: ", "))"
            )
        }

        return nil
    }

    func transcriptionFailureMessage(for error: Error) -> String {
        if let issue = selectedProviderIssue {
            return "\(issue.title): \(issue.detail)"
        }

        if case let EngineClient.EngineError.badStatus(statusCode, detail) = error {
            let reason = detail?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !reason.isEmpty {
                return "Engine returned \(statusCode): \(reason)"
            }
            return "Engine returned \(statusCode)"
        }

        return error.localizedDescription
    }

    func label(for provider: ASRProviderKind) -> String {
        providerInfo(for: provider)?.label ?? provider.displayName
    }

    func microphoneLabel(for microphoneID: String?) -> String {
        guard let microphoneID else {
            return "System Default"
        }

        return microphoneDevices.first { $0.id == microphoneID }?.displayName ?? "Missing: \(microphoneID)"
    }

    private func pollModelDownload(provider: ASRProviderKind) async {
        await pollModelDownload(providerID: provider.rawValue)
    }

    private func pollModelDownload(providerID: String) async {
        for _ in 0..<300 {
            do {
                let current = try await engineClient.modelDownloadStatus(providerID: providerID)
                modelDownloadStatus = current
                statusText = current.message ?? "Model \(current.state)"
                if current.state == "completed" || current.state == "failed" {
                    // Provider availability depends on the model files being present, so
                    // refresh providers too — otherwise the pre-download "unavailable"
                    // stays cached and the card reads "Runtime missing".
                    await refreshProviderAndModelStatus()
                    return
                }
            } catch {
                statusText = "Model download status failed"
                return
            }

            try? await Task.sleep(for: .seconds(2))
        }
    }

    @discardableResult
    func persistPreferences() -> Bool {
        // Keep LLM secrets in the Keychain, never in the plaintext preferences plist.
        // Only perform Keychain IPC writes when the secret fingerprint actually changed
        // (avoids 20+ synchronous SecItem calls on every unrelated toggle click).
        let fingerprint = secretFingerprint(for: preferences)
        let keychainOK: Bool
        if lastSyncedSecretFingerprint == fingerprint {
            keychainOK = true
        } else {
            keychainOK = syncLLMSecretsToKeychain(preferences)
            if keychainOK {
                lastSyncedSecretFingerprint = fingerprint
            }
        }
        let toSave = keychainOK ? strippingLLMSecrets(preferences) : preferences
        do {
            try preferencesStore.save(toSave)
            return true
        } catch {
            statusText = "Preferences save failed"
            return false
        }
    }

    private func secretFingerprint(for prefs: OmniVoicePreferences) -> String {
        var parts: [String] = [prefs.openAICompatibleAPIKey]
        parts.reserveCapacity(prefs.textLLMProviders.count * 3 + 1)
        for provider in prefs.textLLMProviders {
            parts.append("\(provider.provider.rawValue)|\(provider.apiKey)|\(provider.oauthAccessToken)|\(provider.oauthRefreshToken)")
        }
        return parts.joined(separator: "\u{001F}")
    }

    // MARK: - Entitlement gate

    func isEntitled(to feature: PremiumFeature) -> Bool {
        entitlement.isEntitled(to: feature)
    }

    func presentPaywall(for feature: PremiumFeature) {
        onPresentPaywall?(feature)
    }

    /// Refresh the entitlement answer from the provider (Worker in production, stub in dev).
    func refreshEntitlement() async {
        await entitlement.refresh()
    }

    private func makeEntitlementService() -> EntitlementService {
        let cached = preferences.entitlementSnapshotData.flatMap {
            try? JSONDecoder().decode(EntitlementSnapshot.self, from: $0)
        }
        // Use the real Worker once it's provisioned; until `WorkerConfig.baseURL` is set the
        // stub grants a trial so premium features stay usable in dev.
        let provider: EntitlementProviding = WorkerConfig.baseURL.map {
            WorkerEntitlementProvider(baseURL: $0)
        } ?? StubEntitlementProvider.trialing()
        return EntitlementService(
            provider: provider,
            cached: cached,
            persist: { [weak self] snapshot in self?.persistEntitlementSnapshot(snapshot) }
        )
    }

    private func persistEntitlementSnapshot(_ snapshot: EntitlementSnapshot) {
        preferences.entitlementSnapshotData = try? JSONEncoder().encode(snapshot)
        _ = persistPreferences()
    }

    /// Loads LLM secrets from the Keychain into in-memory preferences, migrating any
    /// plaintext secrets still present in the loaded plist into the Keychain (and then
    /// stripping them from disk). Call once at startup, before any AI request.
    func hydrateAndMigrateLLMSecrets() {
        var migrated = false
        for index in preferences.textLLMProviders.indices {
            let providerID = preferences.textLLMProviders[index].provider.rawValue
            migrateSecret(&preferences.textLLMProviders[index].apiKey, provider: providerID, field: .apiKey, migrated: &migrated)
            migrateSecret(&preferences.textLLMProviders[index].oauthAccessToken, provider: providerID, field: .oauthAccessToken, migrated: &migrated)
            migrateSecret(&preferences.textLLMProviders[index].oauthRefreshToken, provider: providerID, field: .oauthRefreshToken, migrated: &migrated)
        }
        migrateSecret(&preferences.openAICompatibleAPIKey, provider: Self.legacyOpenAIProviderID, field: .apiKey, migrated: &migrated)
        if let storedDeepgram = llmSecretStore.value(provider: Self.deepgramSecretProviderID, field: .apiKey), !storedDeepgram.isEmpty {
            deepgramAPIKey = storedDeepgram
        }
        if let storedEmber = llmSecretStore.value(provider: Self.emberSecretProviderID, field: .apiKey), !storedEmber.isEmpty {
            emberAPIToken = storedEmber
        }
        let cooldownMinutes = preferences.idleMLXAutoUnloadMinutes
        Task {
            await MLXLocalCleanupService.shared.setIdleAutoUnload(minutes: cooldownMinutes)
        }
        if migrated {
            _ = persistPreferences()
        } else {
            lastSyncedSecretFingerprint = secretFingerprint(for: preferences)
        }
    }

    private func migrateSecret(_ value: inout String, provider: String, field: LLMSecretStore.Field, migrated: inout Bool) {
        if let stored = llmSecretStore.value(provider: provider, field: field), !stored.isEmpty {
            value = stored   // Keychain is the source of truth
        } else if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = llmSecretStore.setValue(value, provider: provider, field: field)   // migrate plaintext → Keychain
            migrated = true
        }
    }

    private func syncLLMSecretsToKeychain(_ prefs: OmniVoicePreferences) -> Bool {
        var ok = true
        for provider in prefs.textLLMProviders {
            let providerID = provider.provider.rawValue
            ok = llmSecretStore.setValue(provider.apiKey, provider: providerID, field: .apiKey) && ok
            ok = llmSecretStore.setValue(provider.oauthAccessToken, provider: providerID, field: .oauthAccessToken) && ok
            ok = llmSecretStore.setValue(provider.oauthRefreshToken, provider: providerID, field: .oauthRefreshToken) && ok
        }
        ok = llmSecretStore.setValue(prefs.openAICompatibleAPIKey, provider: Self.legacyOpenAIProviderID, field: .apiKey) && ok
        return ok
    }

    private func strippingLLMSecrets(_ prefs: OmniVoicePreferences) -> OmniVoicePreferences {
        var copy = prefs
        for index in copy.textLLMProviders.indices {
            copy.textLLMProviders[index].apiKey = ""
            copy.textLLMProviders[index].oauthAccessToken = ""
            copy.textLLMProviders[index].oauthRefreshToken = ""
        }
        copy.openAICompatibleAPIKey = ""
        return copy
    }

    /// Best-effort engine stop that logs failures instead of swallowing them, so an
    /// orphaned server-side conversation session is at least diagnosable.
    private func bestEffortStopConversation(_ sessionID: String) async {
        do {
            _ = try await engineClient.stopConversation(sessionID: sessionID)
        } catch {
            Self.logger.error("stopConversation failed for \(sessionID, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    private func notifyThemeChanged() {
        onThemeChanged?(activeTheme, preferences.appearanceMode)
    }

    private func normalizedLanguageCode(_ language: String, fallback: String) -> String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? fallback : trimmed
    }

    private func quickTranslationTargetLanguagesForCurrentModel() -> [String] {
        let supportedCodes = Set(translationTargetLanguageOptions.map(\.code))
        let supportedQuickTargets = preferences.normalizedTranslationQuickTargetLanguages()
            .filter { supportedCodes.contains($0) }

        if !supportedQuickTargets.isEmpty {
            return supportedQuickTargets
        }

        return Array(translationTargetLanguageOptions.map(\.code).prefix(OmniVoicePreferences.translationQuickTargetLanguageSlotCount))
    }

    private func reconcileTranslationLanguages(with capabilities: TranslationCapabilities) {
        var changed = false

        if capabilities.sourceLanguageLocked,
           let source = capabilities.sourceLanguages.first(where: \.isDefault) ?? capabilities.sourceLanguages.first,
           preferences.translationSourceLanguage != source.code {
            preferences.translationSourceLanguage = source.code
            changed = true
        }

        let targetCodes = Set(capabilities.targetLanguages.map(\.code))
        if !targetCodes.contains(preferences.translationTargetLanguage),
           let target = capabilities.targetLanguages.first(where: { $0.code == "es" })
            ?? capabilities.targetLanguages.first(where: \.isDefault)
            ?? capabilities.targetLanguages.first {
            preferences.translationTargetLanguage = target.code
            changed = true
        }

        let reconciledQuickTargets = reconciledQuickTranslationTargets(
            preferences.translationQuickTargetLanguages,
            supportedTargets: capabilities.targetLanguages
        )
        if preferences.translationQuickTargetLanguages != reconciledQuickTargets {
            preferences.translationQuickTargetLanguages = reconciledQuickTargets
            changed = true
        }

        if changed {
            _ = persistPreferences()
        }
    }

    private func reconciledQuickTranslationTargets(
        _ languages: [String],
        supportedTargets: [TranslationLanguageOption]
    ) -> [String] {
        let supportedCodes = Set(supportedTargets.map(\.code))
        guard !supportedCodes.isEmpty else {
            return OmniVoicePreferences.normalizedTranslationQuickTargetLanguages(languages)
        }

        var reconciled = OmniVoicePreferences.normalizedTranslationQuickTargetLanguages(languages)
            .filter { supportedCodes.contains($0) }

        for language in OmniVoicePreferences.defaultTranslationQuickTargetLanguages where supportedCodes.contains(language) && !reconciled.contains(language) {
            reconciled.append(language)
            if reconciled.count == OmniVoicePreferences.translationQuickTargetLanguageSlotCount {
                return reconciled
            }
        }

        for language in supportedTargets.map(\.code) where !reconciled.contains(language) {
            reconciled.append(language)
            if reconciled.count == OmniVoicePreferences.translationQuickTargetLanguageSlotCount {
                return reconciled
            }
        }

        return reconciled.isEmpty ? OmniVoicePreferences.defaultTranslationQuickTargetLanguages : reconciled
    }

    private func translationValidationSummary(_ report: TranslationValidationResponse) -> String {
        let header = "Validated \(report.tested) languages: \(report.passed) pass, \(report.review) review, \(report.failed) fail."
        let context = "Provider: \(report.provider.displayName) • Source: \(report.sourceLanguage) • Capabilities: \(report.capabilitySource)"
        let failures = report.items.filter { $0.status == "fail" }
        let reviews = report.items.filter { $0.status == "review" }
        let categoryLines = translationValidationCategoryLines(report.items)
        let failureLines = failures
            .prefix(30)
            .map(translationValidationIssueLine)
        let reviewLines = reviews
            .prefix(20)
            .map(translationValidationIssueLine)

        var lines = [header, context]
        if !categoryLines.isEmpty {
            lines.append("Buckets: \(categoryLines.joined(separator: ", "))")
        }

        if !failureLines.isEmpty {
            lines.append("")
            lines.append("Failures")
            lines.append(contentsOf: failureLines)
            if failures.count > failureLines.count {
                lines.append("... \(failures.count - failureLines.count) more failures")
            }
        }

        if !reviewLines.isEmpty {
            lines.append("")
            lines.append("Needs review")
            lines.append(contentsOf: reviewLines)
            if reviews.count > reviewLines.count {
                lines.append("... \(reviews.count - reviewLines.count) more review items")
            }
        }

        return lines.joined(separator: "\n")
    }

    private func translationValidationCategoryLines(_ items: [TranslationValidationItem]) -> [String] {
        let grouped = Dictionary(grouping: items.filter { $0.status != "pass" }) { item in
            item.failureCategory?.nilIfEmpty ?? item.status
        }
        return grouped
            .map { key, value in "\(key): \(value.count)" }
            .sorted()
    }

    private func translationValidationIssueLine(_ item: TranslationValidationItem) -> String {
        let note = item.notes.first ?? "Review output manually."
        let expected = item.expectedScripts.isEmpty ? "any script" : item.expectedScripts.joined(separator: "/")
        let dominant = item.dominantScript?.nilIfEmpty ?? "none"
        let ratio = item.expectedScriptRatio.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a"
        let preview = translationValidationPreview(for: item)
        return "\(item.status.uppercased()) \(item.code) \(item.name) [expected \(expected), got \(dominant), match \(ratio)]: \(note) Output: \"\(preview)\""
    }

    private func translationValidationPreview(for item: TranslationValidationItem) -> String {
        let preview = item.outputPreview?.nilIfEmpty ?? item.text.nilIfEmpty ?? "<empty>"
        if preview.count <= 96 {
            return preview
        }
        return "\(preview.prefix(95))…"
    }

    private static func omniVoiceLaunchServicesRegistrationCount() async -> Int {
        // Native LaunchServices lookup avoids spawning `lsregister -dump` (which dumps tens of MB
        // and can stall/spike CPU).
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: "com.omnicadence.app").count
    }

    private static func omniVoiceSigningIdentityCount() async -> Int {
        guard let output = await commandOutput("/usr/bin/security", arguments: ["find-identity", "-v", "-p", "codesigning"]) else {
            return 0
        }

        return output
            .split(separator: "\n")
            .filter { $0.contains("\"OmniCadence Local Development\"") }
            .count
    }

    private static func commandOutput(_ executable: String, arguments: [String]) async -> String? {
        await Task.detached {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
            } catch {
                return nil
            }

            // Drain stdout BEFORE waitUntilExit() to prevent POSIX 64 KB pipe buffer deadlocks.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(data: data, encoding: .utf8)
        }.value
    }
}

/// Unified "Mouth" coordinator: prefers 24 kHz on-device LFM3 neural speech when installed,
/// and falls back seamlessly to macOS `AVSpeechSynthesizer` when LFM3 isn't installed or offline.
@MainActor
final class OmniVoiceSpeaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    static let shared = OmniVoiceSpeaker()

    private let speechSynthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var generation: UInt64 = 0
    private var onFinish: (@MainActor () -> Void)?

    private override init() {
        super.init()
        speechSynthesizer.delegate = self
    }

    func stopSpeaking() {
        generation &+= 1
        onFinish = nil
        audioPlayer?.stop()
        audioPlayer = nil
        if speechSynthesizer.isSpeaking {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        DataPathMonitor.shared.recordMouthStopped()
    }

    func playWavData(_ wavData: Data, onFinish: (@MainActor () -> Void)? = nil) {
        stopSpeaking()
        let myGen = generation
        self.onFinish = onFinish
        do {
            let player = try AVAudioPlayer(data: wavData)
            player.delegate = self
            player.prepareToPlay()
            if generation == myGen {
                audioPlayer = player
                DataPathMonitor.shared.recordMouthStarted(engineLabel: "LFM3 24 kHz ONNX", text: "Spoken reply")
                player.play()
            }
        } catch {
            finishCurrent(expectedGen: myGen)
        }
    }

    func speak(
        _ text: String,
        engineClient: EngineClient?,
        preferLfm3: Bool,
        language: String = "en-US",
        voice: String = "female",
        onFinish: (@MainActor () -> Void)? = nil
    ) {
        let cleaned = sanitizeForSpeech(text)
        guard !cleaned.isEmpty else {
            onFinish?()
            return
        }
        stopSpeaking()
        let myGen = generation
        self.onFinish = onFinish

        if preferLfm3, let engineClient {
            Task { @MainActor [weak self] in
                guard let self, self.generation == myGen else { return }
                if let wavData = try? await engineClient.omniTTS(
                    text: String(cleaned.prefix(420)),
                    language: language,
                    voice: voice
                ),
                !wavData.isEmpty,
                self.generation == myGen {
                    do {
                        let player = try AVAudioPlayer(data: wavData)
                        player.delegate = self
                        player.prepareToPlay()
                        self.audioPlayer = player
                        DataPathMonitor.shared.recordMouthStarted(engineLabel: "LFM3 24 kHz ONNX", text: cleaned)
                        player.play()
                        return
                    } catch {
                        self.audioPlayer = nil
                    }
                }
                guard self.generation == myGen else { return }
                DataPathMonitor.shared.recordMouthStarted(engineLabel: "System Voice", text: cleaned)
                self.speakWithSystemVoice(cleaned)
            }
            return
        }

        DataPathMonitor.shared.recordMouthStarted(engineLabel: "System Voice", text: cleaned)
        speakWithSystemVoice(cleaned)
    }

    private func speakWithSystemVoice(_ text: String) {
        let utterance = AVSpeechUtterance(string: String(text.prefix(420)))
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.04
        speechSynthesizer.speak(utterance)
    }

    private func sanitizeForSpeech(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"`([^`]+)`"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\*\*([^*]+)\*\*"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #"\n{2,}"#, with: ". ", options: .regularExpression)
    }

    private func finishCurrent(expectedGen: UInt64) {
        guard generation == expectedGen else { return }
        let callback = onFinish
        onFinish = nil
        audioPlayer = nil
        DataPathMonitor.shared.recordMouthStopped()
        callback?()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.finishCurrent(expectedGen: self.generation)
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.finishCurrent(expectedGen: self.generation)
        }
    }
}
