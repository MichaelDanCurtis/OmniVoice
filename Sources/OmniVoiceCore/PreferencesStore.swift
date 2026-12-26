import Foundation

public struct OmniVoicePreferences: Codable, Equatable, Sendable {
    public static let translationQuickTargetLanguageSlotCount = 4
    public static let maxAdditionalDictationHotkeys = 3
    public static let defaultTranslationQuickTargetLanguages = ["zh", "fr", "en"]

    public var asrProvider: ASRProviderKind
    public var engineBackendMode: EngineBackendMode
    public var style: StyleProfile
    public var llmCleanupEnabled: Bool
    public var llmCleanupBackend: CleanupLLMBackend
    public var llmCleanupLocalModelID: String
    public var llmCleanupAgentID: String
    public var llmCleanupProvider: TextLLMProviderKind?
    public var idleMLXAutoUnloadMinutes: Int
    public var dictionaryEntries: [DictionaryEntry]
    public var autoLearnCorrectionsEnabled: Bool

    /// Back-compat read accessor: enabled manual canonicals, in order. The engine still
    /// receives these; the full entries (incl. learned aliases) go via `dictionaryEntries`.
    public var dictionaryTerms: [String] {
        dictionaryEntries.filter { $0.source == .manual && $0.enabled }.map(\.canonical)
    }
    public var microphoneId: String?
    public var dictationHotkey: HotkeyBinding
    public var additionalDictationHotkeys: [HotkeyBinding]
    public var styleHotkey: HotkeyBinding
    public var hotMenuHotkey: HotkeyBinding
    public var transcriptCacheHotkey: HotkeyBinding
    public var mousePushToTalkEnabled: Bool
    public var mousePushToTalkButton: MouseButtonBinding
    public var transcriptCacheMouseEnabled: Bool
    public var transcriptCacheMouseButton: MouseButtonBinding
    public var hotMenuUpActions: [HotMenuAction]
    public var hotMenuLeftActions: [HotMenuAction]
    public var hotMenuRightActions: [HotMenuAction]
    public var hotMenuDownActions: [HotMenuAction]
    public var themeID: OmniVoiceThemeID
    public var themeLookOverride: ThemeLook?
    public var customAccentColor: ThemeColor
    public var appearanceMode: AppAppearanceMode
    public var waveformMode: WaveformMode
    public var commitAnimationMode: CommitAnimationMode
    public var engineFrameSide: EngineFrameSide
    public var engineFrameHandlePosition: Double
    public var customSpeechModelPath: String
    public var customTranslationModelPath: String
    public var translationProvider: TranslationProviderKind
    public var translationModelProviderID: String
    public var conversationDiarizationProvider: String
    public var conversationDiarizationPrecision: DiarizationPrecision
    public var liveConversationDiarizationEnabled: Bool
    public var liveTranslationEnabled: Bool
    public var translationSourceLanguage: String
    public var translationTargetLanguage: String
    public var translationQuickTargetLanguages: [String]
    public var openAICompatibleBaseURL: String
    public var openAICompatibleModel: String
    public var openAICompatibleAPIKey: String
    public var defaultAIRoute: UnifiedAIRoute
    public var textLLMDefaultProvider: TextLLMProviderKind
    public var textLLMProviders: [TextLLMProviderConfiguration]
    public var customAgents: [AgentConfiguration]
    public var askKeywordBindings: [AskKeywordBinding]
    public var liveDraftInsertionEnabled: Bool
    public var conversationArchiveFolderPath: String
    public var automaticallyArchiveConversations: Bool
    /// How conversation mode captures audio: mic only, or mic + a system-audio
    /// tap (two-track "me vs them" diarization by capture topology).
    public var conversationCaptureMode: ConversationCaptureMode
    public var meetingAutoDetectEnabled: Bool
    public var meetingAutoStartWithoutPrompt: Bool
    public var meetingLiveCopilotEnabled: Bool
    public var meetingCopilotCorner: MeetingCopilotCorner
    public var meetingStealthModeEnabled: Bool
    public var meetingAutoStopOnCallEnd: Bool
    public var commandModeCorner: CommandModeCorner
    public var commandModeMCPCommand: String
    public var voiceSnippets: [VoiceSnippet]
    public var autoTonePerAppEnabled: Bool
    public var voiceEditSelectionEnabled: Bool
    public var clipboardAskContextEnabled: Bool
    public var captionGlassOpacity: Double
    public var showLiveCaptionWords: Bool
    public var serviceMode: ServiceModeConfiguration
    public var emberDelegation: EmberDelegationConfiguration
    public var localStreamPolish: LocalStreamPolishConfiguration
    public var nextGenVoice: NextGenVoiceConfiguration
    public var recordingSoundCuesEnabled: Bool
    public var recordingStartCueEnabled: Bool
    public var recordingStopCueEnabled: Bool
    public var recordingCueSet: RecordingCueSet
    public var recordingCueVolume: Double
    public var muteBackgroundAudioWhileDictating: Bool
    public var firstRunSetupCompleted: Bool
    /// Cached premium-entitlement answer (JSON-encoded ``EntitlementSnapshot``), used by the
    /// offline-grace gate. Not a secret — the auth session token itself lives in the Keychain.
    public var entitlementSnapshotData: Data?

    public var microphoneID: String? {
        get { microphoneId }
        set { microphoneId = newValue }
    }

    public var hotMenuUpAction: HotMenuAction {
        get { hotMenuAction(for: .up) }
        set { setHotMenuActions([newValue], for: .up) }
    }

    public var hotMenuLeftAction: HotMenuAction {
        get { hotMenuAction(for: .left) }
        set { setHotMenuActions([newValue], for: .left) }
    }

    public var hotMenuRightAction: HotMenuAction {
        get { hotMenuAction(for: .right) }
        set { setHotMenuActions([newValue], for: .right) }
    }

    public var hotMenuDownAction: HotMenuAction {
        get { hotMenuAction(for: .down) }
        set { setHotMenuActions([newValue], for: .down) }
    }

    public var recordingCueTiming: RecordingCueTiming {
        get {
            switch (recordingStartCueEnabled, recordingStopCueEnabled) {
            case (true, false):
                return .start
            case (false, true):
                return .stop
            default:
                return .both
            }
        }
        set {
            switch newValue {
            case .start:
                recordingStartCueEnabled = true
                recordingStopCueEnabled = false
            case .stop:
                recordingStartCueEnabled = false
                recordingStopCueEnabled = true
            case .both:
                recordingStartCueEnabled = true
                recordingStopCueEnabled = true
            }
        }
    }

    public static let defaultAskKeywordBindings: [AskKeywordBinding] = [
        AskKeywordBinding(id: "seed-ai", keyword: "ai",
            target: AskTarget(kind: .textLLM, id: TextLLMProviderKind.custom.rawValue)),
        AskKeywordBinding(id: "seed-claude", keyword: "claude",
            target: AskTarget(kind: .agent, id: "claude")),
        AskKeywordBinding(id: "seed-gemini", keyword: "gemini",
            target: AskTarget(kind: .agent, id: "gemini")),
    ]

    public static let defaults = OmniVoicePreferences(
        asrProvider: .parakeetTDTMLX,
        engineBackendMode: .auto,
        style: .neutral,
        dictionaryEntries: [],
        microphoneID: nil,
        dictationHotkey: .defaultDictation,
        additionalDictationHotkeys: [],
        styleHotkey: .defaultStyle,
        hotMenuHotkey: .defaultHotMenu,
        transcriptCacheHotkey: .defaultTranscriptCache,
        mousePushToTalkEnabled: false,
        mousePushToTalkButton: .defaultPushToTalk,
        transcriptCacheMouseEnabled: false,
        transcriptCacheMouseButton: .defaultTranscriptCache,
        hotMenuUpActions: HotMenuAction.defaultActions(for: .up),
        hotMenuLeftActions: HotMenuAction.defaultActions(for: .left),
        hotMenuRightActions: HotMenuAction.defaultActions(for: .right),
        hotMenuDownActions: HotMenuAction.defaultActions(for: .down),
        themeID: .omniSignal,
        themeLookOverride: nil,
        customAccentColor: ThemeColor(hex: "#38BDF8"),
        appearanceMode: .system,
        waveformMode: .bars,
        commitAnimationMode: .magicPoof,
        engineFrameSide: .right,
        engineFrameHandlePosition: 0.5,
        customSpeechModelPath: "",
        customTranslationModelPath: "",
        translationProvider: .translateGemmaMLX,
        translationModelProviderID: TranslationModelRecommendation.defaultProviderID,
        conversationDiarizationProvider: "none",
        conversationDiarizationPrecision: .fp16,
        liveConversationDiarizationEnabled: false,
        liveTranslationEnabled: false,
        translationSourceLanguage: "en",
        translationTargetLanguage: "es",
        translationQuickTargetLanguages: defaultTranslationQuickTargetLanguages,
        openAICompatibleBaseURL: "",
        openAICompatibleModel: "",
        openAICompatibleAPIKey: "",
        defaultAIRoute: .auto,
        textLLMDefaultProvider: .custom,
        textLLMProviders: TextLLMProviderConfiguration.defaults,
        customAgents: [],
        askKeywordBindings: OmniVoicePreferences.defaultAskKeywordBindings,
        liveDraftInsertionEnabled: false,
        conversationArchiveFolderPath: ConversationArchive.defaultRootURL().path,
        automaticallyArchiveConversations: true,
        recordingSoundCuesEnabled: true,
        recordingStartCueEnabled: true,
        recordingStopCueEnabled: true,
        recordingCueSet: .glassTap,
        recordingCueVolume: 0.28,
        muteBackgroundAudioWhileDictating: false,
        firstRunSetupCompleted: false
    )

