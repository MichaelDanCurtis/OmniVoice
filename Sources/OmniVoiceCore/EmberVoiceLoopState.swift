import Foundation

/// Lifecycle phase of a continuous hands-free Ember Walkie-Talkie conversation loop.
public enum EmberWalkieTalkiePhase: String, Codable, Equatable, Sendable {
    case idle
    case listening
    case transcribing
    case thinking
    case speaking
}

/// Spoken control directives for entering, exiting, or barging into Ember Walkie-Talkie mode.
public enum EmberWalkieTalkieDirective: Equatable, Sendable {
    case start(initialPrompt: String?)
    case stop
    case cancelSpeech
}

/// A single conversational turn recorded during an Ember Walkie-Talkie session.
public struct EmberWalkieTalkieTurn: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let isUser: Bool
    public let text: String
    public let timestamp: Date

    public init(
        id: String = UUID().uuidString,
        isUser: Bool,
        text: String,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.isUser = isUser
        self.text = text
        self.timestamp = timestamp
    }
}

/// Pure state machine governing continuous hands-free back-and-forth voice chat with Ember.
public struct EmberWalkieTalkieSession: Equatable, Sendable {
    public private(set) var phase: EmberWalkieTalkiePhase
    public private(set) var isActive: Bool
    public private(set) var turns: [EmberWalkieTalkieTurn]
    public private(set) var lastError: String?
    public var autoReopenMicAfterSpeech: Bool

    public init(
        phase: EmberWalkieTalkiePhase = .idle,
        isActive: Bool = false,
        turns: [EmberWalkieTalkieTurn] = [],
        lastError: String? = nil,
        autoReopenMicAfterSpeech: Bool = true
    ) {
        self.phase = phase
        self.isActive = isActive
        self.turns = turns
        self.lastError = lastError
        self.autoReopenMicAfterSpeech = autoReopenMicAfterSpeech
    }

    public mutating func start() {
        isActive = true
        lastError = nil
        phase = .listening
    }

    public mutating func beginListening() {
        guard isActive else { return }
        lastError = nil
        phase = .listening
    }

    public mutating func beginTranscribing() {
        guard isActive else { return }
        lastError = nil
        phase = .transcribing
    }

    public mutating func beginThinking(userText: String, timestamp: Date = Date()) {
        guard isActive else { return }
        lastError = nil
        let trimmed = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            turns.append(
                EmberWalkieTalkieTurn(
                    isUser: true,
                    text: trimmed,
                    timestamp: timestamp
                )
            )
            if turns.count > 40 {
                turns.removeFirst(turns.count - 40)
            }
        }
        phase = .thinking
    }

    public mutating func beginSpeaking(emberReply: String, timestamp: Date = Date()) {
        guard isActive else { return }
        lastError = nil
        let trimmed = emberReply.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            turns.append(
                EmberWalkieTalkieTurn(
                    isUser: false,
                    text: trimmed,
                    timestamp: timestamp
                )
            )
            if turns.count > 40 {
                turns.removeFirst(turns.count - 40)
            }
        }
        phase = .speaking
    }

    public mutating func finishSpeaking() {
        guard isActive else {
            phase = .idle
            return
        }
        phase = autoReopenMicAfterSpeech ? .listening : .idle
    }

    public mutating func fail(_ message: String) {
        lastError = message
        phase = .idle
    }

    public mutating func stop() {
        isActive = false
        phase = .idle
        lastError = nil
    }
}

/// Parses spoken start, stop, and barge-in directives for Ember Walkie-Talkie mode.
///
/// Harmonizes with `EmberVoiceCommandParser`:
/// - Leaves single-shot summons (`"talk to ember"`, `"call ember"`, `"hey ember"`) untouched
/// - Recognizes continuous mode triggers (`"walkie talkie with ember"`, `"voice chat with ember"`, etc.)
/// - Only activates `.stop` and `.cancelSpeech` directives while `isLoopActive` is `true`
public enum EmberWalkieTalkieParser {
    private static let politeLeadIns: [String] = [
        "please", "can you", "could you", "would you", "go ahead and", "go ahead", "okay", "ok", "hey",
    ]

    private static let separatorPunctuation = CharacterSet(charactersIn: ",.:;!?-—–")

    private static let startTriggers: [[String]] = [
        ["start", "walkie", "talkie", "with", "ember"],
        ["start", "voice", "chat", "with", "ember"],
        ["start", "live", "chat", "with", "ember"],
        ["start", "ember", "voice", "mode"],
        ["walkie", "talkie", "with", "ember"],
        ["voice", "chat", "with", "ember"],
        ["live", "chat", "with", "ember"],
        ["keep", "talking", "to", "ember"],
        ["talk", "live", "with", "ember"],
    ]

