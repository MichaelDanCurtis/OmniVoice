import Foundation

/// Selects how OmniCadence restores commas, periods, and question marks locally (zero-LLM).
public enum LocalPunctuationEngine: String, CaseIterable, Codable, Equatable, Sendable {
    case off = "off"
    case fastRules = "fast_rules"
    case coreMLAuto = "coreml_auto"

    public var displayName: String {
        switch self {
        case .off:
            "Off"
        case .fastRules:
            "Fast Rules (<1 ms)"
        case .coreMLAuto:
            "CoreML ANE + Rules"
        }
    }

    public var shortLabel: String {
        switch self {
        case .off:
            "Off"
        case .fastRules:
            "Fast Rules"
        case .coreMLAuto:
            "CoreML ANE"
        }
    }

    public var detail: String {
        switch self {
        case .off:
            "Keep punctuation exactly as emitted by the speech model."
        case .fastRules:
            "Instant <1 ms zero-download comma, clause, and question-mark rules."
        case .coreMLAuto:
            "Uses the on-device Apple Neural Engine CoreML punctuation model (~8–15 ms) when downloaded, falling back seamlessly to instant rules."
        }
    }
}

/// Selects the local, zero-LLM grammar engine run on dictated text.
public enum LocalGrammarEngine: String, CaseIterable, Codable, Equatable, Sendable {
    case off = "off"
    case harperRust = "harper_rust"
    case macOSNative = "macos_native"
    case harperAndMacOS = "harper_and_macos"

    public var displayName: String {
        switch self {
        case .off:
            "Off"
        case .harperRust:
            "Harper Rust (<2 ms)"
        case .macOSNative:
            "macOS Native"
        case .harperAndMacOS:
            "Harper + macOS"
        }
    }

    public var shortLabel: String {
        switch self {
        case .off:
            "Off"
        case .harperRust:
            "Harper"
        case .macOSNative:
            "macOS"
        case .harperAndMacOS:
            "Both"
        }
    }

    public var detail: String {
        switch self {
        case .off:
            "Disable local zero-LLM grammar checking."
        case .harperRust:
            "Runs the built-in Harper Rust grammar engine inside omnivoice-engine (<2 ms, offline)."
        case .macOSNative:
            "Uses Apple's built-in NSSpellChecker grammar and spelling pass (~8 ms)."
        case .harperAndMacOS:
            "Runs Harper Rust (<2 ms) followed by macOS native grammar with Personal Dictionary guardrails."
        }
    }
}

/// User-configurable settings for local, zero-LLM voice-stream punctuation and grammar.
public struct LocalStreamPolishConfiguration: Codable, Equatable, Sendable {
    public var punctuationEngine: LocalPunctuationEngine
    public var grammarEngine: LocalGrammarEngine
    public var liveStreamPunctuationEnabled: Bool
    public var activeWindowVocabularyEnabled: Bool
    /// Per-rule overrides for Harper Rust (`harper-core`), keyed by Harper rule ID
    /// (e.g. `"AvoidCurses": true`, `"RepeatedWords": false`). Empty = curated defaults.
    public var harperRuleOverrides: [String: Bool]
    public var macOSGrammarEnabled: Bool
    public var macOSSpellingEnabled: Bool
    public var macOSAutocorrectEnabled: Bool
    public var macOSProtectCapitalizedWords: Bool
    // Spoken dictation & formatting rules
    public var selfCorrectionEnabled: Bool
    public var spokenPunctuationEnabled: Bool
    public var stripHesitationFillersEnabled: Bool
    public var collapseDoubledWordsEnabled: Bool
    public var smartListsAndBulletsEnabled: Bool
    public var introductoryAndClauseCommasEnabled: Bool
    public var autoTerminalPunctuationEnabled: Bool

    public static let defaults = LocalStreamPolishConfiguration(
        punctuationEngine: .coreMLAuto,
        grammarEngine: .harperAndMacOS,
        liveStreamPunctuationEnabled: true,
        activeWindowVocabularyEnabled: true,
        harperRuleOverrides: [:],
        macOSGrammarEnabled: true,
        macOSSpellingEnabled: true,
        macOSAutocorrectEnabled: true,
        macOSProtectCapitalizedWords: true,
        selfCorrectionEnabled: true,
        spokenPunctuationEnabled: true,
        stripHesitationFillersEnabled: true,
        collapseDoubledWordsEnabled: true,
        smartListsAndBulletsEnabled: true,
        introductoryAndClauseCommasEnabled: true,
        autoTerminalPunctuationEnabled: true
    )

    public init(
        punctuationEngine: LocalPunctuationEngine = .coreMLAuto,
        grammarEngine: LocalGrammarEngine = .harperAndMacOS,
        liveStreamPunctuationEnabled: Bool = true,
        activeWindowVocabularyEnabled: Bool = true,
        harperRuleOverrides: [String: Bool] = [:],
        macOSGrammarEnabled: Bool = true,
        macOSSpellingEnabled: Bool = true,
        macOSAutocorrectEnabled: Bool = true,
        macOSProtectCapitalizedWords: Bool = true,
        selfCorrectionEnabled: Bool = true,
        spokenPunctuationEnabled: Bool = true,
        stripHesitationFillersEnabled: Bool = true,
        collapseDoubledWordsEnabled: Bool = true,
        smartListsAndBulletsEnabled: Bool = true,
        introductoryAndClauseCommasEnabled: Bool = true,
        autoTerminalPunctuationEnabled: Bool = true
    ) {
        self.punctuationEngine = punctuationEngine
        self.grammarEngine = grammarEngine
        self.liveStreamPunctuationEnabled = liveStreamPunctuationEnabled
        self.activeWindowVocabularyEnabled = activeWindowVocabularyEnabled
        self.harperRuleOverrides = harperRuleOverrides
        self.macOSGrammarEnabled = macOSGrammarEnabled
        self.macOSSpellingEnabled = macOSSpellingEnabled
        self.macOSAutocorrectEnabled = macOSAutocorrectEnabled
        self.macOSProtectCapitalizedWords = macOSProtectCapitalizedWords
        self.selfCorrectionEnabled = selfCorrectionEnabled
        self.spokenPunctuationEnabled = spokenPunctuationEnabled
        self.stripHesitationFillersEnabled = stripHesitationFillersEnabled
        self.collapseDoubledWordsEnabled = collapseDoubledWordsEnabled
        self.smartListsAndBulletsEnabled = smartListsAndBulletsEnabled
        self.introductoryAndClauseCommasEnabled = introductoryAndClauseCommasEnabled
        self.autoTerminalPunctuationEnabled = autoTerminalPunctuationEnabled
    }

    public var customizedRuleCount: Int {
        var count = harperRuleOverrides.count
        if !macOSGrammarEnabled { count += 1 }
        if !macOSSpellingEnabled { count += 1 }
        if !macOSAutocorrectEnabled { count += 1 }
        if !macOSProtectCapitalizedWords { count += 1 }
        if !selfCorrectionEnabled { count += 1 }
        if !spokenPunctuationEnabled { count += 1 }
        if !stripHesitationFillersEnabled { count += 1 }
        if !collapseDoubledWordsEnabled { count += 1 }
        if !smartListsAndBulletsEnabled { count += 1 }
        if !introductoryAndClauseCommasEnabled { count += 1 }
        if !autoTerminalPunctuationEnabled { count += 1 }
        return count
    }

