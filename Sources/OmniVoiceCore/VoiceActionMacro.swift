import Foundation

/// Atomic action step types that can be chained inside a spoken `VoiceActionMacro`.
public enum VoiceMacroStepKind: String, CaseIterable, Codable, Equatable, Sendable {
    case stopActiveMeetingRecording
    case summarizeActiveMeeting
    case captureActiveWindowContext
    case captureClipboard
    case captureSelectedText
    case captureScreenshot
    case askAI
    case rewriteWithTone
    case translateText
    case extractActionItems
    case sendToEmber
    case sendToInferno
    case runCommandModeAction
    case openURLOrApp
    case saveToNotes
    case copyToClipboard
    case insertText
    case speakSummary
    case runShellCommand
    case sendNotification

    /// Active node types shown in the Voice Flow Studio Node Library & pickers (excludes retired legacy cases).
    public static var libraryCases: [VoiceMacroStepKind] {
        allCases.filter { $0 != .sendToInferno }
    }

    public var displayName: String {
        switch self {
        case .stopActiveMeetingRecording: return "Stop Active Meeting Recording"
        case .summarizeActiveMeeting: return "Summarize Active Meeting"
        case .captureActiveWindowContext: return "Capture Active Window Context"
        case .captureClipboard: return "Capture Clipboard"
        case .captureSelectedText: return "Capture Selected Text"
        case .captureScreenshot: return "Capture Screen Snapshot"
        case .askAI: return "Ask AI"
        case .rewriteWithTone: return "Rewrite / Format Style"
        case .translateText: return "Translate Text"
        case .extractActionItems: return "Extract Action Items"
        case .sendToEmber: return "Send to Ember"
        case .sendToInferno: return "Send to Inferno (Legacy)"
        case .runCommandModeAction: return "Run macOS Computer-Use"
        case .openURLOrApp: return "Open App or URL"
        case .saveToNotes: return "Save to Notes"
        case .copyToClipboard: return "Copy to Clipboard"
        case .insertText: return "Insert Text"
        case .speakSummary: return "Speak Summary"
        case .runShellCommand: return "Run Shell Command"
        case .sendNotification: return "Show macOS Notification"
        }
    }
}

/// A single step within a `VoiceActionMacro` pipeline.
///
/// `template` supports placeholder substitution via `VoiceActionMacroParser.renderTemplate`:
/// `{{input}}`, `{{previous}}`, `{{selection}}`, `{{clipboard}}`, `{{window_context}}`, and `{{date}}`.
public struct VoiceMacroStep: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var kind: VoiceMacroStepKind
    public var template: String

    public init(
        id: String = UUID().uuidString,
        kind: VoiceMacroStepKind,
        template: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.template = template
    }
}

