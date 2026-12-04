import Foundation

/// Controls whether a custom dictation style uses zero-LLM local polish, smart hybrid escalation,
/// or full AI style rewriting.
public enum CustomStyleAIMode: String, CaseIterable, Codable, Equatable, Sendable {
    case zeroLLM = "zero_llm"
    case smartHybrid = "smart_hybrid"
    case alwaysAI = "always_ai"

    public var displayName: String {
        switch self {
        case .zeroLLM: return "Zero-LLM (Instant)"
        case .smartHybrid: return "Smart Hybrid"
        case .alwaysAI: return "AI Polish"
        }
    }
}

/// User-defined dictation style preset that bundles cleanup tier, local punctuation/grammar,
/// prosody, Code Speak, Instant Paste, and optional custom AI instructions under a single
/// 1-click selectable style name.
public struct CustomDictationStyle: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var baseStyle: StyleProfile
    public var aiMode: CustomStyleAIMode
    public var customPrompt: String
    public var punctuationEngine: LocalPunctuationEngine
    public var grammarEngine: LocalGrammarEngine
    public var prosodyPunctuationEnabled: Bool
    public var codeSpeakEnabled: Bool
    public var codeSpeakWrapBackticks: Bool
    public var instantPasteSilentUpgrade: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        baseStyle: StyleProfile = .neutral,
        aiMode: CustomStyleAIMode = .smartHybrid,
        customPrompt: String = "",
        punctuationEngine: LocalPunctuationEngine = .coreMLAuto,
        grammarEngine: LocalGrammarEngine = .harperAndMacOS,
        prosodyPunctuationEnabled: Bool = true,
        codeSpeakEnabled: Bool = true,
        codeSpeakWrapBackticks: Bool = true,
        instantPasteSilentUpgrade: Bool = true
    ) {
        self.id = id
        self.name = name
        self.baseStyle = baseStyle
        self.aiMode = aiMode
        self.customPrompt = customPrompt
        self.punctuationEngine = punctuationEngine
        self.grammarEngine = grammarEngine
        self.prosodyPunctuationEnabled = prosodyPunctuationEnabled
        self.codeSpeakEnabled = codeSpeakEnabled
        self.codeSpeakWrapBackticks = codeSpeakWrapBackticks
        self.instantPasteSilentUpgrade = instantPasteSilentUpgrade
    }

    public var summaryLine: String {
        var parts: [String] = [aiMode.displayName, punctuationEngine.shortLabel]
        if grammarEngine != .off {
            parts.append(grammarEngine.shortLabel)
        }
        if codeSpeakEnabled {
            parts.append("Code Speak")
        }
        if prosodyPunctuationEnabled {
            parts.append("Prosody")
        }
        return parts.joined(separator: " · ")
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case baseStyle = "base_style"
        case aiMode = "ai_mode"
        case customPrompt = "custom_prompt"
        case punctuationEngine = "punctuation_engine"
        case grammarEngine = "grammar_engine"
        case prosodyPunctuationEnabled = "prosody_punctuation_enabled"
        case codeSpeakEnabled = "code_speak_enabled"
        case codeSpeakWrapBackticks = "code_speak_wrap_backticks"
        case instantPasteSilentUpgrade = "instant_paste_silent_upgrade"
    }

    private enum CamelCodingKeys: String, CodingKey {
        case id
        case name
        case baseStyle
        case aiMode
        case customPrompt
        case punctuationEngine
        case grammarEngine
        case prosodyPunctuationEnabled
        case codeSpeakEnabled
        case codeSpeakWrapBackticks
        case instantPasteSilentUpgrade
    }

    public init(from decoder: Decoder) throws {
        let snake = try? decoder.container(keyedBy: CodingKeys.self)
        let camel = try? decoder.container(keyedBy: CamelCodingKeys.self)
        self.init(
            id: (try? snake?.decodeIfPresent(String.self, forKey: .id))
                ?? (try? camel?.decodeIfPresent(String.self, forKey: .id))
                ?? UUID().uuidString,
            name: (try? snake?.decodeIfPresent(String.self, forKey: .name))
                ?? (try? camel?.decodeIfPresent(String.self, forKey: .name))
                ?? "Custom Style",
            baseStyle: (try? snake?.decodeIfPresent(StyleProfile.self, forKey: .baseStyle))
                ?? (try? camel?.decodeIfPresent(StyleProfile.self, forKey: .baseStyle))
                ?? .neutral,
            aiMode: (try? snake?.decodeIfPresent(CustomStyleAIMode.self, forKey: .aiMode))
                ?? (try? camel?.decodeIfPresent(CustomStyleAIMode.self, forKey: .aiMode))
                ?? .smartHybrid,
            customPrompt: (try? snake?.decodeIfPresent(String.self, forKey: .customPrompt))
                ?? (try? camel?.decodeIfPresent(String.self, forKey: .customPrompt))
                ?? "",
            punctuationEngine: (try? snake?.decodeIfPresent(LocalPunctuationEngine.self, forKey: .punctuationEngine))
                ?? (try? camel?.decodeIfPresent(LocalPunctuationEngine.self, forKey: .punctuationEngine))
                ?? .coreMLAuto,
            grammarEngine: (try? snake?.decodeIfPresent(LocalGrammarEngine.self, forKey: .grammarEngine))
                ?? (try? camel?.decodeIfPresent(LocalGrammarEngine.self, forKey: .grammarEngine))
                ?? .harperAndMacOS,
            prosodyPunctuationEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .prosodyPunctuationEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .prosodyPunctuationEnabled))
                ?? true,
            codeSpeakEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .codeSpeakEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .codeSpeakEnabled))
                ?? true,
            codeSpeakWrapBackticks: (try? snake?.decodeIfPresent(Bool.self, forKey: .codeSpeakWrapBackticks))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .codeSpeakWrapBackticks))
                ?? true,
            instantPasteSilentUpgrade: (try? snake?.decodeIfPresent(Bool.self, forKey: .instantPasteSilentUpgrade))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .instantPasteSilentUpgrade))
                ?? true
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(baseStyle, forKey: .baseStyle)
        try container.encode(aiMode, forKey: .aiMode)
        try container.encode(customPrompt, forKey: .customPrompt)
        try container.encode(punctuationEngine, forKey: .punctuationEngine)
        try container.encode(grammarEngine, forKey: .grammarEngine)
        try container.encode(prosodyPunctuationEnabled, forKey: .prosodyPunctuationEnabled)
        try container.encode(codeSpeakEnabled, forKey: .codeSpeakEnabled)
        try container.encode(codeSpeakWrapBackticks, forKey: .codeSpeakWrapBackticks)
        try container.encode(instantPasteSilentUpgrade, forKey: .instantPasteSilentUpgrade)
    }
}