    public init(
        asrProvider: ASRProviderKind,
        engineBackendMode: EngineBackendMode = .auto,
        style: StyleProfile,
        dictionaryEntries: [DictionaryEntry],
        autoLearnCorrectionsEnabled: Bool = true,
        llmCleanupEnabled: Bool = false,
        llmCleanupBackend: CleanupLLMBackend = .aiConfiguration,
        llmCleanupLocalModelID: String = CleanupModelRecommendation.defaultProviderID,
        llmCleanupAgentID: String = "antigravity",
        llmCleanupProvider: TextLLMProviderKind? = nil,
        idleMLXAutoUnloadMinutes: Int = 15,
        microphoneID: String? = nil,
        dictationHotkey: HotkeyBinding = .defaultDictation,
        additionalDictationHotkeys: [HotkeyBinding] = [],
        styleHotkey: HotkeyBinding = .defaultStyle,
        hotMenuHotkey: HotkeyBinding = .defaultHotMenu,
        transcriptCacheHotkey: HotkeyBinding = .defaultTranscriptCache,
        mousePushToTalkEnabled: Bool = false,
        mousePushToTalkButton: MouseButtonBinding = .defaultPushToTalk,
        transcriptCacheMouseEnabled: Bool = false,
        transcriptCacheMouseButton: MouseButtonBinding = .defaultTranscriptCache,
        hotMenuUpAction: HotMenuAction? = nil,
        hotMenuLeftAction: HotMenuAction? = nil,
        hotMenuRightAction: HotMenuAction? = nil,
        hotMenuDownAction: HotMenuAction? = nil,
        hotMenuUpActions: [HotMenuAction]? = nil,
        hotMenuLeftActions: [HotMenuAction]? = nil,
        hotMenuRightActions: [HotMenuAction]? = nil,
        hotMenuDownActions: [HotMenuAction]? = nil,
        themeID: OmniVoiceThemeID = .omniSignal,
        themeLookOverride: ThemeLook? = nil,
        customAccentColor: ThemeColor = ThemeColor(hex: "#38BDF8"),
        appearanceMode: AppAppearanceMode = .system,
        waveformMode: WaveformMode = .bars,
        commitAnimationMode: CommitAnimationMode = .magicPoof,
        engineFrameSide: EngineFrameSide = .right,
        engineFrameHandlePosition: Double = 0.5,
        customSpeechModelPath: String = "",
        customTranslationModelPath: String = "",
        translationProvider: TranslationProviderKind = .translateGemmaMLX,
        translationModelProviderID: String = TranslationModelRecommendation.defaultProviderID,
        conversationDiarizationProvider: String = "none",
        conversationDiarizationPrecision: DiarizationPrecision? = nil,
        liveConversationDiarizationEnabled: Bool = false,
        liveTranslationEnabled: Bool = false,
        translationSourceLanguage: String = "en",
        translationTargetLanguage: String = "es",
        translationQuickTargetLanguages: [String] = OmniVoicePreferences.defaultTranslationQuickTargetLanguages,
        openAICompatibleBaseURL: String = "",
        openAICompatibleModel: String = "",
        openAICompatibleAPIKey: String = "",
        defaultAIRoute: UnifiedAIRoute = .auto,
        textLLMDefaultProvider: TextLLMProviderKind = .custom,
        textLLMProviders: [TextLLMProviderConfiguration]? = nil,
        customAgents: [AgentConfiguration] = [],
        askKeywordBindings: [AskKeywordBinding] = OmniVoicePreferences.defaultAskKeywordBindings,
        liveDraftInsertionEnabled: Bool = false,
        conversationArchiveFolderPath: String = ConversationArchive.defaultRootURL().path,
        automaticallyArchiveConversations: Bool = true,
        conversationCaptureMode: ConversationCaptureMode = .microphoneOnly,
        meetingAutoDetectEnabled: Bool = true,
        meetingAutoStartWithoutPrompt: Bool = false,
        meetingLiveCopilotEnabled: Bool = true,
        meetingCopilotCorner: MeetingCopilotCorner = .topRight,
        meetingStealthModeEnabled: Bool = true,
        meetingAutoStopOnCallEnd: Bool = true,
        commandModeCorner: CommandModeCorner = .bottomLeft,
        commandModeMCPCommand: String = "cua-driver",
        voiceSnippets: [VoiceSnippet] = VoiceSnippet.defaultSnippets,
        autoTonePerAppEnabled: Bool = true,
        voiceEditSelectionEnabled: Bool = true,
        clipboardAskContextEnabled: Bool = true,
        captionGlassOpacity: Double = 0.05,
        showLiveCaptionWords: Bool = true,
        serviceMode: ServiceModeConfiguration = .defaults,
        emberDelegation: EmberDelegationConfiguration = .defaults,
        localStreamPolish: LocalStreamPolishConfiguration = .defaults,
        nextGenVoice: NextGenVoiceConfiguration = .defaults,
        recordingSoundCuesEnabled: Bool = true,
        recordingStartCueEnabled: Bool = true,
        recordingStopCueEnabled: Bool = true,
        recordingCueSet: RecordingCueSet = .glassTap,
        recordingCueVolume: Double = 0.28,
        muteBackgroundAudioWhileDictating: Bool = false,
        firstRunSetupCompleted: Bool = false,
        entitlementSnapshotData: Data? = nil
    ) {
        self.asrProvider = asrProvider.normalizedForUserSelection
        self.engineBackendMode = engineBackendMode
        self.style = style
        self.llmCleanupEnabled = llmCleanupEnabled
        self.llmCleanupBackend = llmCleanupBackend
        let trimmedCleanupModel = llmCleanupLocalModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.llmCleanupLocalModelID = trimmedCleanupModel.isEmpty
            ? CleanupModelRecommendation.defaultProviderID
            : trimmedCleanupModel
        let trimmedAgentID = llmCleanupAgentID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.llmCleanupAgentID = trimmedAgentID.isEmpty ? "antigravity" : trimmedAgentID
        self.llmCleanupProvider = llmCleanupProvider
        self.idleMLXAutoUnloadMinutes = max(0, min(idleMLXAutoUnloadMinutes, 240))
        self.dictionaryEntries = dictionaryEntries
        self.autoLearnCorrectionsEnabled = autoLearnCorrectionsEnabled
        self.microphoneId = microphoneID
        self.dictationHotkey = dictationHotkey
        self.additionalDictationHotkeys = Self.normalizedAdditionalDictationHotkeys(
            additionalDictationHotkeys,
            primary: dictationHotkey
        )
        self.styleHotkey = styleHotkey
        self.hotMenuHotkey = hotMenuHotkey
        self.transcriptCacheHotkey = transcriptCacheHotkey
        self.mousePushToTalkEnabled = mousePushToTalkEnabled
        self.mousePushToTalkButton = mousePushToTalkButton
        self.transcriptCacheMouseEnabled = transcriptCacheMouseEnabled
        self.transcriptCacheMouseButton = transcriptCacheMouseButton
        self.hotMenuUpActions = Self.resolvedHotMenuActions(
            actions: hotMenuUpActions,
            legacyAction: hotMenuUpAction,
            direction: .up
        )
        self.hotMenuLeftActions = Self.resolvedHotMenuActions(
            actions: hotMenuLeftActions,
            legacyAction: hotMenuLeftAction,
            direction: .left
        )
        self.hotMenuRightActions = Self.resolvedHotMenuActions(
            actions: hotMenuRightActions,
            legacyAction: hotMenuRightAction,
            direction: .right
        )
        self.hotMenuDownActions = Self.resolvedHotMenuActions(
            actions: hotMenuDownActions,
            legacyAction: hotMenuDownAction,
            direction: .down
        )
        self.themeID = themeID
        self.themeLookOverride = themeLookOverride
        self.customAccentColor = customAccentColor
        self.appearanceMode = appearanceMode
        self.waveformMode = waveformMode
        self.commitAnimationMode = commitAnimationMode
        self.engineFrameSide = engineFrameSide
        self.engineFrameHandlePosition = Self.clampedHandlePosition(engineFrameHandlePosition)
        self.customSpeechModelPath = customSpeechModelPath
        self.customTranslationModelPath = customTranslationModelPath
        self.translationProvider = translationProvider
        self.translationModelProviderID = translationModelProviderID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? TranslationModelRecommendation.defaultProviderID
            : translationModelProviderID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.conversationDiarizationProvider = conversationDiarizationProvider
        self.conversationDiarizationPrecision = conversationDiarizationPrecision
            ?? DiarizationPrecision(providerID: conversationDiarizationProvider)
        self.liveConversationDiarizationEnabled = liveConversationDiarizationEnabled
        self.liveTranslationEnabled = liveTranslationEnabled
        self.translationSourceLanguage = translationSourceLanguage
        self.translationTargetLanguage = translationTargetLanguage
        self.translationQuickTargetLanguages = Self.normalizedTranslationQuickTargetLanguages(translationQuickTargetLanguages)
        self.openAICompatibleBaseURL = openAICompatibleBaseURL
        self.openAICompatibleModel = openAICompatibleModel
        self.openAICompatibleAPIKey = openAICompatibleAPIKey
        self.defaultAIRoute = defaultAIRoute
        self.textLLMDefaultProvider = textLLMDefaultProvider
        self.textLLMProviders = (textLLMProviders ?? []).normalizedTextLLMConfigurations(
            legacyBaseURL: openAICompatibleBaseURL,
            legacyModel: openAICompatibleModel,
            legacyAPIKey: openAICompatibleAPIKey
        )
        self.customAgents = customAgents
        self.askKeywordBindings = askKeywordBindings
        self.liveDraftInsertionEnabled = liveDraftInsertionEnabled
        self.conversationArchiveFolderPath = conversationArchiveFolderPath
        self.automaticallyArchiveConversations = automaticallyArchiveConversations
        self.conversationCaptureMode = conversationCaptureMode
        self.meetingAutoDetectEnabled = meetingAutoDetectEnabled
        self.meetingAutoStartWithoutPrompt = meetingAutoStartWithoutPrompt
        self.meetingLiveCopilotEnabled = meetingLiveCopilotEnabled
        self.meetingCopilotCorner = meetingCopilotCorner
        self.meetingStealthModeEnabled = meetingStealthModeEnabled
        self.meetingAutoStopOnCallEnd = meetingAutoStopOnCallEnd
        self.commandModeCorner = commandModeCorner
        self.commandModeMCPCommand = commandModeMCPCommand
        self.voiceSnippets = voiceSnippets
        self.autoTonePerAppEnabled = autoTonePerAppEnabled
        self.voiceEditSelectionEnabled = voiceEditSelectionEnabled
        self.clipboardAskContextEnabled = clipboardAskContextEnabled
        self.captionGlassOpacity = min(max(captionGlassOpacity, 0), 1)
        self.showLiveCaptionWords = showLiveCaptionWords
        self.serviceMode = serviceMode
        self.emberDelegation = emberDelegation
        self.localStreamPolish = localStreamPolish
        self.nextGenVoice = nextGenVoice
        self.recordingSoundCuesEnabled = recordingSoundCuesEnabled
        self.recordingStartCueEnabled = recordingStartCueEnabled
        self.recordingStopCueEnabled = recordingStopCueEnabled
        self.recordingCueSet = recordingCueSet
        self.recordingCueVolume = Self.clampedRecordingCueVolume(recordingCueVolume)
        self.muteBackgroundAudioWhileDictating = muteBackgroundAudioWhileDictating
        self.firstRunSetupCompleted = firstRunSetupCompleted
        self.entitlementSnapshotData = entitlementSnapshotData
        self.normalizeRecordingCueTiming()
        self.migrateLegacyHotMenuDefaultsIfNeeded()
    }