/// A user-triggerable multi-step voice workflow ("Pipeline Snippet").
public struct VoiceActionMacro: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public var triggers: [String]
    public var steps: [VoiceMacroStep]
    public var enabled: Bool
    public var hotkey: HotkeyBinding?

    public init(
        id: String = UUID().uuidString,
        name: String,
        triggers: [String],
        steps: [VoiceMacroStep],
        enabled: Bool = true,
        hotkey: HotkeyBinding? = nil
    ) {
        self.id = id
        self.name = name
        self.triggers = triggers
        self.steps = steps
        self.enabled = enabled
        self.hotkey = hotkey
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, triggers, steps, enabled, hotkey
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        triggers = try container.decode([String].self, forKey: .triggers)
        steps = try container.decode([VoiceMacroStep].self, forKey: .steps)
        enabled = (try? container.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        hotkey = try? container.decodeIfPresent(HotkeyBinding.self, forKey: .hotkey)
    }

    public static let builtInMacros: [VoiceActionMacro] = [
        VoiceActionMacro(
            id: "builtin.wrap-up-call",
            name: "Wrap Up This Call",
            triggers: [
                "wrap up this call",
                "wrap up the meeting",
                "finish and summarize call",
                "end and summarize call",
            ],
            steps: [
                VoiceMacroStep(
                    id: "builtin.wrap-up-call.stop",
                    kind: .stopActiveMeetingRecording
                ),
                VoiceMacroStep(
                    id: "builtin.wrap-up-call.summarize",
                    kind: .summarizeActiveMeeting
                ),
                VoiceMacroStep(
                    id: "builtin.wrap-up-call.save",
                    kind: .saveToNotes,
                    template: "Meeting Summary ({{date}})\n\n{{previous}}"
                ),
                VoiceMacroStep(
                    id: "builtin.wrap-up-call.ember",
                    kind: .sendToEmber,
                    template: "Here is the summary from the call I just wrapped up on {{date}}:\n\n{{previous}}"
                ),
            ],
            enabled: true
        ),
        VoiceActionMacro(
            id: "builtin.file-a-bug",
            name: "File a Bug",
            triggers: [
                "file a bug",
                "log this error",
                "capture this bug",
            ],
            steps: [
                VoiceMacroStep(
                    id: "builtin.file-a-bug.window",
                    kind: .captureActiveWindowContext
                ),
                VoiceMacroStep(
                    id: "builtin.file-a-bug.ask",
                    kind: .askAI,
                    template: """
                    Draft a crisp, actionable bug report with a short title, reproduction steps, expected vs. actual behavior, and relevant error/context details.

                    Reported issue: {{input}}
                    Active window context: {{window_context}}
                    Clipboard: {{clipboard}}
                    Date: {{date}}
                    """
                ),
                VoiceMacroStep(
                    id: "builtin.file-a-bug.copy",
                    kind: .copyToClipboard,
                    template: "{{previous}}"
                ),
                VoiceMacroStep(
                    id: "builtin.file-a-bug.ember",
                    kind: .sendToEmber,
                    template: "Please log this bug report:\n\n{{previous}}"
                ),
            ],
            enabled: true
        ),
        VoiceActionMacro(
            id: "builtin.send-briefing-to-ember",
            name: "Send Briefing to Ember",
            triggers: [
                "send briefing to ember",
                "brief ember on this",
            ],
            steps: [
                VoiceMacroStep(
                    id: "builtin.send-briefing-to-ember.window",
                    kind: .captureActiveWindowContext
                ),
                VoiceMacroStep(
                    id: "builtin.send-briefing-to-ember.clipboard",
                    kind: .captureClipboard
                ),
                VoiceMacroStep(
                    id: "builtin.send-briefing-to-ember.ember",
                    kind: .sendToEmber,
                    template: """
                    Briefing ({{date}})
                    Note: {{input}}
                    Active Window: {{window_context}}
                    Clipboard: {{clipboard}}
                    """
                ),
            ],
            enabled: true
        ),
        VoiceActionMacro(
            id: "builtin.quick-note",
            name: "Quick Note This",
            triggers: [
                "save this as a note",
                "quick note this",
                "take a quick note",
            ],
            steps: [
                VoiceMacroStep(
                    id: "builtin.quick-note.save",
                    kind: .saveToNotes,
                    template: "{{input}}"
                ),
            ],
            enabled: true
        ),
    ]
}

/// Result of matching a spoken utterance against a `VoiceActionMacro`.
public struct MatchedVoiceMacro: Equatable, Sendable {
    public let macro: VoiceActionMacro
    public let trailingInput: String?

    public init(macro: VoiceActionMacro, trailingInput: String? = nil) {
        self.macro = macro
        self.trailingInput = trailingInput
    }
}

/// Matches spoken macro trigger phrases and renders step prompt templates.
///
/// Harmonizes with `EmberVoiceCommandParser`:
/// - Strips polite lead-ins (`"hey"`, `"please"`, `"can you"`, `"could you"`, `"would you"`, `"ok"`, `"okay"`)
/// - Matches either an exact trigger phrase or a trigger phrase followed by trailing input
/// - Ignores disabled macros and never triggers on ordinary mid-sentence prose mentions
public enum VoiceActionMacroParser {
    private static let politeLeadIns: [String] = [
        "please", "can you", "could you", "would you", "go ahead and", "go ahead", "okay", "ok", "hey",
    ]