    private enum CodingKeys: String, CodingKey {
        case punctuationEngine = "punctuation_engine"
        case grammarEngine = "grammar_engine"
        case liveStreamPunctuationEnabled = "live_stream_punctuation_enabled"
        case activeWindowVocabularyEnabled = "active_window_vocabulary_enabled"
        case harperRuleOverrides = "harper_rule_overrides"
        case macOSGrammarEnabled = "macos_grammar_enabled"
        case macOSSpellingEnabled = "macos_spelling_enabled"
        case macOSAutocorrectEnabled = "macos_autocorrect_enabled"
        case macOSProtectCapitalizedWords = "macos_protect_capitalized_words"
        case selfCorrectionEnabled = "self_correction_enabled"
        case spokenPunctuationEnabled = "spoken_punctuation_enabled"
        case stripHesitationFillersEnabled = "strip_hesitation_fillers_enabled"
        case collapseDoubledWordsEnabled = "collapse_doubled_words_enabled"
        case smartListsAndBulletsEnabled = "smart_lists_and_bullets_enabled"
        case introductoryAndClauseCommasEnabled = "introductory_and_clause_commas_enabled"
        case autoTerminalPunctuationEnabled = "auto_terminal_punctuation_enabled"
    }

    private enum CamelCodingKeys: String, CodingKey {
        case punctuationEngine
        case grammarEngine
        case liveStreamPunctuationEnabled
        case activeWindowVocabularyEnabled
        case harperRuleOverrides
        case macOSGrammarEnabled
        case macOSSpellingEnabled
        case macOSAutocorrectEnabled
        case macOSProtectCapitalizedWords
        case selfCorrectionEnabled
        case spokenPunctuationEnabled
        case stripHesitationFillersEnabled
        case collapseDoubledWordsEnabled
        case smartListsAndBulletsEnabled
        case introductoryAndClauseCommasEnabled
        case autoTerminalPunctuationEnabled
    }

    /// Matches keys produced by `JSONDecoder.KeyDecodingStrategy.convertFromSnakeCase`
    /// (e.g. `"macos_grammar_enabled"` -> `"macosGrammarEnabled"`).
    private enum ConvertedSnakeCodingKeys: String, CodingKey {
        case macOSGrammarEnabled = "macosGrammarEnabled"
        case macOSSpellingEnabled = "macosSpellingEnabled"
        case macOSAutocorrectEnabled = "macosAutocorrectEnabled"
        case macOSProtectCapitalizedWords = "macosProtectCapitalizedWords"
    }

    public init(from decoder: Decoder) throws {
        let snake = try? decoder.container(keyedBy: CodingKeys.self)
        let camel = try? decoder.container(keyedBy: CamelCodingKeys.self)
        let converted = try? decoder.container(keyedBy: ConvertedSnakeCodingKeys.self)
        self.init(
            punctuationEngine: (try? snake?.decodeIfPresent(LocalPunctuationEngine.self, forKey: .punctuationEngine))
                ?? (try? camel?.decodeIfPresent(LocalPunctuationEngine.self, forKey: .punctuationEngine))
                ?? Self.defaults.punctuationEngine,
            grammarEngine: (try? snake?.decodeIfPresent(LocalGrammarEngine.self, forKey: .grammarEngine))
                ?? (try? camel?.decodeIfPresent(LocalGrammarEngine.self, forKey: .grammarEngine))
                ?? Self.defaults.grammarEngine,
            liveStreamPunctuationEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .liveStreamPunctuationEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .liveStreamPunctuationEnabled))
                ?? Self.defaults.liveStreamPunctuationEnabled,
            activeWindowVocabularyEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .activeWindowVocabularyEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .activeWindowVocabularyEnabled))
                ?? Self.defaults.activeWindowVocabularyEnabled,
            harperRuleOverrides: (try? snake?.decodeIfPresent([String: Bool].self, forKey: .harperRuleOverrides))
                ?? (try? camel?.decodeIfPresent([String: Bool].self, forKey: .harperRuleOverrides))
                ?? Self.defaults.harperRuleOverrides,
            macOSGrammarEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .macOSGrammarEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .macOSGrammarEnabled))
                ?? (try? converted?.decodeIfPresent(Bool.self, forKey: .macOSGrammarEnabled))
                ?? Self.defaults.macOSGrammarEnabled,
            macOSSpellingEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .macOSSpellingEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .macOSSpellingEnabled))
                ?? (try? converted?.decodeIfPresent(Bool.self, forKey: .macOSSpellingEnabled))
                ?? Self.defaults.macOSSpellingEnabled,
            macOSAutocorrectEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .macOSAutocorrectEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .macOSAutocorrectEnabled))
                ?? (try? converted?.decodeIfPresent(Bool.self, forKey: .macOSAutocorrectEnabled))
                ?? Self.defaults.macOSAutocorrectEnabled,
            macOSProtectCapitalizedWords: (try? snake?.decodeIfPresent(Bool.self, forKey: .macOSProtectCapitalizedWords))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .macOSProtectCapitalizedWords))
                ?? (try? converted?.decodeIfPresent(Bool.self, forKey: .macOSProtectCapitalizedWords))
                ?? Self.defaults.macOSProtectCapitalizedWords,
            selfCorrectionEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .selfCorrectionEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .selfCorrectionEnabled))
                ?? Self.defaults.selfCorrectionEnabled,
            spokenPunctuationEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .spokenPunctuationEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .spokenPunctuationEnabled))
                ?? Self.defaults.spokenPunctuationEnabled,
            stripHesitationFillersEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .stripHesitationFillersEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .stripHesitationFillersEnabled))
                ?? Self.defaults.stripHesitationFillersEnabled,
            collapseDoubledWordsEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .collapseDoubledWordsEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .collapseDoubledWordsEnabled))
                ?? Self.defaults.collapseDoubledWordsEnabled,
            smartListsAndBulletsEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .smartListsAndBulletsEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .smartListsAndBulletsEnabled))
                ?? Self.defaults.smartListsAndBulletsEnabled,
            introductoryAndClauseCommasEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .introductoryAndClauseCommasEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .introductoryAndClauseCommasEnabled))
                ?? Self.defaults.introductoryAndClauseCommasEnabled,
            autoTerminalPunctuationEnabled: (try? snake?.decodeIfPresent(Bool.self, forKey: .autoTerminalPunctuationEnabled))
                ?? (try? camel?.decodeIfPresent(Bool.self, forKey: .autoTerminalPunctuationEnabled))
                ?? Self.defaults.autoTerminalPunctuationEnabled
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(punctuationEngine, forKey: .punctuationEngine)
        try container.encode(grammarEngine, forKey: .grammarEngine)
        try container.encode(liveStreamPunctuationEnabled, forKey: .liveStreamPunctuationEnabled)
        try container.encode(activeWindowVocabularyEnabled, forKey: .activeWindowVocabularyEnabled)
        try container.encode(harperRuleOverrides, forKey: .harperRuleOverrides)
        try container.encode(macOSGrammarEnabled, forKey: .macOSGrammarEnabled)
        try container.encode(macOSSpellingEnabled, forKey: .macOSSpellingEnabled)
        try container.encode(macOSAutocorrectEnabled, forKey: .macOSAutocorrectEnabled)
        try container.encode(macOSProtectCapitalizedWords, forKey: .macOSProtectCapitalizedWords)
        try container.encode(selfCorrectionEnabled, forKey: .selfCorrectionEnabled)
        try container.encode(spokenPunctuationEnabled, forKey: .spokenPunctuationEnabled)
        try container.encode(stripHesitationFillersEnabled, forKey: .stripHesitationFillersEnabled)
        try container.encode(collapseDoubledWordsEnabled, forKey: .collapseDoubledWordsEnabled)
        try container.encode(smartListsAndBulletsEnabled, forKey: .smartListsAndBulletsEnabled)
        try container.encode(introductoryAndClauseCommasEnabled, forKey: .introductoryAndClauseCommasEnabled)
        try container.encode(autoTerminalPunctuationEnabled, forKey: .autoTerminalPunctuationEnabled)
    }
}

