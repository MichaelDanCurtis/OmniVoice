import Foundation

/// Modifier key held during a live Scrawl recording to draw red-ink markup directly over the screen.
public enum ScrawlMarkupModifier: String, Codable, CaseIterable, Identifiable, Sendable {
    case shift
    case option
    case control
    case command
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .shift: "Shift (⇧)"
        case .option: "Option (⌥)"
        case .control: "Control (⌃)"
        case .command: "Command (⌘)"
        case .none: "Toggle Button Only"
        }
    }

    public var symbol: String? {
        switch self {
        case .shift: "⇧"
        case .option: "⌥"
        case .control: "⌃"
        case .command: "⌘"
        case .none: nil
        }
    }

    public var shortHint: String {
        switch self {
        case .shift: "Hold ⇧"
        case .option: "Hold ⌥"
        case .control: "Hold ⌃"
        case .command: "Hold ⌘"
        case .none: "Toggle"
        }
    }
}

/// User configuration for OmniCadence's Next-Gen Voice Intelligence suite (#1–#7),
/// extended shortcuts, and per-task AI routing overrides.
///
/// Privacy guarantees:
/// - `retroCaptureEnabled` (#2) defaults to `false` (strictly opt-in, RAM-only 15 s ring buffer).
/// - `speakerVoiceprintsEnabled` (#5) defaults to `false` (strictly opt-in, local-only `0600` file).
public struct NextGenVoiceConfiguration: Codable, Equatable, Sendable {
    public var instantPasteSilentUpgradeEnabled: Bool
    public var retroCaptureEnabled: Bool
    public var prosodyPunctuationEnabled: Bool
    public var speechPhrasing: SpeechPhrasing.Mode
    public var codeSpeakEnabled: Bool
    public var codeSpeakWrapBackticks: Bool
    public var speakerVoiceprintsEnabled: Bool
    public var voiceActionMacrosEnabled: Bool
    public var voiceActionMacros: [VoiceActionMacro]
    public var emberWalkieTalkieAutoSpeakEnabled: Bool
    public var micVoiceProfiles: [MicVoiceProfile]
    public var commitTrailSize: Double
    public var commitTrailSpeed: Double

    // Recordable keyboard shortcuts for Next-Gen features
    public var retroCaptureHotkey: HotkeyBinding
    public var targetLockHotkey: HotkeyBinding
    public var walkieTalkieHotkey: HotkeyBinding?
    public var commandModeHotkey: HotkeyBinding?
    public var scrawlHotkey: HotkeyBinding?

    // Extra mouse button controls
    public var targetLockMouseEnabled: Bool
    public var targetLockMouseButton: MouseButtonBinding
    public var retroCaptureMouseEnabled: Bool
    public var retroCaptureMouseButton: MouseButtonBinding
    public var walkieTalkieMouseEnabled: Bool
    public var walkieTalkieMouseButton: MouseButtonBinding
    public var scrawlMouseEnabled: Bool
    public var scrawlMouseButton: MouseButtonBinding

    // Native Scrawl Capture & Memories preferences
    public var scrawlCapturesDirectory: String
    public var scrawlPasteAttachesContactSheet: Bool
    public var scrawlMarkupModifier: ScrawlMarkupModifier

    // Custom Dictation Styles
    public var customDictationStyles: [CustomDictationStyle]
    public var activeCustomStyleID: String?

    // Per-Task AI Routing overrides (when user wants different AI engines for different jobs)
    public var perTaskAIRoutingEnabled: Bool
    public var cleanupAIRouteOverride: UnifiedAIRoute?
    public var askAIRouteOverride: UnifiedAIRoute?
    public var commandModeAIRouteOverride: UnifiedAIRoute?
    public var translationAIRouteOverride: UnifiedAIRoute?

    // LFM3-Audio Smart Local Complexity Router & Modular System Flow Graph
    public var omniSmartRouterEnabled: Bool
    public var omniSpeakSimpleRepliesEnabled: Bool
    public var modularSystemGraph: ModularSystemGraph