    private static let stopPhrases: Set<String> = [
        "goodbye ember",
        "good bye ember",
        "bye ember",
        "stop talking to ember",
        "exit ember voice",
        "exit ember voice mode",
        "end voice chat",
        "done talking",
        "that's all ember",
        "thats all ember",
    ]

    private static let cancelSpeechPhrases: Set<String> = [
        "stop speaking",
        "quiet",
        "shut up",
        "be quiet",
        "hold on",
    ]

    public static func parse(_ raw: String, isLoopActive: Bool) -> EmberWalkieTalkieDirective? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let working = stripPoliteLeadIns(trimmed)
        guard !working.isEmpty else { return nil }

        if isLoopActive {
            let exactNormalized = normalizedWords(working).joined(separator: " ")
            if stopPhrases.contains(exactNormalized) {
                return .stop
            }
            if cancelSpeechPhrases.contains(exactNormalized) {
                return .cancelSpeech
            }
        }

        for triggerWords in startTriggers {
            if let afterTriggerIndex = matchLeadingWords(triggerWords, in: working) {
                let rawRemainder = String(working[afterTriggerIndex...])
                let prompt = cleanTrailingPrompt(rawRemainder)
                return .start(initialPrompt: prompt.isEmpty ? nil : prompt)
            }
        }

        return nil
    }

    // MARK: - Private Parsing Helpers

    private static func stripPoliteLeadIns(_ text: String) -> String {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var strippedAny = true

        while strippedAny {
            strippedAny = false
            let lower = normalizeQuotes(working).lowercased()
            for prefix in politeLeadIns {
                guard lower.hasPrefix(prefix),
                      let afterIdx = working.index(
                        working.startIndex,
                        offsetBy: prefix.count,
                        limitedBy: working.endIndex
                      ) else { continue }
                if afterIdx < working.endIndex {
                    let nextChar = working[afterIdx]
                    guard nextChar.isWhitespace || nextChar.isPunctuation else { continue }
                }
                working = String(working[afterIdx...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(separatorPunctuation))
                strippedAny = true
                break
            }
        }

        return working
    }

    private static func matchLeadingWords(_ expectedWords: [String], in text: String) -> String.Index? {
        var cursor = text.startIndex

        for (offset, expectedWord) in expectedWords.enumerated() {
            while cursor < text.endIndex {
                let ch = text[cursor]
                if ch.isWhitespace || (offset > 0 && (ch == "-" || ch == "–" || ch == "—")) {
                    cursor = text.index(after: cursor)
                } else {
                    break
                }
            }

            guard cursor < text.endIndex else { return nil }

            let tokenStart = cursor
            while cursor < text.endIndex {
                let ch = text[cursor]
                if ch.isLetter || ch.isNumber || ch == "'" || ch == "’" || ch == "‘" {
                    cursor = text.index(after: cursor)
                } else {
                    break
                }
            }

            guard cursor > tokenStart else { return nil }

            let actualWord = normalizeQuotes(String(text[tokenStart..<cursor])).lowercased()
            guard actualWord == expectedWord else { return nil }
        }

        if cursor < text.endIndex {
            let nextChar = text[cursor]
            guard nextChar.isWhitespace || nextChar.isPunctuation else {
                return nil
            }
        }

        return cursor
    }

    private static func normalizedWords(_ text: String) -> [String] {
        let normalized = normalizeQuotes(text).lowercased()
        var words: [String] = []
        var current = ""

        for ch in normalized {
            if ch.isLetter || ch.isNumber || ch == "'" {
                current.append(ch)
            } else if !current.isEmpty {
                words.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            words.append(current)
        }
        return words
    }

    private static func cleanTrailingPrompt(_ raw: String) -> String {
        var cursor = raw.startIndex
        let leadingTrimSet = CharacterSet.whitespacesAndNewlines.union(separatorPunctuation)

        while cursor < raw.endIndex {
            let scalars = raw[cursor].unicodeScalars
            if scalars.allSatisfy({ leadingTrimSet.contains($0) }) {
                cursor = raw.index(after: cursor)
            } else {
                break
            }
        }

        var cleaned = String(raw[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("and ") {
            cleaned = String(cleaned.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned
    }

    private static func normalizeQuotes(_ text: String) -> String {
        text
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
    }
}