/// Sub-millisecond, zero-download deterministic voice-stream punctuator.
///
/// Designed to run safely both on live streaming partials (`isFinal: false`)
/// and on finalized dictation (`isFinal: true`):
/// - Inserts commas after sentence-initial introductory markers ("Well,", "However,", "For example,", …)
/// - Inserts commas before independent-clause conjunctions ("... , but I ...", "... , so we ...", "... , and then ...")
/// - Detects natural English questions and applies `?` on finalized sentences
/// - Normalizes standalone `I` and sentence-start capitalization without altering any spoken words.
public enum StreamPunctuator {
    private static let introductoryMultiWord: [String] = [
        "on the other hand",
        "by the way",
        "for example",
        "for instance",
        "in addition",
        "in general",
        "in fact",
        "of course",
        "as a result",
        "at the same time",
        "after all",
        "to be honest",
        "first of all",
    ]

    private static let introductorySingleWord: [String] = [
        "however",
        "actually",
        "honestly",
        "basically",
        "meanwhile",
        "fortunately",
        "unfortunately",
        "finally",
        "overall",
        "instead",
        "otherwise",
        "therefore",
        "furthermore",
        "moreover",
        "anyway",
        "well",
        "first",
        "second",
        "third",
    ]

    private static let clauseSubjectPronouns: Set<String> = [
        "i", "i'm", "i've", "i'll", "i'd", "i’m", "i’ve", "i’ll", "i’d",
        "we", "we're", "we've", "we'll", "we'd",
        "you", "you're", "you've", "you'll", "you'd",
        "they", "they're", "they've", "they'll", "they'd",
        "he", "he's", "she", "she's", "it", "it's", "there", "that", "this",
    ]

    private static let questionStartersMulti: [String] = [
        "is there", "are there", "is it", "is this", "is that",
        "are we", "are you", "can we", "can you", "can i",
        "could we", "could you", "could i", "would you", "would it", "would we",
        "do you", "do we", "does it", "does this", "does that",
        "did you", "did we", "did it", "will it", "will you", "will we",
        "should we", "should i", "should it", "have you", "have we", "has it",
        "what's", "what is", "what are", "what do", "what does", "what did", "what would", "what should",
        "where's", "where is", "where are", "where do", "where did",
        "when's", "when is", "when are", "when do", "when did", "when will",
        "why is", "why are", "why do", "why does", "why did", "why would",
        "how do", "how does", "how did", "how is", "how are", "how can", "how would", "how much", "how many",
        "who is", "who are", "who did", "who can", "which one", "which is",
    ]