    public static let defaults = NextGenVoiceConfiguration(
        instantPasteSilentUpgradeEnabled: true,
        retroCaptureEnabled: false,
        prosodyPunctuationEnabled: true,
        codeSpeakEnabled: true,
        codeSpeakWrapBackticks: true,
        speakerVoiceprintsEnabled: false,
        voiceActionMacrosEnabled: true,
        voiceActionMacros: VoiceActionMacro.builtInMacros,
        emberWalkieTalkieAutoSpeakEnabled: true,
        micVoiceProfiles: [],
        commitTrailSize: 0.85,
        commitTrailSpeed: 1.4,
        retroCaptureHotkey: .defaultRetroCapture,
        targetLockHotkey: .defaultTargetLock,
        walkieTalkieHotkey: nil,
        commandModeHotkey: nil,
        scrawlHotkey: HotkeyBinding(keyCode: 1, modifiers: 6_144), // ⌃⌥S
        targetLockMouseEnabled: false,
        targetLockMouseButton: .defaultTargetLock,
        retroCaptureMouseEnabled: false,
        retroCaptureMouseButton: MouseButtonBinding(buttonNumber: 4),
        walkieTalkieMouseEnabled: false,
        walkieTalkieMouseButton: MouseButtonBinding(buttonNumber: 6),
        scrawlMouseEnabled: false,
        scrawlMouseButton: MouseButtonBinding(buttonNumber: 7),
        scrawlCapturesDirectory: "",
        scrawlPasteAttachesContactSheet: true,
        scrawlMarkupModifier: .shift,
        customDictationStyles: [],
        activeCustomStyleID: nil,
        perTaskAIRoutingEnabled: false,
        cleanupAIRouteOverride: nil,
        askAIRouteOverride: nil,
        commandModeAIRouteOverride: nil,
        translationAIRouteOverride: nil,
        omniSmartRouterEnabled: true,
        omniSpeakSimpleRepliesEnabled: false,
        modularSystemGraph: .defaultCopilotGraph
    )