    public init(from decoder: Decoder) throws {
        do {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let acronymContainer = try decoder.container(keyedBy: AcronymCodingKeys.self)
            let legacyHotMenuContainer = try decoder.container(keyedBy: LegacyHotMenuCodingKeys.self)
            let legacyDictionaryContainer = try decoder.container(keyedBy: LegacyDictionaryCodingKeys.self)
            try self.init(
                snakeCaseContainer: container,
                acronymContainer: acronymContainer,
                legacyHotMenuContainer: legacyHotMenuContainer,
                dictionaryEntries: try Self.decodeDictionaryEntries(entries: container, legacy: legacyDictionaryContainer)
            )
        } catch DecodingError.keyNotFound {
            let container = try decoder.container(keyedBy: ConvertedCodingKeys.self)
            let legacyHotMenuContainer = try decoder.container(keyedBy: LegacyConvertedHotMenuCodingKeys.self)
            try self.init(
                convertedContainer: container,
                legacyHotMenuContainer: legacyHotMenuContainer,
                dictionaryEntries: try Self.decodeDictionaryEntries(converted: container)
            )
        }
    }

    private static func inferredDefaultAIRoute(from bindings: [AskKeywordBinding]) -> UnifiedAIRoute {
        if let aiBinding = bindings.first(where: {
            $0.keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "ai"
        }), aiBinding.target.kind == .agent {
            return .agent(agentID: aiBinding.target.id)
        }
        return .auto
    }