    private static let separatorPunctuation = CharacterSet(charactersIn: ",.:;!?-—–")

    public static func match(
        _ rawTranscript: String,
        in macros: [VoiceActionMacro] = VoiceActionMacro.builtInMacros
    ) -> MatchedVoiceMacro? {
        let trimmed = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let working = stripPoliteLeadIns(trimmed)
        guard !working.isEmpty else { return nil }

        struct Candidate {
            let macro: VoiceActionMacro
            let triggerWords: [String]
            let macroIndex: Int
            let triggerLength: Int
        }

        var candidates: [Candidate] = []
        for (macroIndex, macro) in macros.enumerated() where macro.enabled {
            for rawTrigger in macro.triggers {
                let words = normalizedWords(rawTrigger)
                guard !words.isEmpty else { continue }
                let normalizedJoined = words.joined(separator: " ")
                candidates.append(
                    Candidate(
                        macro: macro,
                        triggerWords: words,
                        macroIndex: macroIndex,
                        triggerLength: normalizedJoined.count
                    )
                )
            }
        }

        // Prefer longer, more specific triggers first while keeping macro order stable on ties.
        candidates.sort { lhs, rhs in
            if lhs.triggerLength != rhs.triggerLength {
                return lhs.triggerLength > rhs.triggerLength
            }
            return lhs.macroIndex < rhs.macroIndex
        }

        for candidate in candidates {
            if let afterTriggerIndex = matchLeadingWords(candidate.triggerWords, in: working) {
                let rawRemainder = String(working[afterTriggerIndex...])
                let cleaned = cleanTrailingInput(rawRemainder)
                return MatchedVoiceMacro(
                    macro: candidate.macro,
                    trailingInput: cleaned.isEmpty ? nil : cleaned
                )
            }
        }

        return nil
    }

    public static func renderTemplate(
        _ template: String,
        input: String,
        previous: String,
        clipboard: String,
        windowContext: String,
        dateString: String,
        selection: String = ""
    ) -> String {
        let replacements: [String: String] = [
            "{{input}}": input,
            "{{previous}}": previous,
            "{{selection}}": selection,
            "{{clipboard}}": clipboard,
            "{{window_context}}": windowContext,
            "{{date}}": dateString,
        ]

        var result = ""
        result.reserveCapacity(template.count)

        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "{",
               let nextIndex = template.index(index, offsetBy: 1, limitedBy: template.endIndex),
               nextIndex < template.endIndex,
               template[nextIndex] == "{",
               let closeRange = template.range(of: "}}", range: nextIndex..<template.endIndex) {
                let token = String(template[index..<closeRange.upperBound])
                if let replacement = replacements[token] {
                    result.append(replacement)
                    index = closeRange.upperBound
                    continue
                }
            }
            result.append(template[index])
            index = template.index(after: index)
        }

        return result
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

    /// Matches `expectedWords` at the start of `text` (case-insensitive, normalizing curly quotes and
    /// separating hyphens between words), ensuring a clean word boundary after the final trigger word.
    /// Returns the index in `text` immediately after the matched trigger words.
    private static func matchLeadingWords(_ expectedWords: [String], in text: String) -> String.Index? {
        var cursor = text.startIndex

        for (offset, expectedWord) in expectedWords.enumerated() {
            // Skip whitespace (and hyphens between words, e.g. "quick-note").
            while cursor < text.endIndex {
                let ch = text[cursor]
                if ch.isWhitespace || (offset > 0 && (ch == "-" || ch == "–" || ch == "—")) {
                    cursor = text.index(after: cursor)
                } else {
                    break
                }
            }

            guard cursor < text.endIndex else { return nil }

            // Extract the next word token (letters, digits, apostrophes).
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

        // Enforce word boundary after the final trigger word.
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

    private static func cleanTrailingInput(_ raw: String) -> String {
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

        return String(raw[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func normalizeQuotes(_ text: String) -> String {
        text
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
    }
}