    public init(
        instantPasteSilentUpgradeEnabled: Bool = true,
        retroCaptureEnabled: Bool = false,
        prosodyPunctuationEnabled: Bool = true,
        speechPhrasing: SpeechPhrasing.Mode = .off,
        codeSpeakEnabled: Bool = true,
        codeSpeakWrapBackticks: Bool = true,
        speakerVoiceprintsEnabled: Bool = false,
        voiceActionMacrosEnabled: Bool = true,
        voiceActionMacros: [VoiceActionMacro] = VoiceActionMacro.builtInMacros,
        emberWalkieTalkieAutoSpeakEnabled: Bool = true,
        micVoiceProfiles: [MicVoiceProfile] = [],
        commitTrailSize: Double = 0.85,
        commitTrailSpeed: Double = 1.4,
        retroCaptureHotkey: HotkeyBinding = .defaultRetroCapture,
        targetLockHotkey: HotkeyBinding = .defaultTargetLock,
        walkieTalkieHotkey: HotkeyBinding? = nil,
        commandModeHotkey: HotkeyBinding? = nil,
        scrawlHotkey: HotkeyBinding? = HotkeyBinding(keyCode: 1, modifiers: 6_144),
        targetLockMouseEnabled: Bool = false,
        targetLockMouseButton: MouseButtonBinding = .defaultTargetLock,
        retroCaptureMouseEnabled: Bool = false,
        retroCaptureMouseButton: MouseButtonBinding = MouseButtonBinding(buttonNumber: 4),
        walkieTalkieMouseEnabled: Bool = false,
        walkieTalkieMouseButton: MouseButtonBinding = MouseButtonBinding(buttonNumber: 6),
        scrawlMouseEnabled: Bool = false,
        scrawlMouseButton: MouseButtonBinding = MouseButtonBinding(buttonNumber: 7),
        scrawlCapturesDirectory: String = "",
        scrawlPasteAttachesContactSheet: Bool = true,
        scrawlMarkupModifier: ScrawlMarkupModifier = .shift,
        customDictationStyles: [CustomDictationStyle] = [],
        activeCustomStyleID: String? = nil,
        perTaskAIRoutingEnabled: Bool = false,
        cleanupAIRouteOverride: UnifiedAIRoute? = nil,
        askAIRouteOverride: UnifiedAIRoute? = nil,
        commandModeAIRouteOverride: UnifiedAIRoute? = nil,
        translationAIRouteOverride: UnifiedAIRoute? = nil,
        omniSmartRouterEnabled: Bool = true,
        omniSpeakSimpleRepliesEnabled: Bool = false,
        modularSystemGraph: ModularSystemGraph = .defaultCopilotGraph
    ) {
        self.instantPasteSilentUpgradeEnabled = instantPasteSilentUpgradeEnabled
        self.retroCaptureEnabled = retroCaptureEnabled
        self.prosodyPunctuationEnabled = prosodyPunctuationEnabled
        self.speechPhrasing = speechPhrasing
        self.codeSpeakEnabled = codeSpeakEnabled
        self.codeSpeakWrapBackticks = codeSpeakWrapBackticks
        self.speakerVoiceprintsEnabled = speakerVoiceprintsEnabled
        self.voiceActionMacrosEnabled = voiceActionMacrosEnabled
        self.voiceActionMacros = voiceActionMacros
        self.emberWalkieTalkieAutoSpeakEnabled = emberWalkieTalkieAutoSpeakEnabled
        self.micVoiceProfiles = micVoiceProfiles
        self.commitTrailSize = min(max(commitTrailSize, 0.4), 1.8)
        self.commitTrailSpeed = min(max(commitTrailSpeed, 0.5), 2.5)
        self.retroCaptureHotkey = retroCaptureHotkey
        self.targetLockHotkey = targetLockHotkey
        self.walkieTalkieHotkey = walkieTalkieHotkey
        self.commandModeHotkey = commandModeHotkey
        self.scrawlHotkey = scrawlHotkey
        self.targetLockMouseEnabled = targetLockMouseEnabled
        self.targetLockMouseButton = targetLockMouseButton
        self.retroCaptureMouseEnabled = retroCaptureMouseEnabled
        self.retroCaptureMouseButton = retroCaptureMouseButton
        self.walkieTalkieMouseEnabled = walkieTalkieMouseEnabled
        self.walkieTalkieMouseButton = walkieTalkieMouseButton
        self.scrawlMouseEnabled = scrawlMouseEnabled
        self.scrawlMouseButton = scrawlMouseButton
        self.scrawlCapturesDirectory = scrawlCapturesDirectory
        self.scrawlPasteAttachesContactSheet = scrawlPasteAttachesContactSheet
        self.scrawlMarkupModifier = scrawlMarkupModifier
        self.customDictationStyles = customDictationStyles
        self.activeCustomStyleID = activeCustomStyleID
        self.perTaskAIRoutingEnabled = perTaskAIRoutingEnabled
        self.cleanupAIRouteOverride = cleanupAIRouteOverride
        self.askAIRouteOverride = askAIRouteOverride
        self.commandModeAIRouteOverride = commandModeAIRouteOverride
        self.translationAIRouteOverride = translationAIRouteOverride
        self.omniSmartRouterEnabled = omniSmartRouterEnabled
        self.omniSpeakSimpleRepliesEnabled = omniSpeakSimpleRepliesEnabled
        self.modularSystemGraph = modularSystemGraph
    }

    public func profile(forMicrophoneID microphoneID: String?) -> MicVoiceProfile? {
        let key = microphoneID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedKey = (key?.isEmpty == false) ? key! : "default"
        return micVoiceProfiles.first { $0.id == resolvedKey }
    }