    private init(
        snakeCaseContainer container: KeyedDecodingContainer<CodingKeys>,
        acronymContainer: KeyedDecodingContainer<AcronymCodingKeys>,
        legacyHotMenuContainer: KeyedDecodingContainer<LegacyHotMenuCodingKeys>,
        dictionaryEntries: [DictionaryEntry]
    ) throws {
        let decodedBindings = try container.decodeIfPresent([AskKeywordBinding].self, forKey: .askKeywordBindings)
            ?? OmniVoicePreferences.defaultAskKeywordBindings
        let decodedDefaultAIRoute = try container.decodeIfPresent(UnifiedAIRoute.self, forKey: .defaultAIRoute)
            ?? Self.inferredDefaultAIRoute(from: decodedBindings)
        self.init(
            asrProvider: try container.decode(ASRProviderKind.self, forKey: .asrProvider),
            engineBackendMode: try container.decodeIfPresent(EngineBackendMode.self, forKey: .engineBackendMode) ?? .auto,
            style: try container.decode(StyleProfile.self, forKey: .style),
            dictionaryEntries: dictionaryEntries,
            autoLearnCorrectionsEnabled: try container.decodeIfPresent(Bool.self, forKey: .autoLearnCorrectionsEnabled) ?? true,
            llmCleanupEnabled: try container.decodeIfPresent(Bool.self, forKey: .llmCleanupEnabled) ?? false,
            llmCleanupBackend: try container.decodeIfPresent(CleanupLLMBackend.self, forKey: .llmCleanupBackend) ?? .aiConfiguration,
            llmCleanupLocalModelID: try container.decodeIfPresent(String.self, forKey: .llmCleanupLocalModelID)
                ?? CleanupModelRecommendation.defaultProviderID,
            llmCleanupAgentID: try container.decodeIfPresent(String.self, forKey: .llmCleanupAgentID) ?? "antigravity",
            llmCleanupProvider: try container.decodeIfPresent(TextLLMProviderKind.self, forKey: .llmCleanupProvider),
            idleMLXAutoUnloadMinutes: try container.decodeIfPresent(Int.self, forKey: .idleMLXAutoUnloadMinutes) ?? 15,
            microphoneID: try container.decodeIfPresent(String.self, forKey: .microphoneId),
            dictationHotkey: try container.decode(HotkeyBinding.self, forKey: .dictationHotkey),
            additionalDictationHotkeys: try container.decodeIfPresent(
                [HotkeyBinding].self,
                forKey: .additionalDictationHotkeys
            ) ?? [],
            styleHotkey: try container.decode(HotkeyBinding.self, forKey: .styleHotkey),
            hotMenuHotkey: try container.decodeIfPresent(HotkeyBinding.self, forKey: .hotMenuHotkey) ?? .defaultHotMenu,
            transcriptCacheHotkey: try container.decodeIfPresent(HotkeyBinding.self, forKey: .transcriptCacheHotkey)
                ?? .defaultTranscriptCache,
            mousePushToTalkEnabled: try container.decodeIfPresent(Bool.self, forKey: .mousePushToTalkEnabled) ?? false,
            mousePushToTalkButton: try container.decodeIfPresent(MouseButtonBinding.self, forKey: .mousePushToTalkButton)
                ?? .defaultPushToTalk,
            transcriptCacheMouseEnabled: try container.decodeIfPresent(Bool.self, forKey: .transcriptCacheMouseEnabled) ?? false,
            transcriptCacheMouseButton: try container.decodeIfPresent(MouseButtonBinding.self, forKey: .transcriptCacheMouseButton)
                ?? .defaultTranscriptCache,
            hotMenuUpAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuUpAction),
            hotMenuLeftAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuLeftAction),
            hotMenuRightAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuRightAction),
            hotMenuDownAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuDownAction),
            hotMenuUpActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuUpActions),
            hotMenuLeftActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuLeftActions),
            hotMenuRightActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuRightActions),
            hotMenuDownActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuDownActions),
            themeID: try container.decodeIfPresent(OmniVoiceThemeID.self, forKey: .themeID) ?? .omniSignal,
            themeLookOverride: try container.decodeIfPresent(ThemeLook.self, forKey: .themeLookOverride),
            customAccentColor: try container.decodeIfPresent(ThemeColor.self, forKey: .customAccentColor) ?? ThemeColor(hex: "#38BDF8"),
            appearanceMode: try container.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system,
            waveformMode: try container.decodeIfPresent(WaveformMode.self, forKey: .waveformMode) ?? .bars,
            commitAnimationMode: try container.decodeIfPresent(CommitAnimationMode.self, forKey: .commitAnimationMode) ?? .magicPoof,
            engineFrameSide: try container.decodeIfPresent(EngineFrameSide.self, forKey: .engineFrameSide) ?? .right,
            engineFrameHandlePosition: try container.decodeIfPresent(Double.self, forKey: .engineFrameHandlePosition) ?? 0.5,
            customSpeechModelPath: try container.decodeIfPresent(String.self, forKey: .customSpeechModelPath) ?? "",
            customTranslationModelPath: try container.decodeIfPresent(String.self, forKey: .customTranslationModelPath) ?? "",
            translationProvider: try container.decodeIfPresent(TranslationProviderKind.self, forKey: .translationProvider) ?? .translateGemmaMLX,
            translationModelProviderID: try container.decodeIfPresent(String.self, forKey: .translationModelProviderID)
                ?? TranslationModelRecommendation.defaultProviderID,
            conversationDiarizationProvider: try container.decodeIfPresent(String.self, forKey: .conversationDiarizationProvider)
                ?? "none",
            conversationDiarizationPrecision: try container.decodeIfPresent(
                DiarizationPrecision.self,
                forKey: .conversationDiarizationPrecision
            ),
            liveConversationDiarizationEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveConversationDiarizationEnabled)
                ?? false,
            liveTranslationEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveTranslationEnabled) ?? false,
            translationSourceLanguage: try container.decodeIfPresent(String.self, forKey: .translationSourceLanguage) ?? "en",
            translationTargetLanguage: try container.decodeIfPresent(String.self, forKey: .translationTargetLanguage) ?? "es",
            translationQuickTargetLanguages: try container.decodeIfPresent([String].self, forKey: .translationQuickTargetLanguages)
                ?? Self.defaultTranslationQuickTargetLanguages,
            openAICompatibleBaseURL: try container.decodeIfPresent(String.self, forKey: .openAICompatibleBaseURL)
                ?? acronymContainer.decodeIfPresent(String.self, forKey: .openAICompatibleBaseURL)
                ?? "",
            openAICompatibleModel: try container.decodeIfPresent(String.self, forKey: .openAICompatibleModel)
                ?? acronymContainer.decodeIfPresent(String.self, forKey: .openAICompatibleModel)
                ?? "",
            openAICompatibleAPIKey: try container.decodeIfPresent(String.self, forKey: .openAICompatibleAPIKey)
                ?? acronymContainer.decodeIfPresent(String.self, forKey: .openAICompatibleAPIKey)
                ?? "",
            defaultAIRoute: decodedDefaultAIRoute,
            textLLMDefaultProvider: try container.decodeIfPresent(TextLLMProviderKind.self, forKey: .textLLMDefaultProvider)
                ?? .custom,
            textLLMProviders: try container.decodeIfPresent([TextLLMProviderConfiguration].self, forKey: .textLLMProviders),
            customAgents: try container.decodeIfPresent([AgentConfiguration].self, forKey: .customAgents) ?? [],
            askKeywordBindings: decodedBindings,
            liveDraftInsertionEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveDraftInsertionEnabled) ?? false,
            conversationArchiveFolderPath: try container.decodeIfPresent(String.self, forKey: .conversationArchiveFolderPath)
                ?? ConversationArchive.defaultRootURL().path,
            automaticallyArchiveConversations: try container.decodeIfPresent(Bool.self, forKey: .automaticallyArchiveConversations)
                ?? true,
            conversationCaptureMode: try container.decodeIfPresent(ConversationCaptureMode.self, forKey: .conversationCaptureMode)
                ?? .microphoneOnly,
            meetingAutoDetectEnabled: try container.decodeIfPresent(Bool.self, forKey: .meetingAutoDetectEnabled) ?? true,
            meetingAutoStartWithoutPrompt: try container.decodeIfPresent(Bool.self, forKey: .meetingAutoStartWithoutPrompt) ?? false,
            meetingLiveCopilotEnabled: try container.decodeIfPresent(Bool.self, forKey: .meetingLiveCopilotEnabled) ?? true,
            meetingCopilotCorner: try container.decodeIfPresent(MeetingCopilotCorner.self, forKey: .meetingCopilotCorner) ?? .topRight,
            meetingStealthModeEnabled: try container.decodeIfPresent(Bool.self, forKey: .meetingStealthModeEnabled) ?? true,
            meetingAutoStopOnCallEnd: try container.decodeIfPresent(Bool.self, forKey: .meetingAutoStopOnCallEnd) ?? true,
            commandModeCorner: try container.decodeIfPresent(CommandModeCorner.self, forKey: .commandModeCorner) ?? .bottomLeft,
            commandModeMCPCommand: try container.decodeIfPresent(String.self, forKey: .commandModeMCPCommand) ?? "cua-driver",
            voiceSnippets: try container.decodeIfPresent([VoiceSnippet].self, forKey: .voiceSnippets) ?? VoiceSnippet.defaultSnippets,
            autoTonePerAppEnabled: try container.decodeIfPresent(Bool.self, forKey: .autoTonePerAppEnabled) ?? true,
            voiceEditSelectionEnabled: try container.decodeIfPresent(Bool.self, forKey: .voiceEditSelectionEnabled) ?? true,
            clipboardAskContextEnabled: try container.decodeIfPresent(Bool.self, forKey: .clipboardAskContextEnabled) ?? true,
            captionGlassOpacity: try container.decodeIfPresent(Double.self, forKey: .captionGlassOpacity) ?? 0.05,
            showLiveCaptionWords: try container.decodeIfPresent(Bool.self, forKey: .showLiveCaptionWords) ?? true,
            serviceMode: try container.decodeIfPresent(ServiceModeConfiguration.self, forKey: .serviceMode) ?? .defaults,
            emberDelegation: try container.decodeIfPresent(EmberDelegationConfiguration.self, forKey: .emberDelegation) ?? .defaults,
            localStreamPolish: try container.decodeIfPresent(LocalStreamPolishConfiguration.self, forKey: .localStreamPolish) ?? .defaults,
            nextGenVoice: try container.decodeIfPresent(NextGenVoiceConfiguration.self, forKey: .nextGenVoice) ?? .defaults,
            recordingSoundCuesEnabled: try container.decodeIfPresent(Bool.self, forKey: .recordingSoundCuesEnabled) ?? true,
            recordingStartCueEnabled: try container.decodeIfPresent(Bool.self, forKey: .recordingStartCueEnabled) ?? true,
            recordingStopCueEnabled: try container.decodeIfPresent(Bool.self, forKey: .recordingStopCueEnabled) ?? true,
            recordingCueSet: try container.decodeIfPresent(RecordingCueSet.self, forKey: .recordingCueSet) ?? .glassTap,
            recordingCueVolume: try container.decodeIfPresent(Double.self, forKey: .recordingCueVolume) ?? 0.28,
            muteBackgroundAudioWhileDictating: try container.decodeIfPresent(Bool.self, forKey: .muteBackgroundAudioWhileDictating) ?? false,
            firstRunSetupCompleted: try container.decodeIfPresent(Bool.self, forKey: .firstRunSetupCompleted) ?? false,
            entitlementSnapshotData: try container.decodeIfPresent(Data.self, forKey: .entitlementSnapshotData)
        )
    }

    private init(
        convertedContainer container: KeyedDecodingContainer<ConvertedCodingKeys>,
        legacyHotMenuContainer: KeyedDecodingContainer<LegacyConvertedHotMenuCodingKeys>,
        dictionaryEntries: [DictionaryEntry]
    ) throws {
        let decodedBindings = try container.decodeIfPresent([AskKeywordBinding].self, forKey: .askKeywordBindings)
            ?? OmniVoicePreferences.defaultAskKeywordBindings
        let decodedDefaultAIRoute = try container.decodeIfPresent(UnifiedAIRoute.self, forKey: .defaultAIRoute)
            ?? Self.inferredDefaultAIRoute(from: decodedBindings)
        self.init(
            asrProvider: try container.decode(ASRProviderKind.self, forKey: .asrProvider),
            engineBackendMode: try container.decodeIfPresent(EngineBackendMode.self, forKey: .engineBackendMode) ?? .auto,
            style: try container.decode(StyleProfile.self, forKey: .style),
            dictionaryEntries: dictionaryEntries,
            autoLearnCorrectionsEnabled: try container.decodeIfPresent(Bool.self, forKey: .autoLearnCorrectionsEnabled) ?? true,
            llmCleanupEnabled: try container.decodeIfPresent(Bool.self, forKey: .llmCleanupEnabled) ?? false,
            llmCleanupBackend: try container.decodeIfPresent(CleanupLLMBackend.self, forKey: .llmCleanupBackend) ?? .aiConfiguration,
            llmCleanupLocalModelID: try container.decodeIfPresent(String.self, forKey: .llmCleanupLocalModelID)
                ?? CleanupModelRecommendation.defaultProviderID,
            llmCleanupAgentID: try container.decodeIfPresent(String.self, forKey: .llmCleanupAgentID) ?? "antigravity",
            llmCleanupProvider: try container.decodeIfPresent(TextLLMProviderKind.self, forKey: .llmCleanupProvider),
            idleMLXAutoUnloadMinutes: try container.decodeIfPresent(Int.self, forKey: .idleMLXAutoUnloadMinutes) ?? 15,
            microphoneID: try container.decodeIfPresent(String.self, forKey: .microphoneId),
            dictationHotkey: try container.decode(HotkeyBinding.self, forKey: .dictationHotkey),
            additionalDictationHotkeys: try container.decodeIfPresent(
                [HotkeyBinding].self,
                forKey: .additionalDictationHotkeys
            ) ?? [],
            styleHotkey: try container.decode(HotkeyBinding.self, forKey: .styleHotkey),
            hotMenuHotkey: try container.decodeIfPresent(HotkeyBinding.self, forKey: .hotMenuHotkey) ?? .defaultHotMenu,
            transcriptCacheHotkey: try container.decodeIfPresent(HotkeyBinding.self, forKey: .transcriptCacheHotkey)
                ?? .defaultTranscriptCache,
            mousePushToTalkEnabled: try container.decodeIfPresent(Bool.self, forKey: .mousePushToTalkEnabled) ?? false,
            mousePushToTalkButton: try container.decodeIfPresent(MouseButtonBinding.self, forKey: .mousePushToTalkButton)
                ?? .defaultPushToTalk,
            transcriptCacheMouseEnabled: try container.decodeIfPresent(Bool.self, forKey: .transcriptCacheMouseEnabled) ?? false,
            transcriptCacheMouseButton: try container.decodeIfPresent(MouseButtonBinding.self, forKey: .transcriptCacheMouseButton)
                ?? .defaultTranscriptCache,
            hotMenuUpAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuUpAction),
            hotMenuLeftAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuLeftAction),
            hotMenuRightAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuRightAction),
            hotMenuDownAction: try legacyHotMenuContainer.decodeIfPresent(HotMenuAction.self, forKey: .hotMenuDownAction),
            hotMenuUpActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuUpActions),
            hotMenuLeftActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuLeftActions),
            hotMenuRightActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuRightActions),
            hotMenuDownActions: try container.decodeIfPresent([HotMenuAction].self, forKey: .hotMenuDownActions),
            themeID: try container.decodeIfPresent(OmniVoiceThemeID.self, forKey: .themeID) ?? .omniSignal,
            themeLookOverride: try container.decodeIfPresent(ThemeLook.self, forKey: .themeLookOverride),
            customAccentColor: try container.decodeIfPresent(ThemeColor.self, forKey: .customAccentColor) ?? ThemeColor(hex: "#38BDF8"),
            appearanceMode: try container.decodeIfPresent(AppAppearanceMode.self, forKey: .appearanceMode) ?? .system,
            waveformMode: try container.decodeIfPresent(WaveformMode.self, forKey: .waveformMode) ?? .bars,
            commitAnimationMode: try container.decodeIfPresent(CommitAnimationMode.self, forKey: .commitAnimationMode) ?? .magicPoof,
            engineFrameSide: try container.decodeIfPresent(EngineFrameSide.self, forKey: .engineFrameSide) ?? .right,
            engineFrameHandlePosition: try container.decodeIfPresent(Double.self, forKey: .engineFrameHandlePosition) ?? 0.5,
            customSpeechModelPath: try container.decodeIfPresent(String.self, forKey: .customSpeechModelPath) ?? "",
            customTranslationModelPath: try container.decodeIfPresent(String.self, forKey: .customTranslationModelPath) ?? "",
            translationProvider: try container.decodeIfPresent(TranslationProviderKind.self, forKey: .translationProvider) ?? .translateGemmaMLX,
            translationModelProviderID: try container.decodeIfPresent(String.self, forKey: .translationModelProviderID)
                ?? TranslationModelRecommendation.defaultProviderID,
            conversationDiarizationProvider: try container.decodeIfPresent(String.self, forKey: .conversationDiarizationProvider)
                ?? "none",
            conversationDiarizationPrecision: try container.decodeIfPresent(
                DiarizationPrecision.self,
                forKey: .conversationDiarizationPrecision
            ),
            liveConversationDiarizationEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveConversationDiarizationEnabled)
                ?? false,
            liveTranslationEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveTranslationEnabled) ?? false,
            translationSourceLanguage: try container.decodeIfPresent(String.self, forKey: .translationSourceLanguage) ?? "en",
            translationTargetLanguage: try container.decodeIfPresent(String.self, forKey: .translationTargetLanguage) ?? "es",
            translationQuickTargetLanguages: try container.decodeIfPresent([String].self, forKey: .translationQuickTargetLanguages)
                ?? Self.defaultTranslationQuickTargetLanguages,
            openAICompatibleBaseURL: try container.decodeIfPresent(String.self, forKey: .openAICompatibleBaseURL) ?? "",
            openAICompatibleModel: try container.decodeIfPresent(String.self, forKey: .openAICompatibleModel) ?? "",
            openAICompatibleAPIKey: try container.decodeIfPresent(String.self, forKey: .openAICompatibleAPIKey) ?? "",
            defaultAIRoute: decodedDefaultAIRoute,
            textLLMDefaultProvider: try container.decodeIfPresent(TextLLMProviderKind.self, forKey: .textLLMDefaultProvider)
                ?? .custom,
            textLLMProviders: try container.decodeIfPresent([TextLLMProviderConfiguration].self, forKey: .textLLMProviders),
            customAgents: try container.decodeIfPresent([AgentConfiguration].self, forKey: .customAgents) ?? [],
            askKeywordBindings: decodedBindings,
            liveDraftInsertionEnabled: try container.decodeIfPresent(Bool.self, forKey: .liveDraftInsertionEnabled) ?? false,
            conversationArchiveFolderPath: try container.decodeIfPresent(String.self, forKey: .conversationArchiveFolderPath)
                ?? ConversationArchive.defaultRootURL().path,
            automaticallyArchiveConversations: try container.decodeIfPresent(Bool.self, forKey: .automaticallyArchiveConversations)
                ?? true,
            conversationCaptureMode: try container.decodeIfPresent(ConversationCaptureMode.self, forKey: .conversationCaptureMode)
                ?? .microphoneOnly,
            meetingAutoDetectEnabled: try container.decodeIfPresent(Bool.self, forKey: .meetingAutoDetectEnabled) ?? true,
            meetingAutoStartWithoutPrompt: try container.decodeIfPresent(Bool.self, forKey: .meetingAutoStartWithoutPrompt) ?? false,
            meetingLiveCopilotEnabled: try container.decodeIfPresent(Bool.self, forKey: .meetingLiveCopilotEnabled) ?? true,
            meetingCopilotCorner: try container.decodeIfPresent(MeetingCopilotCorner.self, forKey: .meetingCopilotCorner) ?? .topRight,
            meetingStealthModeEnabled: try container.decodeIfPresent(Bool.self, forKey: .meetingStealthModeEnabled) ?? true,
            meetingAutoStopOnCallEnd: try container.decodeIfPresent(Bool.self, forKey: .meetingAutoStopOnCallEnd) ?? true,
            commandModeCorner: try container.decodeIfPresent(CommandModeCorner.self, forKey: .commandModeCorner) ?? .bottomLeft,
            commandModeMCPCommand: try container.decodeIfPresent(String.self, forKey: .commandModeMCPCommand) ?? "cua-driver",
            voiceSnippets: try container.decodeIfPresent([VoiceSnippet].self, forKey: .voiceSnippets) ?? VoiceSnippet.defaultSnippets,
            autoTonePerAppEnabled: try container.decodeIfPresent(Bool.self, forKey: .autoTonePerAppEnabled) ?? true,
            voiceEditSelectionEnabled: try container.decodeIfPresent(Bool.self, forKey: .voiceEditSelectionEnabled) ?? true,
            clipboardAskContextEnabled: try container.decodeIfPresent(Bool.self, forKey: .clipboardAskContextEnabled) ?? true,
            captionGlassOpacity: try container.decodeIfPresent(Double.self, forKey: .captionGlassOpacity) ?? 0.05,
            showLiveCaptionWords: try container.decodeIfPresent(Bool.self, forKey: .showLiveCaptionWords) ?? true,
            serviceMode: try container.decodeIfPresent(ServiceModeConfiguration.self, forKey: .serviceMode) ?? .defaults,
            emberDelegation: try container.decodeIfPresent(EmberDelegationConfiguration.self, forKey: .emberDelegation) ?? .defaults,
            localStreamPolish: try container.decodeIfPresent(LocalStreamPolishConfiguration.self, forKey: .localStreamPolish) ?? .defaults,
            nextGenVoice: try container.decodeIfPresent(NextGenVoiceConfiguration.self, forKey: .nextGenVoice) ?? .defaults,
            recordingSoundCuesEnabled: try container.decodeIfPresent(Bool.self, forKey: .recordingSoundCuesEnabled) ?? true,
            recordingStartCueEnabled: try container.decodeIfPresent(Bool.self, forKey: .recordingStartCueEnabled) ?? true,
            recordingStopCueEnabled: try container.decodeIfPresent(Bool.self, forKey: .recordingStopCueEnabled) ?? true,
            recordingCueSet: try container.decodeIfPresent(RecordingCueSet.self, forKey: .recordingCueSet) ?? .glassTap,
            recordingCueVolume: try container.decodeIfPresent(Double.self, forKey: .recordingCueVolume) ?? 0.28,
            muteBackgroundAudioWhileDictating: try container.decodeIfPresent(Bool.self, forKey: .muteBackgroundAudioWhileDictating) ?? false,
            firstRunSetupCompleted: try container.decodeIfPresent(Bool.self, forKey: .firstRunSetupCompleted) ?? false,
            entitlementSnapshotData: try container.decodeIfPresent(Data.self, forKey: .entitlementSnapshotData)
        )
    }

    public func prefersRustEngine(rustBinaryAvailable: Bool) -> Bool {
        switch engineBackendMode {
        case .rustNative:
            return true
        case .pythonLegacy:
            return false
        case .auto:
            return rustBinaryAvailable && !asrProvider.requiresPythonLegacyRuntime
        }
    }

    public mutating func cycleStyle() {
        style = style.next()
    }

    public mutating func cycleASRProvider() {
        switch asrProvider {
        case .parakeetTDTMLX:
            asrProvider = .parakeetCoreMLANE
        case .parakeetCoreMLANE:
            asrProvider = .lfm3Omni2B
        case .lfm3Omni2B:
            asrProvider = .lfm3Audio2B
        case .lfm3Audio2B:
            asrProvider = .whisperLargeV3TurboMLX6Bit
        case .whisperLargeV3TurboMLX6Bit:
            asrProvider = .qwen3ASR17BMLX4Bit
        case .qwen3ASR17BMLX4Bit:
            asrProvider = .canaryQwen25B
        case .canaryQwen25B:
            asrProvider = .appleSpeech
        case .appleSpeech:
            asrProvider = .parakeetTDTMLX
        case .fake, .parakeetTDT:
            asrProvider = .parakeetTDTMLX
        }
    }

    public func normalizedTranslationQuickTargetLanguages() -> [String] {
        Self.normalizedTranslationQuickTargetLanguages(translationQuickTargetLanguages)
    }

    @discardableResult
    public mutating func cycleTranslationTargetLanguage() -> String {
        let languages = normalizedTranslationQuickTargetLanguages()
        translationQuickTargetLanguages = languages
        guard let currentIndex = languages.firstIndex(of: translationTargetLanguage.lowercased()) else {
            translationTargetLanguage = languages.first ?? Self.defaultTranslationQuickTargetLanguages[0]
            return translationTargetLanguage
        }

        translationTargetLanguage = languages[(currentIndex + 1) % languages.count]
        return translationTargetLanguage
    }

    public func hotMenuAction(for direction: HotMenuDirection) -> HotMenuAction {
        hotMenuActions(for: direction).first ?? .none
    }

    public func hotMenuActions(for direction: HotMenuDirection) -> [HotMenuAction] {
        switch direction {
        case .up:
            hotMenuUpActions
        case .left:
            hotMenuLeftActions
        case .right:
            hotMenuRightActions
        case .down:
            hotMenuDownActions
        }
    }

    public func effectiveHotMenuActions(for direction: HotMenuDirection) -> [HotMenuAction] {
        hotMenuActions(for: direction).flatMap { action -> [HotMenuAction] in
            switch action {
            case .cycleTranslationLanguage:
                return effectiveTranslationLanguageActions()
            case .toggleTranslation:
                return liveTranslationEnabled ? [.translationOn, .translationOff] : [.translationOff, .translationOn]
            case .cycleStyle:
                return effectiveStyleActions()
            default:
                return [action]
            }
        }
        .filter(\.isRuntimeSelectable)
    }

    public func effectiveTranslationLanguageActions() -> [HotMenuAction] {
        let quickTargets = normalizedTranslationQuickTargetLanguages()
        let indexedTargets = Array(quickTargets.enumerated())
        let startIndex = indexedTargets.firstIndex { _, code in
            code == translationTargetLanguage
        } ?? 0
        let orderedTargets = Array(indexedTargets[startIndex...]) + Array(indexedTargets[..<startIndex])
        return orderedTargets.compactMap { index, _ in
            HotMenuAction.quickTranslationTargetAction(forSlot: index)
        }
    }

    public func effectiveStyleActions() -> [HotMenuAction] {
        let styles = StyleProfile.allCases
        let startIndex = styles.firstIndex(of: style) ?? 0
        let orderedStyles = Array(styles[startIndex...]) + Array(styles[..<startIndex])
        return orderedStyles.map(HotMenuAction.styleAction(for:))
    }

    public func hotMenuStatusLabel(
        for action: HotMenuAction,
        targetLanguageOptions: [TranslationLanguageOption]
    ) -> String {
        switch action {
        case .toggleTranslation:
            return liveTranslationEnabled ? "Translation On" : "Translation Off"
        case .translationOn:
            return "Translation On"
        case .translationOff:
            return "Translation Off"
        case .cycleStyle:
            return style.displayName
        case .styleNeutral, .styleProfessional, .styleConcise, .styleExpanded, .styleRaw:
            return action.styleProfile?.displayName ?? action.displayName
        case .translationQuickTarget1, .translationQuickTarget2, .translationQuickTarget3, .translationQuickTarget4:
            guard let slot = action.quickTranslationTargetSlot else {
                return action.displayName
            }
            let quickTargets = normalizedTranslationQuickTargetLanguages()
            guard quickTargets.indices.contains(slot) else {
                return action.displayName
            }
            return Self.translationLanguageName(for: quickTargets[slot], in: targetLanguageOptions)
        default:
            return action.displayName
        }
    }

    public func captionTranslationStatus(targetLanguageOptions: [TranslationLanguageOption]) -> String? {
        guard liveTranslationEnabled else {
            return nil
        }
        let target = Self.translationLanguageName(for: translationTargetLanguage, in: targetLanguageOptions)
        return "Translation On: \(target)"
    }

    public static func translationLanguageName(
        for code: String,
        in options: [TranslationLanguageOption]
    ) -> String {
        options.first { $0.code == code }?.name ?? code
    }

    public mutating func setHotMenuActions(_ actions: [HotMenuAction], for direction: HotMenuDirection) {
        let normalized = HotMenuAction.normalizedActions(actions, for: direction)
        switch direction {
        case .up:
            hotMenuUpActions = normalized
        case .left:
            hotMenuLeftActions = normalized
        case .right:
            hotMenuRightActions = normalized
        case .down:
            hotMenuDownActions = normalized
        }
    }

    public func textLLMConfiguration(for provider: TextLLMProviderKind) -> TextLLMProviderConfiguration {
        textLLMProviders.configuration(for: provider)
    }

    public func resolvedLLMCleanupConfig(timeoutSeconds: Double = 6.0) -> CleanupLLMConfig? {
        guard llmCleanupEnabled else { return nil }
        switch llmCleanupBackend {
        case .aiConfiguration:
            switch defaultAIRoute {
            case .agent:
                return nil
            case .localMLX:
                return localMLXCleanupConfig(timeoutSeconds: timeoutSeconds)
            case .textLLM(let provider):
                return textLLMCleanupConfig(for: provider, timeoutSeconds: timeoutSeconds)
            case .auto:
                let preferred = textLLMConfiguration(for: textLLMDefaultProvider)
                if preferred.isConfigured {
                    return textLLMCleanupConfig(for: preferred.provider, timeoutSeconds: timeoutSeconds)
                }
                if let firstConfigured = textLLMProviders.first(where: { $0.isConfigured }) {
                    return textLLMCleanupConfig(for: firstConfigured.provider, timeoutSeconds: timeoutSeconds)
                }
                return nil
            }
        case .agent:
            return nil
        case .localMLX:
            return localMLXCleanupConfig(timeoutSeconds: timeoutSeconds)
        case .textLLM:
            let provider = llmCleanupProvider ?? textLLMDefaultProvider
            return textLLMCleanupConfig(for: provider, timeoutSeconds: timeoutSeconds)
        }
    }

    private func localMLXCleanupConfig(timeoutSeconds: Double) -> CleanupLLMConfig {
        let modelID = llmCleanupLocalModelID.trimmingCharacters(in: .whitespacesAndNewlines)
        return CleanupLLMConfig(
            enabled: true,
            provider: "local_mlx",
            model: modelID.isEmpty ? CleanupModelRecommendation.defaultProviderID : modelID,
            transport: .localMLX,
            timeoutSeconds: timeoutSeconds
        )
    }

    private func textLLMCleanupConfig(for provider: TextLLMProviderKind, timeoutSeconds: Double) -> CleanupLLMConfig? {
        let config = textLLMConfiguration(for: provider)
        guard config.isConfigured else { return nil }
        return CleanupLLMConfig(
            enabled: true,
            provider: provider.rawValue,
            baseURL: config.resolvedBaseURL,
            model: config.trimmedModel,
            apiKey: config.trimmedAPIKey,
            transport: config.transport,
            oauthAccessToken: config.trimmedOAuthAccessToken,
            headers: config.resolvedHeaders,
            timeoutSeconds: timeoutSeconds
        )
    }

    public func textLLMConfiguration(for target: AIHandoffTarget) -> TextLLMProviderConfiguration {
        if target == .custom {
            return textLLMConfiguration(for: textLLMDefaultProvider)
        }
        return textLLMConfiguration(for: TextLLMProviderKind(target: target))
    }

    public mutating func setTextLLMDefaultProvider(_ provider: TextLLMProviderKind) {
        textLLMDefaultProvider = provider
    }

    public mutating func setTextLLMConfiguration(_ configuration: TextLLMProviderConfiguration) {
        let normalized = configuration.normalized()
        if let index = textLLMProviders.firstIndex(where: { $0.provider == normalized.provider }) {
            textLLMProviders[index] = normalized
        } else {
            textLLMProviders.append(normalized)
            textLLMProviders = textLLMProviders.normalizedTextLLMConfigurations()
        }

        if normalized.provider == .custom {
            openAICompatibleBaseURL = normalized.baseURL
            openAICompatibleModel = normalized.model
            openAICompatibleAPIKey = normalized.apiKey
        }
    }

    public static func clampedHandlePosition(_ value: Double) -> Double {
        min(max(value, 0.08), 0.92)
    }

    public static func clampedRecordingCueVolume(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }

    private mutating func normalizeRecordingCueTiming() {
        if !recordingStartCueEnabled && !recordingStopCueEnabled {
            recordingCueTiming = .both
        }
    }

    public func isRecordingCueEnabled(for event: RecordingCueEvent) -> Bool {
        guard recordingSoundCuesEnabled else {
            return false
        }

        switch event {
        case .start:
            return recordingStartCueEnabled
        case .stop:
            return recordingStopCueEnabled
        case .empty:
            return true
        }
    }

    /// Snake-case decode path: `dictionary_entries` lives in `CodingKeys`; the legacy
    /// `dictionary_terms` lives in a separate decode-only enum (it can't stay in `CodingKeys`
    /// without a backing stored property, which would break the synthesized `Encodable`).
    private static func decodeDictionaryEntries(
        entries entriesContainer: KeyedDecodingContainer<CodingKeys>,
        legacy legacyContainer: KeyedDecodingContainer<LegacyDictionaryCodingKeys>
    ) throws -> [DictionaryEntry] {
        if let entries = try entriesContainer.decodeIfPresent([DictionaryEntry].self, forKey: .dictionaryEntries) {
            return entries
        }
        let legacy = try legacyContainer.decodeIfPresent([String].self, forKey: .dictionaryTerms) ?? []
        return legacy.map { DictionaryEntry(manualTerm: $0, at: Date(timeIntervalSince1970: 0)) }
    }

    /// Converted (camelCase) decode path: both keys live in `ConvertedCodingKeys` (decode-only,
    /// so keeping the legacy key there is harmless).
    private static func decodeDictionaryEntries(
        converted container: KeyedDecodingContainer<ConvertedCodingKeys>
    ) throws -> [DictionaryEntry] {
        if let entries = try container.decodeIfPresent([DictionaryEntry].self, forKey: .dictionaryEntries) {
            return entries
        }
        let legacy = try container.decodeIfPresent([String].self, forKey: .dictionaryTerms) ?? []
        return legacy.map { DictionaryEntry(manualTerm: $0, at: Date(timeIntervalSince1970: 0)) }
    }

    private enum LegacyDictionaryCodingKeys: String, CodingKey {
        case dictionaryTerms = "dictionary_terms"
    }

    private enum CodingKeys: String, CodingKey {
        case asrProvider = "asr_provider"
        case engineBackendMode = "engine_backend_mode"
        case style = "style"
        case llmCleanupEnabled = "llm_cleanup_enabled"
        case llmCleanupBackend = "llm_cleanup_backend"
        case llmCleanupLocalModelID = "llm_cleanup_local_model_id"
        case llmCleanupAgentID = "llm_cleanup_agent_id"
        case llmCleanupProvider = "llm_cleanup_provider"
        case idleMLXAutoUnloadMinutes = "idle_mlx_auto_unload_minutes"
        case dictionaryEntries = "dictionary_entries"
        case autoLearnCorrectionsEnabled = "auto_learn_corrections_enabled"
        case microphoneId = "microphone_id"
        case dictationHotkey = "dictation_hotkey"
        case additionalDictationHotkeys = "additional_dictation_hotkeys"
        case styleHotkey = "style_hotkey"
        case hotMenuHotkey = "hot_menu_hotkey"
        case transcriptCacheHotkey = "transcript_cache_hotkey"
        case mousePushToTalkEnabled = "mouse_push_to_talk_enabled"
        case mousePushToTalkButton = "mouse_push_to_talk_button"
        case transcriptCacheMouseEnabled = "transcript_cache_mouse_enabled"
        case transcriptCacheMouseButton = "transcript_cache_mouse_button"
        case hotMenuUpActions = "hot_menu_up_actions"
        case hotMenuLeftActions = "hot_menu_left_actions"
        case hotMenuRightActions = "hot_menu_right_actions"
        case hotMenuDownActions = "hot_menu_down_actions"
        case themeID = "theme_id"
        case themeLookOverride = "theme_look_override"
        case customAccentColor = "custom_accent_color"
        case appearanceMode = "appearance_mode"
        case waveformMode = "waveform_mode"
        case commitAnimationMode = "commit_animation_mode"
        case engineFrameSide = "engine_frame_side"
        case engineFrameHandlePosition = "engine_frame_handle_position"
        case customSpeechModelPath = "custom_speech_model_path"
        case customTranslationModelPath = "custom_translation_model_path"
        case translationProvider = "translation_provider"
        case translationModelProviderID = "translation_model_provider_id"
        case conversationDiarizationProvider = "conversation_diarization_provider"
        case conversationDiarizationPrecision = "conversation_diarization_precision"
        case liveConversationDiarizationEnabled = "live_conversation_diarization_enabled"
        case liveTranslationEnabled = "live_translation_enabled"
        case translationSourceLanguage = "translation_source_language"
        case translationTargetLanguage = "translation_target_language"
        case translationQuickTargetLanguages = "translation_quick_target_languages"
        case openAICompatibleBaseURL = "open_ai_compatible_base_url"
        case openAICompatibleModel = "open_ai_compatible_model"
        case openAICompatibleAPIKey = "open_ai_compatible_api_key"
        case defaultAIRoute = "default_ai_route"
        case textLLMDefaultProvider = "text_llm_default_provider"
        case textLLMProviders = "text_llm_providers"
        case customAgents = "custom_agents"
        case askKeywordBindings = "ask_keyword_bindings"
        case liveDraftInsertionEnabled = "live_draft_insertion_enabled"
        case conversationArchiveFolderPath = "conversation_archive_folder_path"
        case automaticallyArchiveConversations = "automatically_archive_conversations"
        case conversationCaptureMode = "conversation_capture_mode"
        case meetingAutoDetectEnabled = "meeting_auto_detect_enabled"
        case meetingAutoStartWithoutPrompt = "meeting_auto_start_without_prompt"
        case meetingLiveCopilotEnabled = "meeting_live_copilot_enabled"
        case meetingCopilotCorner = "meeting_copilot_corner"
        case meetingStealthModeEnabled = "meeting_stealth_mode_enabled"
        case meetingAutoStopOnCallEnd = "meeting_auto_stop_on_call_end"
        case commandModeCorner = "command_mode_corner"
        case commandModeMCPCommand = "command_mode_mcp_command"
        case voiceSnippets = "voice_snippets"
        case autoTonePerAppEnabled = "auto_tone_per_app_enabled"
        case voiceEditSelectionEnabled = "voice_edit_selection_enabled"
        case clipboardAskContextEnabled = "clipboard_ask_context_enabled"
        case captionGlassOpacity = "caption_glass_opacity"
        case showLiveCaptionWords = "show_live_caption_words"
        case serviceMode = "service_mode"
        case emberDelegation = "ember_delegation"
        case localStreamPolish = "local_stream_polish"
        case nextGenVoice = "next_gen_voice"
        case recordingSoundCuesEnabled = "recording_sound_cues_enabled"
        case recordingStartCueEnabled = "recording_start_cue_enabled"
        case recordingStopCueEnabled = "recording_stop_cue_enabled"
        case recordingCueSet = "recording_cue_set"
        case recordingCueVolume = "recording_cue_volume"
        case muteBackgroundAudioWhileDictating = "mute_background_audio_while_dictating"
        case firstRunSetupCompleted = "first_run_setup_completed"
        case entitlementSnapshotData = "entitlement_snapshot_data"
    }

    private enum ConvertedCodingKeys: String, CodingKey {
        case asrProvider
        case engineBackendMode
        case style
        case llmCleanupEnabled
        case llmCleanupBackend
        case llmCleanupLocalModelID
        case llmCleanupAgentID = "llmCleanupAgentId"
        case llmCleanupProvider
        case idleMLXAutoUnloadMinutes = "idleMlxAutoUnloadMinutes"
        case dictionaryTerms
        case dictionaryEntries
        case autoLearnCorrectionsEnabled
        case microphoneId
        case dictationHotkey
        case additionalDictationHotkeys
        case styleHotkey
        case hotMenuHotkey
        case transcriptCacheHotkey
        case mousePushToTalkEnabled
        case mousePushToTalkButton
        case transcriptCacheMouseEnabled
        case transcriptCacheMouseButton
        case hotMenuUpActions
        case hotMenuLeftActions
        case hotMenuRightActions
        case hotMenuDownActions
        case themeID = "themeId"
        case themeLookOverride
        case customAccentColor
        case appearanceMode
        case waveformMode
        case commitAnimationMode
        case engineFrameSide
        case engineFrameHandlePosition
        case customSpeechModelPath
        case customTranslationModelPath
        case translationProvider
        case translationModelProviderID
        case conversationDiarizationProvider
        case conversationDiarizationPrecision
        case liveConversationDiarizationEnabled
        case liveTranslationEnabled
        case translationSourceLanguage
        case translationTargetLanguage
        case translationQuickTargetLanguages
        case openAICompatibleBaseURL = "openAiCompatibleBaseUrl"
        case openAICompatibleModel = "openAiCompatibleModel"
        case openAICompatibleAPIKey = "openAiCompatibleApiKey"
        case defaultAIRoute = "defaultAiRoute"
        case textLLMDefaultProvider
        case textLLMProviders
        case customAgents
        case askKeywordBindings
        case liveDraftInsertionEnabled
        case conversationArchiveFolderPath
        case automaticallyArchiveConversations
        case conversationCaptureMode
        case meetingAutoDetectEnabled
        case meetingAutoStartWithoutPrompt
        case meetingLiveCopilotEnabled
        case meetingCopilotCorner
        case meetingStealthModeEnabled
        case meetingAutoStopOnCallEnd
        case commandModeCorner
        case commandModeMCPCommand
        case voiceSnippets
        case autoTonePerAppEnabled
        case voiceEditSelectionEnabled
        case clipboardAskContextEnabled
        case captionGlassOpacity
        case showLiveCaptionWords
        case serviceMode
        case emberDelegation
        case localStreamPolish
        case nextGenVoice
        case recordingSoundCuesEnabled
        case recordingStartCueEnabled
        case recordingStopCueEnabled
        case recordingCueSet
        case recordingCueVolume
        case muteBackgroundAudioWhileDictating
        case firstRunSetupCompleted
        case entitlementSnapshotData
    }

    private enum AcronymCodingKeys: String, CodingKey {
        case openAICompatibleBaseURL = "openAiCompatibleBaseUrl"
        case openAICompatibleModel = "openAiCompatibleModel"
        case openAICompatibleAPIKey = "openAiCompatibleApiKey"
    }

    private enum LegacyHotMenuCodingKeys: String, CodingKey {
        case hotMenuUpAction = "hot_menu_up_action"
        case hotMenuLeftAction = "hot_menu_left_action"
        case hotMenuRightAction = "hot_menu_right_action"
        case hotMenuDownAction = "hot_menu_down_action"
    }

    private enum LegacyConvertedHotMenuCodingKeys: String, CodingKey {
        case hotMenuUpAction
        case hotMenuLeftAction
        case hotMenuRightAction
        case hotMenuDownAction
    }

    private static func resolvedHotMenuActions(
        actions: [HotMenuAction]?,
        legacyAction: HotMenuAction?,
        direction: HotMenuDirection
    ) -> [HotMenuAction] {
        if let actions {
            return HotMenuAction.normalizedActions(actions, for: direction)
        }

        if let legacyAction {
            if legacyAction == HotMenuAction.defaultAction(for: direction) {
                return HotMenuAction.defaultActions(for: direction)
            }
            return [legacyAction]
        }

        return HotMenuAction.defaultActions(for: direction)
    }

    private mutating func migrateLegacyHotMenuDefaultsIfNeeded() {
        let legacyInitialDefaults = Self.hotMenuActionsMatch(hotMenuUpActions, [.openConversation, .dictation, .selectionRewrite])
            && Self.hotMenuActionsMatch(hotMenuLeftActions, [.selectionRewrite])
            && Self.hotMenuActionsMatch(hotMenuRightActions, [.dictation])
            && Self.hotMenuActionsMatch(hotMenuDownActions, [.cycleStyle])
        let translationDefaultsBeforeAskAI = Self.hotMenuActionsMatch(hotMenuUpActions, [.openConversation, .transcriptionMode])
            && Self.hotMenuActionsMatch(hotMenuLeftActions, [.cycleTranslationLanguage])
            && Self.hotMenuActionsMatch(hotMenuRightActions, [.toggleTranslation])
            && Self.hotMenuActionsMatch(hotMenuDownActions, [.cycleStyle])

        guard legacyInitialDefaults || translationDefaultsBeforeAskAI else {
            return
        }

        hotMenuUpActions = HotMenuAction.defaultActions(for: .up)
        hotMenuLeftActions = HotMenuAction.defaultActions(for: .left)
        hotMenuRightActions = HotMenuAction.defaultActions(for: .right)
        hotMenuDownActions = HotMenuAction.defaultActions(for: .down)
    }

    private static func hotMenuActionsMatch(_ lhs: [HotMenuAction], _ rhs: [HotMenuAction]) -> Bool {
        Array(lhs.reversed().drop(while: { $0 == .none }).reversed()) == rhs
    }

    public static func normalizedTranslationQuickTargetLanguages(_ languages: [String]) -> [String] {
        var seen = Set<String>()
        let normalized = languages
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
            .filter { seen.insert($0).inserted }
            .prefix(translationQuickTargetLanguageSlotCount)

        return normalized.isEmpty ? defaultTranslationQuickTargetLanguages : Array(normalized)
    }

    public static func normalizedAdditionalDictationHotkeys(
        _ hotkeys: [HotkeyBinding],
        primary: HotkeyBinding
    ) -> [HotkeyBinding] {
        var seen: Set<HotkeyBinding> = [primary]
        return hotkeys
            .filter { $0.isValidShortcut }
            .filter { seen.insert($0).inserted }
            .prefix(maxAdditionalDictationHotkeys)
            .map { $0 }
    }
}