    private static let standaloneIRegex = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])i(?=(?:['’](?:m|ve|ll|d)\b|\b))"#,
        options: []
    )

    private static let sentenceStartRegex = try! NSRegularExpression(
        pattern: #"(^|[.!?]\s+|\n\s*)([a-z])"#,
        options: []
    )

    private static let nonListIdiomNouns: Set<String> = [
        "time", "times", "place", "places", "floor", "floors", "half", "halves",
        "part", "parts", "day", "days", "week", "weeks", "month", "months",
        "year", "years", "hand", "hands", "step", "steps", "thing", "things",
        "person", "people", "one", "ones", "round", "rounds", "base", "class",
        "grade", "level", "stage", "phase", "draft", "version", "attempt", "try",
        "chance", "choice", "option", "thought", "thoughts", "impression",
        "glance", "sight", "shot", "pass", "run", "look", "word", "line",
        "page", "chapter", "section", "aid", "wind", "name", "language",
        "nature", "opinion", "guess", "rate", "degree", "order", "quarter",
        "gear", "amendment", "century", "street", "avenue",
    ]

    private static let ordinalDisallowedPrecedingWords: Set<String> = [
        "the", "a", "an", "my", "our", "your", "his", "her", "its", "their",
        "this", "that", "these", "those", "at", "in", "for", "of", "on", "to",
        "by", "from", "as", "into", "every", "each", "very", "per", "last",
        "next", "another", "one", "two", "three", "split", "half", "just",
        "only", "wait", "hold", "give", "take",
    ]

    private static let explicitDisallowedPrecedingWords: Set<String> = [
        "the", "a", "an", "this", "that", "my", "our", "your", "is", "was",
        "are", "were", "be", "been", "in", "on", "at", "of", "to", "for",
        "from", "by", "with", "after", "before", "during", "skip", "finish",
        "complete", "repeat", "say", "said", "saying", "says",
    ]

    private static let bulletDirectiveDisallowedPrecedingWords: Set<String> = [
        "say", "said", "saying", "says", "call", "called", "like", "mean", "means",
    ]

    private static let cardinalDisallowedFollowingWords: Set<String> = [
        "time", "times", "minute", "minutes", "second", "seconds", "hour", "hours",
        "day", "days", "week", "weeks", "month", "months", "year", "years",
        "percent", "hundred", "thousand", "million", "billion", "dollar", "dollars",
        "more", "less", "of", "or", "to", "in", "out", "step", "steps", "way", "ways",
        "thing", "things", "person", "people", "reason", "reasons", "other", "another",
        "side", "hand", "part", "half", "quarter", "third", "fourth",
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    ]

    private static let ordinalValueMap: [String: Int] = [
        "first": 1, "firstly": 1,
        "second": 2, "secondly": 2,
        "third": 3, "thirdly": 3,
        "fourth": 4, "fourthly": 4,
        "fifth": 5, "fifthly": 5,
        "sixth": 6, "sixthly": 6,
        "seventh": 7, "seventhly": 7,
        "eighth": 8, "eighthly": 8,
        "ninth": 9, "ninthly": 9,
        "tenth": 10, "tenthly": 10,
    ]

    private static let spokenNumberValueMap: [String: Int] = [
        "one": 1, "1": 1,
        "two": 2, "2": 2,
        "three": 3, "3": 3,
        "four": 4, "4": 4,
        "five": 5, "5": 5,
        "six": 6, "6": 6,
        "seven": 7, "7": 7,
        "eight": 8, "8": 8,
        "nine": 9, "9": 9,
        "ten": 10, "10": 10,
    ]

    private static let bulletDirectiveRegex = try! NSRegularExpression(
        pattern: #"(?:^|[.!?][ \t]+|\n[ \t]*|,[ \t]+)((?:(?:make|create|start|use|write|give[ \t]+me|turn[ \t]+(?:this|these|it)[ \t]+into)[ \t]+(?:a[ \t]+)?(?:bullet(?:ed)?[ \t]+(?:points|list)|bullets))|(?:(?:as|in)[ \t]+bullet[ \t]+points)|(?:bullet(?:ed)?[ \t]+(?:points|list)))([,:\-—]|\.(?=[ \t]))?[ \t]+"#,
        options: [.caseInsensitive]
    )

    private static let listMarkerRegex = try! NSRegularExpression(
        pattern: #"(?:\b(and)[ \t]+)?(?:(?:\b(bullet(?:[ \t]+point)?)[ \t]+)?(?:\b(firstly|secondly|thirdly|fourthly|fifthly|sixthly|seventhly|eighthly|ninthly|tenthly|first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth)\b|\b(number|step|item)[ \t]+(one|two|three|four|five|six|seven|eight|nine|ten|10|[1-9])\b|\b(one|two|three|four|five|six|seven|eight|nine|ten)\b)|\b((?:next[ \t]+|another[ \t]+)?bullet(?:[ \t]+point)?)\b)([,:\-—]|\.(?=[ \t]))?[ \t]+"#,
        options: [.caseInsensitive]
    )

    private static let introductoryRegexes: [NSRegularExpression] = {
        let ordinalGuard = nonListIdiomNouns.sorted().joined(separator: "|")
        let all = introductoryMultiWord + introductorySingleWord
        return all.map { phrase in
            let escaped = NSRegularExpression.escapedPattern(for: phrase)
                .replacingOccurrences(of: "\\ ", with: "\\s+")
            // Match at start of string or after sentence break, only when NOT already followed by punctuation
            // and followed by at least two words (so "Well done" or bare "Okay" stays clean).
            // For "first" / "second" / "third", skip non-list idioms like "first time", "second floor".
            let guardLookahead: String
            if phrase == "first" || phrase == "second" || phrase == "third" {
                guardLookahead = "(?!(?:" + ordinalGuard + ")\\b)"
            } else {
                guardLookahead = ""
            }
            let pattern = #"(^|[.!?]\s+|\n\s*)("# + escaped + #")(\s+"# + guardLookahead + #"(?=[A-Za-z0-9'’"]+\s+[A-Za-z0-9'’"]+))"#
            return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        }
    }()

    public static func punctuate(
        _ raw: String,
        isFinal: Bool,
        applyCommas: Bool = true,
        applyLists: Bool = true,
        applyTerminalPunctuation: Bool = true
    ) -> String {
        var text = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
        guard !text.isEmpty else { return "" }

        // 1. Standalone "i" -> "I"
        text = standaloneIRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(location: 0, length: (text as NSString).length),
            withTemplate: "I"
        )

        if applyCommas {
            // 2. Sentence-initial introductory commas ("However we..." -> "However, we...")
            for regex in introductoryRegexes {
                let ns = text as NSString
                text = regex.stringByReplacingMatches(
                    in: text,
                    options: [],
                    range: NSRange(location: 0, length: ns.length),
                    withTemplate: "$1$2,$3"
                )
            }

            // 3. Independent-clause coordinating commas ("... but I ...", "... so we ...", "... and then ...")
            text = insertCoordinatingClauseCommas(in: text)
        }

        // 4. Sentence-start capitalization
        text = capitalizeSentenceStarts(in: text)

        // 5. Final punctuation (`.`, `?`) and spoken numbered/bullet list formatting only when finalized
        if isFinal {
            if applyTerminalPunctuation {
                text = applyFinalSentencePunctuation(in: text)
            }
            if applyLists {
                text = formatNumberedLists(text)
            }
        }

        // Clean spacing around punctuation (preserving intentional newlines from numbered lists)
        text = text
            .replacingOccurrences(of: #"[ \t]+([,.;:!?])"#, with: "$1", options: .regularExpression)
            .replacingOccurrences(of: #",{2,}"#, with: ",", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return text
    }

    private enum ListMarkerFamily: Equatable {
        case ordinal
        case number
        case step
        case item
        case cardinal
        case bullet
    }

    private struct ListMarkerCandidate {
        let family: ListMarkerFamily
        let ordinalValue: Int
        let signalsBullet: Bool
        let markerStart: String.Index
        let bodyStart: String.Index
    }

    /// Converts spoken sequential lists ("First ... Second ... Third ...",
    /// "One, ... Two ... Three ... Four ...", "Number one ... Number two ...",
    /// "Step one ... Step two ...", "Item one ... Item two ...") into clean newline-separated
    /// `1. ...`, `2. ...`, `3. ...` items in <1 ms (zero-LLM).
    ///
    /// Also supports spoken bullet lists:
    /// - Lead-in cue ("Make bullet points. Number one ... Number two ...",
    ///   "Make bullet points, bullet point number one ... number two ... number three ...",
    ///   "Bullet points: one, ... two, ... three, ...") emits `- ...` Markdown bullets.
    /// - Repeated explicit bullet markers ("Bullet point milk. Bullet point eggs.") emit `- ...`.
    ///
    /// Strict guardrails:
    /// - Requires at least 2 sequential items starting at 1 (`1, 2, [3, ...]`) in the same family
    ///   (or >=2 repeated explicit `bullet point` markers) with non-empty bodies.
    /// - Bare cardinals (`One ... Two ... Three ...`) require sentence/clause boundaries and
    ///   reject quantity/unit idioms ("One day ... Two weeks ...").
    /// - Never triggers on a single marker ("First, let's check the logs."), out-of-order markers,
    ///   meta-discussion ("say make bullet points..."), or non-list idioms ("first time ...").
    public static func formatNumberedLists(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }

        // Detect optional spoken bullet-list directive ("make bullet points", "bullet list", …)
        var working = trimmed
        var bulletModeRequested = false
        var directiveCutOffset: String.Index?

        let initialNS = working as NSString
        if let directiveMatch = bulletDirectiveRegex.firstMatch(
            in: working,
            options: [],
            range: NSRange(location: 0, length: initialNS.length)
        ),
           let phraseRange = Range(directiveMatch.range(at: 1), in: working),
           let fullDirectiveRange = Range(directiveMatch.range, in: working)
        {
            let prevBeforeDirective = precedingWordBefore(phraseRange.lowerBound, in: working)
            let isMetaQuote = prevBeforeDirective.map { bulletDirectiveDisallowedPrecedingWords.contains($0) } ?? false
            if !isMetaQuote {
                bulletModeRequested = true
                directiveCutOffset = phraseRange.lowerBound
                // Remove only the directive phrase + its trailing delimiter/spaces, keeping any
                // preceding sentence punctuation intact so the first list item starts on a clean boundary.
                let removeRange = phraseRange.lowerBound..<fullDirectiveRange.upperBound
                working.removeSubrange(removeRange)
            }
        }

        let ns = working as NSString
        let matches = listMarkerRegex.matches(
            in: working,
            options: [],
            range: NSRange(location: 0, length: ns.length)
        )
        guard matches.count >= 2 else { return text }

        var candidates: [ListMarkerCandidate] = []
        candidates.reserveCapacity(matches.count)

        for match in matches {
            guard let fullRange = Range(match.range, in: working) else { continue }

            let hasAndPrefix = match.range(at: 1).location != NSNotFound
            let bulletPrefixRange = match.range(at: 2)
            let ordinalRange = match.range(at: 3)
            let explicitPrefixRange = match.range(at: 4)
            let explicitNumberRange = match.range(at: 5)
            let cardinalRange = match.range(at: 6)
            let standaloneBulletRange = match.range(at: 7)
            let delimiterRange = match.range(at: 8)
            let hasExplicitDelimiter = delimiterRange.location != NSNotFound
            let hasBulletPrefix = bulletPrefixRange.location != NSNotFound

            let family: ListMarkerFamily
            let ordinalValue: Int
            let keywordRange: NSRange
            var isLyOrdinal = false
            var signalsBullet = hasBulletPrefix

            if ordinalRange.location != NSNotFound {
                let word = ns.substring(with: ordinalRange).lowercased()
                guard let value = ordinalValueMap[word] else { continue }
                family = .ordinal
                ordinalValue = value
                keywordRange = hasBulletPrefix ? bulletPrefixRange : ordinalRange
                isLyOrdinal = word.hasSuffix("ly")
            } else if explicitPrefixRange.location != NSNotFound,
                      explicitNumberRange.location != NSNotFound
            {
                let prefix = ns.substring(with: explicitPrefixRange).lowercased()
                let numWord = ns.substring(with: explicitNumberRange).lowercased()
                guard let value = spokenNumberValueMap[numWord] else { continue }
                switch prefix {
                case "number": family = .number
                case "step": family = .step
                case "item": family = .item
                default: continue
                }
                ordinalValue = value
                keywordRange = hasBulletPrefix ? bulletPrefixRange : explicitPrefixRange
            } else if cardinalRange.location != NSNotFound {
                let word = ns.substring(with: cardinalRange).lowercased()
                guard let value = spokenNumberValueMap[word] else { continue }
                family = .cardinal
                ordinalValue = value
                keywordRange = hasBulletPrefix ? bulletPrefixRange : cardinalRange
            } else if standaloneBulletRange.location != NSNotFound {
                family = .bullet
                ordinalValue = 0
                keywordRange = standaloneBulletRange
                signalsBullet = true
            } else {
                continue
            }

            // Only absorb a leading "and " for items 2..10 (or subsequent standalone bullets).
            let markerStart: String.Index
            if hasAndPrefix && (ordinalValue == 1) {
                guard let kwStart = Range(keywordRange, in: working)?.lowerBound else { continue }
                markerStart = kwStart
            } else {
                markerStart = fullRange.lowerBound
            }
            let bodyStart = fullRange.upperBound
            guard bodyStart < working.endIndex else { continue }

            // Guardrail 1: Check preceding word / boundary
            let prevWord = precedingWordBefore(markerStart, in: working)
            switch family {
            case .ordinal:
                if let prevWord, ordinalDisallowedPrecedingWords.contains(prevWord) { continue }
            case .number, .step, .item, .bullet:
                if let prevWord, explicitDisallowedPrecedingWords.contains(prevWord) { continue }
            case .cardinal:
                // Bare spoken cardinals ("One, ... Two ... Three ...") MUST sit on a boundary,
                // never mid-sentence after normal words like "give numbers one, two, three".
                if !hasBulletPrefix {
                    if prevWord != nil { continue }
                    let boundary = precedingBoundaryChar(before: markerStart, in: working)
                    if !hasExplicitDelimiter {
                        // Without a trailing comma/colon/dash/period ("Two magic poof ..."),
                        // require a strict sentence/utterance start boundary.
                        let isSentenceStart = (boundary == nil)
                            || (boundary.map { ".!?\n:;".contains($0) } ?? false)
                        if !isSentenceStart { continue }
                        if let nextWord = firstWordStartingAt(bodyStart, in: working),
                           cardinalDisallowedFollowingWords.contains(nextWord)
                        {
                            continue
                        }
                    }
                } else if let prevWord, explicitDisallowedPrecedingWords.contains(prevWord) {
                    continue
                }
            }

            // Guardrail 2: For bare ordinals (without comma/colon/dash and not -ly),
            // reject common non-list idioms ("first time", "second floor", "first step", etc.)
            if family == .ordinal && !hasExplicitDelimiter && !isLyOrdinal && !hasBulletPrefix {
                if let nextWord = firstWordStartingAt(bodyStart, in: working),
                   nonListIdiomNouns.contains(nextWord)
                {
                    continue
                }
            }

            candidates.append(ListMarkerCandidate(
                family: family,
                ordinalValue: ordinalValue,
                signalsBullet: signalsBullet,
                markerStart: markerStart,
                bodyStart: bodyStart
            ))
        }

        guard candidates.count >= 2 else { return text }

        // Path A: Sequential numbered/ordinal/cardinal list (`1, 2, [3, ...]`), rendered as
        // Markdown bullets `- ` if bullet mode was requested or any marker said "bullet point".
        for startIndex in candidates.indices {
            let first = candidates[startIndex]
            guard first.family != .bullet, first.ordinalValue == 1 else { continue }

            // Guardrail 3: Reject if an out-of-order marker of the same family (>= 2) appeared before item 1.
            let hasEarlierHigherMarker = candidates[..<startIndex].contains {
                $0.family == first.family && $0.ordinalValue >= 2
            }
            if hasEarlierHigherMarker {
                continue
            }

            var chain: [ListMarkerCandidate] = [first]
            var expected = 2

            for idx in (startIndex + 1)..<candidates.count {
                let candidate = candidates[idx]
                // Allow mixing `bullet point number one ... number two ...` or `bullet point one ... two ...`
                let familyCompatible = candidate.family == first.family
                    || (first.signalsBullet && (candidate.family == .number || candidate.family == .cardinal) && (first.family == .number || first.family == .cardinal))
                guard familyCompatible else { continue }
                if candidate.ordinalValue == expected {
                    let prev = chain[chain.count - 1]
                    let segment = cleanedItemBody(
                        String(working[prev.bodyStart..<candidate.markerStart]),
                        isLastItem: false
                    )
                    if !segment.isEmpty {
                        chain.append(candidate)
                        expected += 1
                    }
                }
            }

            guard chain.count >= 2 else { continue }
            let finalBody = cleanedItemBody(
                String(working[chain[chain.count - 1].bodyStart..<working.endIndex]),
                isLastItem: true
            )
            guard !finalBody.isEmpty else { continue }

            let useBullets = bulletModeRequested || chain.contains(where: \.signalsBullet)
            return renderList(chain: chain, in: working, useBullets: useBullets, directiveCutOffset: directiveCutOffset)
        }

        // Path B: Repeated explicit standalone bullet markers ("Bullet point milk. Bullet point eggs.")
        let bulletCandidates = candidates.filter { $0.family == .bullet }
        if bulletCandidates.count >= 2 {
            var validBullets: [ListMarkerCandidate] = []
            for idx in bulletCandidates.indices {
                let current = bulletCandidates[idx]
                let endIdx = (idx + 1 < bulletCandidates.count) ? bulletCandidates[idx + 1].markerStart : working.endIndex
                let seg = cleanedItemBody(
                    String(working[current.bodyStart..<endIdx]),
                    isLastItem: idx + 1 == bulletCandidates.count
                )
                if !seg.isEmpty {
                    validBullets.append(current)
                }
            }
            if validBullets.count >= 2 {
                return renderList(chain: validBullets, in: working, useBullets: true, directiveCutOffset: directiveCutOffset)
            }
        }

        return text
    }

    private static func renderList(
        chain: [ListMarkerCandidate],
        in working: String,
        useBullets: Bool,
        directiveCutOffset: String.Index?
    ) -> String {
        var lines: [String] = []
        let leadEnd = min(chain[0].markerStart, directiveCutOffset ?? chain[0].markerStart)
        var leadIn = String(working[..<leadEnd])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !leadIn.isEmpty {
            if leadIn.hasSuffix(",") || leadIn.hasSuffix(";") {
                leadIn = String(leadIn.dropLast()).trimmingCharacters(in: .whitespaces) + ":"
            }
            lines.append(leadIn)
        }

        for (idx, marker) in chain.enumerated() {
            let isLast = (idx == chain.count - 1)
            let endIndex = isLast ? working.endIndex : chain[idx + 1].markerStart
            let body = cleanedItemBody(String(working[marker.bodyStart..<endIndex]), isLastItem: isLast)
            let capitalized = capitalizeListItemStart(body)
            if useBullets {
                lines.append("- \(capitalized)")
            } else {
                lines.append("\(idx + 1). \(capitalized)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private static func precedingBoundaryChar(before index: String.Index, in text: String) -> Character? {
        var cursor = index
        while cursor > text.startIndex {
            let prev = text.index(before: cursor)
            if text[prev] == " " || text[prev] == "\t" {
                cursor = prev
            } else {
                return text[prev]
            }
        }
        return nil
    }

    private static func precedingWordBefore(_ index: String.Index, in text: String) -> String? {
        var cursor = index
        while cursor > text.startIndex {
            let prev = text.index(before: cursor)
            if text[prev] == " " || text[prev] == "\t" {
                cursor = prev
            } else {
                break
            }
        }
        guard cursor > text.startIndex else { return nil }
        let lastChar = text[text.index(before: cursor)]
        // Sentence or clause boundary immediately before the marker
        if "\n.!?:;,—-".contains(lastChar) {
            return nil
        }
        var wordStart = cursor
        while wordStart > text.startIndex {
            let prev = text.index(before: wordStart)
            if text[prev].isWhitespace {
                break
            }
            wordStart = prev
        }
        let word = String(text[wordStart..<cursor])
            .trimmingCharacters(in: .punctuationCharacters)
            .lowercased()
        return word.isEmpty ? nil : word
    }

    private static func firstWordStartingAt(_ index: String.Index, in text: String) -> String? {
        var cursor = index
        while cursor < text.endIndex && text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex else { return nil }
        var wordEnd = cursor
        while wordEnd < text.endIndex && !text[wordEnd].isWhitespace {
            wordEnd = text.index(after: wordEnd)
        }
        let word = String(text[cursor..<wordEnd])
            .trimmingCharacters(in: .punctuationCharacters)
            .lowercased()
        return word.isEmpty ? nil : word
    }

    private static func cleanedItemBody(_ raw: String, isLastItem: Bool) -> String {
        var body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = body.first, ",:-—;".contains(first) {
            body = String(body.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !isLastItem {
            while let last = body.last, ",;".contains(last) {
                body = String(body.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return body
    }

    private static func capitalizeListItemStart(_ body: String) -> String {
        guard let firstChar = body.first, firstChar.isLowercase else { return body }
        // Preserve intentional lowercase-start brand words like "iPhone" / "macOS" / "iOS"
        let firstWord = body.prefix(while: { !$0.isWhitespace })
        if firstWord.dropFirst().contains(where: \.isUppercase) {
            return body
        }
        return firstChar.uppercased() + body.dropFirst()
    }

    private static func insertCoordinatingClauseCommas(in text: String) -> String {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard words.count >= 6 else { return text }

        var out = words
        var wordsSinceBreak = 0

        for idx in 0..<out.count {
            let token = out[idx]
            let lower = token.lowercased().trimmingCharacters(in: .punctuationCharacters)

            if idx >= 4, wordsSinceBreak >= 4, idx + 1 < out.count {
                let prev = out[idx - 1]
                let prevHasPunct = prev.last.map { ",.;:!?-—".contains($0) } ?? false
                let nextLower = out[idx + 1].lowercased().trimmingCharacters(in: .punctuationCharacters)

                let shouldInsertComma: Bool
                if !prevHasPunct {
                    if (lower == "but" || lower == "so") && clauseSubjectPronouns.contains(nextLower) {
                        shouldInsertComma = true
                    } else if lower == "and" && nextLower == "then" {
                        shouldInsertComma = true
                    } else if lower == "however" || lower == "although" || lower == "whereas" {
                        shouldInsertComma = true
                    } else {
                        shouldInsertComma = false
                    }
                } else {
                    shouldInsertComma = false
                }

                if shouldInsertComma {
                    out[idx - 1] = prev + ","
                    wordsSinceBreak = 0
                }
            }

            if let last = out[idx].last, ",.;:!?".contains(last) {
                wordsSinceBreak = 0
            } else {
                wordsSinceBreak += 1
            }
        }

        return out.joined(separator: " ")
    }

    private static func capitalizeSentenceStarts(in text: String) -> String {
        let ns = text as NSString
        let matches = sentenceStartRegex.matches(in: text, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        var mutable = ns
        for match in matches.reversed() {
            let letterRange = match.range(at: 2)
            let upper = mutable.substring(with: letterRange).uppercased()
            mutable = mutable.replacingCharacters(in: letterRange, with: upper) as NSString
        }
        return mutable as String
    }

    private static func applyFinalSentencePunctuation(in text: String) -> String {
        guard !text.isEmpty else { return text }
        // Inspect only the final sentence after the last `. ! ? \n`
        let lastSentence: String
        if let range = text.range(of: #"[.!?]\s+|\n"#, options: [.regularExpression, .backwards]) {
            lastSentence = String(text[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            lastSentence = text
        }
        guard !lastSentence.isEmpty else { return text }

        let wordCount = lastSentence.split(whereSeparator: { $0.isWhitespace }).count
        let looksLikeQuestion = isLikelyQuestion(lastSentence)

        if let last = text.last {
            if last == "." && looksLikeQuestion {
                return String(text.dropLast()) + "?"
            }
            if ".!?:;\"'”’)]}".contains(last) {
                return text
            }
        }

        if looksLikeQuestion && wordCount >= 2 {
            return text + "?"
        }
        if wordCount >= 3 {
            return text + "."
        }
        return text
    }

    private static func isLikelyQuestion(_ sentence: String) -> Bool {
        var cleaned = sentence
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!?,;:"))
        // Strip leading conversational fillers/markers before checking question opener
        for lead in ["well,", "so,", "okay,", "ok,", "hey,", "actually,", "also,", "and ", "so ", "well "] {
            if cleaned.hasPrefix(lead) {
                cleaned = String(cleaned.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        for starter in questionStartersMulti {
            if cleaned == starter || cleaned.hasPrefix(starter + " ") {
                return true
            }
        }
        return false
    }

    // MARK: - Smart Spoken "dot" Joining (App Bundles, Domains, Filenames, Versions, Code Members)

    private static let spokenDotExtensions: Set<String> = [
        "app", "com", "org", "net", "io", "ai", "dev", "co", "edu", "gov", "me", "gg", "xyz",
        "tools", "cloud", "tech", "site", "info", "us", "uk", "ca", "de", "jp",
        "swift", "rs", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rb", "go", "java", "kt",
        "c", "h", "cpp", "hpp", "cs", "php", "json", "jsonc", "yaml", "yml", "toml", "xml",
        "md", "txt", "rtf", "html", "htm", "css", "scss", "sql", "sh", "zsh", "bash",
        "log", "csv", "tsv", "pdf", "png", "jpg", "jpeg", "webp", "svg", "gif",
        "mp3", "mp4", "mov", "wav", "m4a", "zip", "tar", "gz", "dmg", "pkg", "ipa", "apk",
        "scrawl", "plist", "db", "sqlite", "lock", "xcodeproj", "xcworkspace",
        "mlmodelc", "mlpackage", "framework", "bundle", "dylib", "so", "exe", "dll",
        "local", "example", "bak", "tmp",
    ]

    private static let spokenDotHiddenFiles: Set<String> = [
        "env", "gitignore", "gitmodules", "zshrc", "bashrc", "npmrc", "eslintrc", "prettierrc",
        "ds_store", "swiftlint", "editorconfig", "dockerignore", "claude", "gemini", "codex",
    ]

    private static let spokenDotProseLeftBlocklist: Set<String> = [
        "a", "an", "the", "this", "that", "one", "some", "any", "every", "no", "my", "your",
        "polka", "red", "blue", "green", "black", "white", "yellow", "orange", "purple", "pink",
        "little", "small", "tiny", "big", "large", "single", "extra", "just", "with", "put",
        "add", "draw", "see", "like", "is", "are", "was", "were", "be", "to", "of", "in", "on", "for",
        "edit", "open", "check", "read", "delete", "remove", "create", "update", "modify",
        "inspect", "view", "save", "copy", "move", "show", "run", "use", "and", "or",
    ]

    private static let spokenDotCodeOwners: Set<String> = [
        "self", "super", "this", "console", "window", "document", "process", "math", "json",
        "object", "array", "string", "number", "date", "filemanager", "userdefaults", "nsworkspace",
        "nsapp", "urlsession", "task", "dispatchqueue", "swift", "cargo", "git", "npm", "pnpm",
    ]

    private static let spokenDotProseRightStopwords: Set<String> = [
        "a", "an", "the", "and", "or", "but", "so", "if", "is", "are", "was", "were", "be",
        "to", "of", "in", "on", "at", "for", "with", "from", "by", "about", "between", "there",
        "here", "it", "that", "this", "not", "no", "yes", "you", "your", "my", "our", "their",
    ]

    /// Converts spoken `"dot"` into literal `.` with zero spaces when joining app names,
    /// domains, filenames, versions/IPs, dotfiles, or code member accesses — while preserving
    /// natural English phrases like `"polka dot"` or `"a red dot on the screen"`.
    public static func applySpokenDots(_ text: String) -> String {
        let lower = text.lowercased()
        guard lower.contains("dot") else { return text }

        var tokens = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 2 else { return text }

        // Pass 1: Right-to-left join for `X dot Y` (handles chained domains & IPs like `fuego dot curtishome dot org` and `127 dot 0 dot 0 dot 1`)
        var changed = true
        var guardPasses = 0
        while changed && guardPasses < 6 {
            changed = false
            guardPasses += 1
            var idx = tokens.count - 2
            while idx >= 1 {
                let midBare = tokens[idx].trimmingCharacters(in: CharacterSet(charactersIn: ",")).lowercased()
                if midBare == "dot" {
                    let left = tokens[idx - 1]
                    let right = tokens[idx + 1]
                    if let joined = joinSpokenDotPair(left: left, right: right) {
                        tokens[idx - 1] = joined
                        tokens.remove(at: idx + 1)
                        tokens.remove(at: idx)
                        changed = true
                        idx = min(idx - 1, tokens.count - 2)
                        continue
                    }
                }
                idx -= 1
            }
        }

        // Pass 2: Leading dotfiles like `dot env` -> `.env`, `dot gitignore` -> `.gitignore`
        var out: [String] = []
        var i = 0
        while i < tokens.count {
            if i + 1 < tokens.count, tokens[i].lowercased() == "dot" {
                let (rightCore, rightTrail) = splitTrailingPunctuation(tokens[i + 1])
                if spokenDotHiddenFiles.contains(rightCore.lowercased()) {
                    let prevBare = out.last?.trimmingCharacters(in: CharacterSet(charactersIn: ",.;:!?")).lowercased() ?? ""
                    if prevBare != "polka" && prevBare != "red" && prevBare != "blue" {
                        out.append(".\(rightCore.lowercased())\(rightTrail)")
                        i += 2
                        continue
                    }
                }
            }
            out.append(tokens[i])
            i += 1
        }

        return out.joined(separator: " ")
    }

    // MARK: - Spoken Quotation Marks

    private static let pairedSingleQuoteRegex = try! NSRegularExpression(
        pattern: #"(?<!\b(?:a|an|the|this|that|my|no|do|use|add|make|put|with|without|about)\s)\b(?:(?:open|begin|start)\s+)?single\s+quotes?[,.;:\s]+(.+?)[,;\s]*(?:close|end)\s+single\s+quotes?\b"#,
        options: [.caseInsensitive]
    )
    private static let pairedExplicitDoubleQuoteRegex = try! NSRegularExpression(
        pattern: #"(?<!\b(?:a|an|the|this|that|my|no|do|use|add|make|put|with|without|about)\s)\b(?:open|begin|start)\s+(?:double\s+)?(?:quotes?|quotation\s+marks?)[,.;:\s]+(.+?)[,;\s]*(?:(?:close|end)\s+(?:double\s+)?(?:quotes?|quotation\s+marks?)|unquote)\b"#,
        options: [.caseInsensitive]
    )
    private static let pairedBareQuoteRegex = try! NSRegularExpression(
        pattern: #"(?<!\b(?:a|an|the|this|that|my|your|our|to|in|of|for|new|give|get|need|want|send|request)\s)\bquote[,.;:\s]+(.+?)[,;\s]*(?:(?:close|end)\s+(?:double\s+)?(?:quotes?|quotation\s+marks?)|unquote)\b"#,
        options: [.caseInsensitive]
    )
    private static let quoteUnquoteWordRegex = try! NSRegularExpression(
        pattern: #"\bquote[,.\s]+unquote[,.;:\s]+([A-Za-z0-9'’-]+)"#,
        options: [.caseInsensitive]
    )
    private static let standaloneOpenSingleQuoteRegex = try! NSRegularExpression(
        pattern: #"(?<!\b(?:a|an|the|this|that|my|no|do|use|add|make|put|with|without|about)\s)\b(?:open|begin|start)\s+single\s+quotes?[,.;:\s]+"#,
        options: [.caseInsensitive]
    )
    private static let standaloneCloseSingleQuoteRegex = try! NSRegularExpression(
        pattern: #"[,;\s]*\b(?:close|end)\s+single\s+quotes?\b"#,
        options: [.caseInsensitive]
    )
    private static let standaloneOpenDoubleQuoteRegex = try! NSRegularExpression(
        pattern: #"(?<!\b(?:a|an|the|this|that|my|no|do|use|add|make|put|with|without|about)\s)\b(?:open|begin|start)\s+(?:double\s+)?(?:quotes?|quotation\s+marks?)[,.;:\s]+"#,
        options: [.caseInsensitive]
    )
    private static let standaloneCloseDoubleQuoteRegex = try! NSRegularExpression(
        pattern: #"[,;\s]*\b(?:(?:close|end)\s+(?:double\s+)?(?:quotes?|quotation\s+marks?)|unquote)\b"#,
        options: [.caseInsensitive]
    )
    private static let pairedQuotationMarkRegex = try! NSRegularExpression(
        pattern: #"(?<!\b(?:a|an|the|this|that|my|no|do|use|add|make|put|with|without|about)\s)\bquotation\s+mark[,.;:\s]+(.+?)[,;\s]*quotation\s+mark\b"#,
        options: [.caseInsensitive]
    )

    /// Converts spoken quotation commands (`"open quote ... close quote"`, `"quote ... unquote"`,
    /// `"quote ... end quote"`, `"begin quote ... end quote"`, `"open single quote ... close single quote"`,
    /// `"quote unquote <word>"`, and standalone open/close quote markers) into clean `"..."` / `'...'`
    /// while leaving normal prose like `"how to do quotation marks"` and `"give me a quote"` untouched.
    public static func applySpokenQuotes(_ text: String) -> String {
        let lower = text.lowercased()
        guard lower.contains("quote") || lower.contains("quotation") else { return text }

        var current = text
        current = replacePairedQuotes(in: current, regex: pairedSingleQuoteRegex, quoteChar: "'")
        current = replacePairedQuotes(in: current, regex: pairedExplicitDoubleQuoteRegex, quoteChar: "\"")
        current = replacePairedQuotes(in: current, regex: pairedBareQuoteRegex, quoteChar: "\"")
        current = replacePairedQuotes(in: current, regex: pairedQuotationMarkRegex, quoteChar: "\"")

        // "quote unquote amazing" -> "\"amazing\""
        current = quoteUnquoteWordRegex.stringByReplacingMatches(
            in: current,
            options: [],
            range: NSRange(location: 0, length: (current as NSString).length),
            withTemplate: "\"$1\""
        )

        // Standalone unpaired opening/closing quote commands
        current = standaloneOpenSingleQuoteRegex.stringByReplacingMatches(
            in: current,
            options: [],
            range: NSRange(location: 0, length: (current as NSString).length),
            withTemplate: "'"
        )
        current = standaloneCloseSingleQuoteRegex.stringByReplacingMatches(
            in: current,
            options: [],
            range: NSRange(location: 0, length: (current as NSString).length),
            withTemplate: "'"
        )
        current = standaloneOpenDoubleQuoteRegex.stringByReplacingMatches(
            in: current,
            options: [],
            range: NSRange(location: 0, length: (current as NSString).length),
            withTemplate: "\""
        )
        current = standaloneCloseDoubleQuoteRegex.stringByReplacingMatches(
            in: current,
            options: [],
            range: NSRange(location: 0, length: (current as NSString).length),
            withTemplate: "\""
        )

        return current
    }

    private static func replacePairedQuotes(
        in text: String,
        regex: NSRegularExpression,
        quoteChar: String
    ) -> String {
        var current = text
        for _ in 0..<8 {
            let ns = current as NSString
            guard let match = regex.firstMatch(in: current, options: [], range: NSRange(location: 0, length: ns.length)),
                  match.numberOfRanges >= 2 else {
                break
            }
            let innerRaw = ns.substring(with: match.range(at: 1))
            var inner = innerRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            // Strip stray pause-comma ASR inserted right before "close quote" / "unquote"
            while inner.last == "," {
                inner.removeLast()
                inner = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            while inner.first == "," {
                inner.removeFirst()
                inner = inner.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let replacement = "\(quoteChar)\(inner)\(quoteChar)"
            current = ns.replacingCharacters(in: match.range, with: replacement)
        }
        return current
    }

    private static func joinSpokenDotPair(left: String, right: String) -> String? {
        guard let leftLast = left.last, !",.;:!?".contains(leftLast) else { return nil }
        let leftBare = left.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’([{" ))
        let (rightCore, rightTrail) = splitTrailingPunctuation(right)
        guard !leftBare.isEmpty, !rightCore.isEmpty else { return nil }

        let leftLower = leftBare.lowercased()
        let rightLower = rightCore.lowercased()

        // 1. Numeric decimals, versions, and IPs: `3 dot 14`, `v2 dot 5`, `127 dot 0 dot 0 dot 1`
        if looksNumericVersionStem(leftBare), rightCore.allSatisfy(\.isNumber) {
            return "\(left).\(rightCore)\(rightTrail)"
        }

        // Never glue common English articles/adjectives (`a dot app`, `polka dot com`, `the dot swift`)
        if spokenDotProseLeftBlocklist.contains(leftLower) {
            return nil
        }

        // 2. Known file extensions, app bundles, and TLDs: `Ember dot app` -> `Ember.app`, `google dot com` -> `google.com`
        if spokenDotExtensions.contains(rightLower) {
            return "\(left).\(rightLower)\(rightTrail)"
        }

        // 3. Chained subdomain / host / qualified symbol when right side already contains a dot (`fuego dot curtishome.org`)
        if rightCore.contains("."), !rightLower.hasPrefix("."), !rightLower.hasSuffix(".") {
            return "\(left).\(rightCore)\(rightTrail)"
        }

        // 4. Code member access (`self dot model`, `console dot log`, `AppModel dot shared`, `foo_bar dot baz`)
        let isCodeStem = spokenDotCodeOwners.contains(leftLower)
            || leftBare.contains("_")
            || leftBare.contains(".")
            || hasInternalCamelCase(leftBare)
        if isCodeStem,
           !spokenDotProseRightStopwords.contains(rightLower),
           rightCore.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" })
        {
            return "\(left).\(rightCore)\(rightTrail)"
        }

        return nil
    }

    private static func splitTrailingPunctuation(_ token: String) -> (core: String, trailing: String) {
        var core = token
        var trailing = ""
        while let last = core.last, ",.;:!?\"'”’)]}".contains(last) {
            trailing.insert(last, at: trailing.startIndex)
            core.removeLast()
        }
        return (core, trailing)
    }

    private static func looksNumericVersionStem(_ token: String) -> Bool {
        let stripped = (token.first == "v" || token.first == "V") ? String(token.dropFirst()) : token
        guard !stripped.isEmpty else { return false }
        return stripped.allSatisfy { $0.isNumber || $0 == "." } && stripped.contains(where: \.isNumber)
    }

    private static func hasInternalCamelCase(_ token: String) -> Bool {
        guard token.count >= 3 else { return false }
        let chars = Array(token)
        let hasLower = chars.contains(where: \.isLowercase)
        let hasInnerUpper = chars.dropFirst().contains(where: \.isUppercase)
        return hasLower && hasInnerUpper
    }
}