    private enum CodingKeys: String, CodingKey {
        case instantPasteSilentUpgradeEnabled = "instant_paste_silent_upgrade_enabled"
        case retroCaptureEnabled = "retro_capture_enabled"
        case prosodyPunctuationEnabled = "prosody_punctuation_enabled"
        case speechPhrasing = "speech_phrasing"
        case codeSpeakEnabled = "code_speak_enabled"
        case codeSpeakWrapBackticks = "code_speak_wrap_backticks"
        case speakerVoiceprintsEnabled = "speaker_voiceprints_enabled"
        case voiceActionMacrosEnabled = "voice_action_macros_enabled"
        case voiceActionMacros = "voice_action_macros"
        case emberWalkieTalkieAutoSpeakEnabled = "ember_walkie_talkie_auto_speak_enabled"
        case micVoiceProfiles = "mic_voice_profiles"
        case commitTrailSize = "commit_trail_size"
        case commitTrailSpeed = "commit_trail_speed"
        case retroCaptureHotkey = "retro_capture_hotkey"
        case targetLockHotkey = "target_lock_hotkey"
        case walkieTalkieHotkey = "walkie_talkie_hotkey"
        case commandModeHotkey = "command_mode_hotkey"
        case scrawlHotkey = "scrawl_hotkey"
        case targetLockMouseEnabled = "target_lock_mouse_enabled"
        case targetLockMouseButton = "target_lock_mouse_button"
        case retroCaptureMouseEnabled = "retro_capture_mouse_enabled"
        case retroCaptureMouseButton = "retro_capture_mouse_button"
        case walkieTalkieMouseEnabled = "walkie_talkie_mouse_enabled"
        case walkieTalkieMouseButton = "walkie_talkie_mouse_button"
        case scrawlMouseEnabled = "scrawl_mouse_enabled"
        case scrawlMouseButton = "scrawl_mouse_button"
        case scrawlCapturesDirectory = "scrawl_captures_directory"
        case scrawlPasteAttachesContactSheet = "scrawl_paste_attaches_contact_sheet"
        case scrawlMarkupModifier = "scrawl_markup_modifier"
        case customDictationStyles = "custom_dictation_styles"
        case activeCustomStyleID = "active_custom_style_id"
        case perTaskAIRoutingEnabled = "per_task_ai_routing_enabled"
        case cleanupAIRouteOverride = "cleanup_ai_route_override"
        case askAIRouteOverride = "ask_ai_route_override"
        case commandModeAIRouteOverride = "command_mode_ai_route_override"
        case translationAIRouteOverride = "translation_ai_route_override"
        case omniSmartRouterEnabled = "omni_smart_router_enabled"
        case omniSpeakSimpleRepliesEnabled = "omni_speak_simple_replies_enabled"
        case modularSystemGraph = "modular_system_graph"
    }

    private enum CamelCodingKeys: String, CodingKey {
        case instantPasteSilentUpgradeEnabled
        case retroCaptureEnabled
        case prosodyPunctuationEnabled
        case speechPhrasing
        case codeSpeakEnabled
        case codeSpeakWrapBackticks
        case speakerVoiceprintsEnabled
        case voiceActionMacrosEnabled
        case voiceActionMacros
        case emberWalkieTalkieAutoSpeakEnabled
        case micVoiceProfiles
        case commitTrailSize
        case commitTrailSpeed
        case retroCaptureHotkey
        case targetLockHotkey
        case walkieTalkieHotkey
        case commandModeHotkey
        case scrawlHotkey
        case targetLockMouseEnabled
        case targetLockMouseButton
        case retroCaptureMouseEnabled
        case retroCaptureMouseButton
        case walkieTalkieMouseEnabled
        case walkieTalkieMouseButton
        case scrawlMouseEnabled
        case scrawlMouseButton
        case scrawlCapturesDirectory
        case scrawlPasteAttachesContactSheet
        case scrawlMarkupModifier
        case customDictationStyles
        case activeCustomStyleID
        case perTaskAIRoutingEnabled
        case cleanupAIRouteOverride
        case askAIRouteOverride
        case commandModeAIRouteOverride
        case translationAIRouteOverride
        case omniSmartRouterEnabled
        case omniSpeakSimpleRepliesEnabled
        case modularSystemGraph
    }