public struct PreferencesStore {
    public enum StoreError: Error, Equatable {
        case decodingFailed
    }

    private let userDefaults: UserDefaults
    private let key: String
    private let legacyKey = "omnispeak.preferences"
    private let legacySuiteName = "com.omnispeak.OmniVoiceApp"

    public init(
        userDefaults: UserDefaults = .standard,
        key: String = "omnicadence.preferences"
    ) {
        self.userDefaults = userDefaults
        self.key = key
    }

    public func load() throws -> OmniVoicePreferences {
        if let data = userDefaults.data(forKey: key) {
            do {
                return try EngineCoding.decoder.decode(OmniVoicePreferences.self, from: data)
            } catch {
                throw StoreError.decodingFailed
            }
        }

        // One-time seamless migration from legacy OmniSpeak preferences (same defaults or legacy suite).
        let legacyData = userDefaults.data(forKey: legacyKey)
            ?? (userDefaults === UserDefaults.standard
                ? UserDefaults(suiteName: legacySuiteName)?.data(forKey: legacyKey)
                : nil)
        guard let legacyData else {
            return .defaults
        }

        do {
            var migrated = try EngineCoding.decoder.decode(OmniVoicePreferences.self, from: legacyData)
            // Scrub any browser address-bar URLs/domains that were accidentally auto-learned.
            migrated.dictionaryEntries.removeAll { entry in
                entry.source == .learned && CorrectionClassifier.looksLikeURLOrDomain(entry.canonical)
            }
            try? save(migrated)
            return migrated
        } catch {
            throw StoreError.decodingFailed
        }
    }

    public func save(_ preferences: OmniVoicePreferences) throws {
        let data = try EngineCoding.encoder.encode(preferences)
        userDefaults.set(data, forKey: key)
    }
}