    /// Matches keys transformed by `JSONDecoder.KeyDecodingStrategy.convertFromSnakeCase`.
    private enum ConvertedSnakeCodingKeys: String, CodingKey {
        case perTaskAIRoutingEnabled = "perTaskAiRoutingEnabled"
        case cleanupAIRouteOverride = "cleanupAiRouteOverride"
        case askAIRouteOverride = "askAiRouteOverride"
        case commandModeAIRouteOverride = "commandModeAiRouteOverride"
        case translationAIRouteOverride = "translationAiRouteOverride"
        case activeCustomStyleID = "activeCustomStyleId"
    }

    public init(from decoder: Decoder) throws {
        let snake = try? decoder.container(keyedBy: CodingKeys.self)
        let camel = try? decoder.container(keyedBy: CamelCodingKeys.self)
        let converted = try? decoder.container(keyedBy: ConvertedSnakeCodingKeys.self)

        self.init(
            instantPasteSilentUpgradeEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .instantPasteSilentUpgradeEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .instantPasteSilentUpgradeEnabled))
                ?? Self.defaults.instantPasteSilentUpgradeEnabled,
            retroCaptureEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .retroCaptureEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .retroCaptureEnabled))
                ?? Self.defaults.retroCaptureEnabled,
            prosodyPunctuationEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .prosodyPunctuationEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .prosodyPunctuationEnabled))
                ?? Self.defaults.prosodyPunctuationEnabled,
            speechPhrasing: (try? snake?.decodeIfPresent(SpeechPhrasing.Mode.self, forKey: .speechPhrasing))
                ?? (try? camel?.decodeIfPresent(SpeechPhrasing.Mode.self, forKey: .speechPhrasing))
                ?? .off,
            codeSpeakEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .codeSpeakEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .codeSpeakEnabled))
                ?? Self.defaults.codeSpeakEnabled,
            codeSpeakWrapBackticks: (try? snake?.decodeIfPresent(Bool.self, forKey: .codeSpeakWrapBackticks))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .codeSpeakWrapBackticks))
                ?? Self.defaults.codeSpeakWrapBackticks,
            speakerVoiceprintsEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .speakerVoiceprintsEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .speakerVoiceprintsEnabled))
                ?? Self.defaults.speakerVoiceprintsEnabled,
            voiceActionMacrosEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .voiceActionMacrosEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .voiceActionMacrosEnabled))
                ?? Self.defaults.voiceActionMacrosEnabled,
            voiceActionMacros: (try? snake?.decodeIfPresent([VoiceActionMacro].self, forKey: .voiceActionMacros))
                ?? (try? camel?.decodeIfPresent([VoiceActionMacro].self, forKey: .voiceActionMacros))
                ?? Self.defaults.voiceActionMacros,
            emberWalkieTalkieAutoSpeakEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .emberWalkieTalkieAutoSpeakEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .emberWalkieTalkieAutoSpeakEnabled))
                ?? Self.defaults.emberWalkieTalkieAutoSpeakEnabled,
            micVoiceProfiles: (try? snake?.decodeIfPresent([MicVoiceProfile].self, forKey: .micVoiceProfiles))
                ?? (try? camel?.decodeIfPresent([MicVoiceProfile].self, forKey: .micVoiceProfiles))
                ?? Self.defaults.micVoiceProfiles,
            commitTrailSize: (try? snake?.decodeIfPresent(Double.self, forKey: .commitTrailSize))
                ?? (try? camel?.decodeIfPresent(Double.self, forKey: .commitTrailSize))
                ?? Self.defaults.commitTrailSize,
            commitTrailSpeed: (try? snake?.decodeIfPresent(Double.self, forKey: .commitTrailSpeed))
                ?? (try? camel?.decodeIfPresent(Double.self, forKey: .commitTrailSpeed))
                ?? Self.defaults.commitTrailSpeed,
            retroCaptureHotkey: (try? snake?.decodeIfPresent(HotkeyBinding.self, forKey: .retroCaptureHotkey))
                ?? (try? camel?.decodeIfPresent(HotkeyBinding.self, forKey: .retroCaptureHotkey))
                ?? Self.defaults.retroCaptureHotkey,
            targetLockHotkey: (try? snake?.decodeIfPresent(HotkeyBinding.self, forKey: .targetLockHotkey))
                ?? (try? camel?.decodeIfPresent(HotkeyBinding.self, forKey: .targetLockHotkey))
                ?? Self.defaults.targetLockHotkey,
            walkieTalkieHotkey: (try? snake?.decodeIfPresent(HotkeyBinding.self, forKey: .walkieTalkieHotkey))
                ?? (try? camel?.decodeIfPresent(HotkeyBinding.self, forKey: .walkieTalkieHotkey)),
            commandModeHotkey: (try? snake?.decodeIfPresent(HotkeyBinding.self, forKey: .commandModeHotkey))
                ?? (try? camel?.decodeIfPresent(HotkeyBinding.self, forKey: .commandModeHotkey)),
            scrawlHotkey: {
                if let snake, snake.contains(.scrawlHotkey) {
                    return try? snake.decodeIfPresent(HotkeyBinding.self, forKey: .scrawlHotkey)
                }
                if let camel, camel.contains(.scrawlHotkey) {
                    return try? camel.decodeIfPresent(HotkeyBinding.self, forKey: .scrawlHotkey)
                }
                return Self.defaults.scrawlHotkey
            }(),
            targetLockMouseEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .targetLockMouseEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .targetLockMouseEnabled))
                ?? Self.defaults.targetLockMouseEnabled,
            targetLockMouseButton: (try? snake?.decodeIfPresent(MouseButtonBinding.self, forKey: .targetLockMouseButton))
                ?? (try? camel?.decodeIfPresent(MouseButtonBinding.self, forKey: .targetLockMouseButton))
                ?? Self.defaults.targetLockMouseButton,
            retroCaptureMouseEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .retroCaptureMouseEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .retroCaptureMouseEnabled))
                ?? Self.defaults.retroCaptureMouseEnabled,
            retroCaptureMouseButton: (try? snake?.decodeIfPresent(MouseButtonBinding.self, forKey: .retroCaptureMouseButton))
                ?? (try? camel?.decodeIfPresent(MouseButtonBinding.self, forKey: .retroCaptureMouseButton))
                ?? Self.defaults.retroCaptureMouseButton,
            walkieTalkieMouseEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .walkieTalkieMouseEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .walkieTalkieMouseEnabled))
                ?? Self.defaults.walkieTalkieMouseEnabled,
            walkieTalkieMouseButton: (try? snake?.decodeIfPresent(MouseButtonBinding.self, forKey: .walkieTalkieMouseButton))
                ?? (try? camel?.decodeIfPresent(MouseButtonBinding.self, forKey: .walkieTalkieMouseButton))
                ?? Self.defaults.walkieTalkieMouseButton,
            scrawlMouseEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .scrawlMouseEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .scrawlMouseEnabled))
                ?? Self.defaults.scrawlMouseEnabled,
            scrawlMouseButton: (try? snake?.decodeIfPresent(MouseButtonBinding.self, forKey: .scrawlMouseButton))
                ?? (try? camel?.decodeIfPresent(MouseButtonBinding.self, forKey: .scrawlMouseButton))
                ?? Self.defaults.scrawlMouseButton,
            scrawlCapturesDirectory: (try? snake?.decodeIfPresent(String.self, forKey: .scrawlCapturesDirectory))
                ?? (try? camel?.decodeIfPresent(String.self, forKey: .scrawlCapturesDirectory))
                ?? Self.defaults.scrawlCapturesDirectory,
            scrawlPasteAttachesContactSheet: (try? snake?.decodeIfPresent(Bool.self, forKey: .scrawlPasteAttachesContactSheet))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .scrawlPasteAttachesContactSheet))
                ?? Self.defaults.scrawlPasteAttachesContactSheet,
            scrawlMarkupModifier: (try? snake?.decodeIfPresent(ScrawlMarkupModifier.self, forKey: .scrawlMarkupModifier))
                ?? (try? camel?.decodeIfPresent(ScrawlMarkupModifier.self, forKey: .scrawlMarkupModifier))
                ?? Self.defaults.scrawlMarkupModifier,
            customDictationStyles: (try? snake?.decodeIfPresent([CustomDictationStyle].self, forKey: .customDictationStyles))
                ?? (try? camel?.decodeIfPresent([CustomDictationStyle].self, forKey: .customDictationStyles))
                ?? Self.defaults.customDictationStyles,
            activeCustomStyleID: (try? snake?.decodeIfPresent(String.self, forKey: .activeCustomStyleID))
                ?? (try? camel?.decodeIfPresent(String.self, forKey: .activeCustomStyleID))
                ?? (try? converted?.decodeIfPresent(String.self, forKey: .activeCustomStyleID))
                ?? Self.defaults.activeCustomStyleID,
            perTaskAIRoutingEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .perTaskAIRoutingEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .perTaskAIRoutingEnabled))
                ?? (try? converted?.decodeIfPresent(Bool.self, forKey: .perTaskAIRoutingEnabled))
                ?? Self.defaults.perTaskAIRoutingEnabled,
            cleanupAIRouteOverride: (try? snake?.decodeIfPresent(UnifiedAIRoute.self, forKey: .cleanupAIRouteOverride))
                ?? (try? camel?.decodeIfPresent(UnifiedAIRoute.self, forKey: .cleanupAIRouteOverride))
                ?? (try? converted?.decodeIfPresent(UnifiedAIRoute.self, forKey: .cleanupAIRouteOverride)),
            askAIRouteOverride: (try? snake?.decodeIfPresent(UnifiedAIRoute.self, forKey: .askAIRouteOverride))
                ?? (try? camel?.decodeIfPresent(UnifiedAIRoute.self, forKey: .askAIRouteOverride))
                ?? (try? converted?.decodeIfPresent(UnifiedAIRoute.self, forKey: .askAIRouteOverride)),
            commandModeAIRouteOverride: (try? snake?.decodeIfPresent(UnifiedAIRoute.self, forKey: .commandModeAIRouteOverride))
                ?? (try? camel?.decodeIfPresent(UnifiedAIRoute.self, forKey: .commandModeAIRouteOverride))
                ?? (try? converted?.decodeIfPresent(UnifiedAIRoute.self, forKey: .commandModeAIRouteOverride)),
            translationAIRouteOverride: (try? snake?.decodeIfPresent(UnifiedAIRoute.self, forKey: .translationAIRouteOverride))
                ?? (try? camel?.decodeIfPresent(UnifiedAIRoute.self, forKey: .translationAIRouteOverride))
                ?? (try? converted?.decodeIfPresent(UnifiedAIRoute.self, forKey: .translationAIRouteOverride)),
            omniSmartRouterEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .omniSmartRouterEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .omniSmartRouterEnabled))
                ?? Self.defaults.omniSmartRouterEnabled,
            omniSpeakSimpleRepliesEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .omniSpeakSimpleRepliesEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .omniSpeakSimpleRepliesEnabled))
                ?? Self.defaults.omniSpeakSimpleRepliesEnabled,
            modularSystemGraph: (try? snake?.decodeIfPresent(ModularSystemGraph.self, forKey: .modularSystemGraph))
                ?? (try? camel?.decodeIfPresent(ModularSystemGraph.self, forKey: .modularSystemGraph))
                ?? Self.defaults.modularSystemGraph
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(instantPasteSilentUpgradeEnabled, forKey: .instantPasteSilentUpgradeEnabled)
        try container.encode(retroCaptureEnabled, forKey: .retroCaptureEnabled)
        try container.encode(prosodyPunctuationEnabled, forKey: .prosodyPunctuationEnabled)
        try container.encode(speechPhrasing, forKey: .speechPhrasing)
        try container.encode(codeSpeakEnabled, forKey: .codeSpeakEnabled)
        try container.encode(codeSpeakWrapBackticks, forKey: .codeSpeakWrapBackticks)
        try container.encode(speakerVoiceprintsEnabled, forKey: .speakerVoiceprintsEnabled)
        try container.encode(voiceActionMacrosEnabled, forKey: .voiceActionMacrosEnabled)
        try container.encode(voiceActionMacros, forKey: .voiceActionMacros)
        try container.encode(emberWalkieTalkieAutoSpeakEnabled, forKey: .emberWalkieTalkieAutoSpeakEnabled)
        try container.encode(micVoiceProfiles, forKey: .micVoiceProfiles)
        try container.encode(commitTrailSize, forKey: .commitTrailSize)
        try container.encode(commitTrailSpeed, forKey: .commitTrailSpeed)
        try container.encode(retroCaptureHotkey, forKey: .retroCaptureHotkey)
        try container.encode(targetLockHotkey, forKey: .targetLockHotkey)
        try container.encodeIfPresent(walkieTalkieHotkey, forKey: .walkieTalkieHotkey)
        try container.encodeIfPresent(commandModeHotkey, forKey: .commandModeHotkey)
        try container.encodeIfPresent(scrawlHotkey, forKey: .scrawlHotkey)
        try container.encode(targetLockMouseEnabled, forKey: .targetLockMouseEnabled)
        try container.encode(targetLockMouseButton, forKey: .targetLockMouseButton)
        try container.encode(retroCaptureMouseEnabled, forKey: .retroCaptureMouseEnabled)
        try container.encode(retroCaptureMouseButton, forKey: .retroCaptureMouseButton)
        try container.encode(walkieTalkieMouseEnabled, forKey: .walkieTalkieMouseEnabled)
        try container.encode(walkieTalkieMouseButton, forKey: .walkieTalkieMouseButton)
        try container.encode(scrawlMouseEnabled, forKey: .scrawlMouseEnabled)
        try container.encode(scrawlMouseButton, forKey: .scrawlMouseButton)
        try container.encode(scrawlCapturesDirectory, forKey: .scrawlCapturesDirectory)
        try container.encode(scrawlPasteAttachesContactSheet, forKey: .scrawlPasteAttachesContactSheet)
        try container.encode(scrawlMarkupModifier, forKey: .scrawlMarkupModifier)
        try container.encode(customDictationStyles, forKey: .customDictationStyles)
        try container.encodeIfPresent(activeCustomStyleID, forKey: .activeCustomStyleID)
        try container.encode(perTaskAIRoutingEnabled, forKey: .perTaskAIRoutingEnabled)
        try container.encodeIfPresent(cleanupAIRouteOverride, forKey: .cleanupAIRouteOverride)
        try container.encodeIfPresent(askAIRouteOverride, forKey: .askAIRouteOverride)
        try container.encodeIfPresent(commandModeAIRouteOverride, forKey: .commandModeAIRouteOverride)
        try container.encodeIfPresent(translationAIRouteOverride, forKey: .translationAIRouteOverride)
        try container.encode(omniSmartRouterEnabled, forKey: .omniSmartRouterEnabled)
        try container.encode(omniSpeakSimpleRepliesEnabled, forKey: .omniSpeakSimpleRepliesEnabled)
        try container.encode(modularSystemGraph, forKey: .modularSystemGraph)
    }
}
