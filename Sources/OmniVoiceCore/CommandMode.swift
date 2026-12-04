import Foundation

// MARK: - Command Mode (cua-driver Computer-Use MCP)

public enum CommandModeCorner: String, CaseIterable, Codable, Hashable, Sendable {
    case bottomLeft
    case topLeft
    case topRight
    case bottomRight

    public var displayName: String {
        switch self {
        case .bottomLeft: "Bottom Left"
        case .topLeft: "Top Left"
        case .topRight: "Top Right"
        case .bottomRight: "Bottom Right"
        }
    }

    public var next: CommandModeCorner {
        switch self {
        case .bottomLeft: .topLeft
        case .topLeft: .topRight
        case .topRight: .bottomRight
        case .bottomRight: .bottomLeft
        }
    }
}

public enum CommandModeDirective: Equatable, Sendable {
    case enter(initialCommand: String?)
    case exit
}

public enum CommandModeVoiceParser {
    private static let explicitEnterTriggers = [
        "go into command mode",
        "enter command mode",
        "start command mode",
        "enable command mode",
        "turn on command mode",
        "switch to command mode",
        "open command mode",
        "launch command mode",
        "activate command mode",
    ]

    private static let exitTriggers = [
        "exit command mode",
        "leave command mode",
        "stop command mode",
        "disable command mode",
        "turn off command mode",
        "end command mode",
        "close command mode",
        "quit command mode",
        "back to dictation",
        "normal mode",
        "dictation mode",
    ]

    private static let politeLeadIns = [
        "hey", "okay", "ok", "please", "can you", "could you",
    ]

    public static func parse(_ text: String) -> CommandModeDirective? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var normalized = trimmed
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))

        var strippedLead = true
        while strippedLead {
            strippedLead = false
            for lead in politeLeadIns where normalized.hasPrefix(lead) {
                let afterIdx = normalized.index(normalized.startIndex, offsetBy: lead.count)
                if afterIdx < normalized.endIndex {
                    let next = normalized[afterIdx]
                    if next.isWhitespace || next.isPunctuation {
                        normalized = String(normalized[afterIdx...])
                            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
                        strippedLead = true
                        break
                    }
                }
            }
        }
        for trailing in [" please", " now"] where normalized.hasSuffix(trailing) {
            normalized = String(normalized.dropLast(trailing.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if exitTriggers.contains(where: { normalized == $0 || normalized.hasPrefix($0 + " ") }) {
            return .exit
        }

        for trigger in explicitEnterTriggers {
            if normalized == trigger {
                return .enter(initialCommand: nil)
            }
            if normalized.hasPrefix(trigger) {
                let dropIdx = trimmed.lowercased().range(of: trigger)?.upperBound ?? trimmed.endIndex
                let remainder = String(trimmed[dropIdx...])
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:;!?-")))
                return .enter(initialCommand: remainder.isEmpty ? nil : remainder)
            }
        }

        // Bare "command mode" trigger: match exact ("command mode", "command mode on")
        // or punctuated command ("Command mode, open Safari..."), but do NOT hijack normal prose
        // like "Command mode doesn't work".
        if normalized == "command mode" || normalized == "command mode on" {
            return .enter(initialCommand: nil)
        }
        let lowerTrimmed = trimmed.lowercased()
        if lowerTrimmed.hasPrefix("command mode,") || lowerTrimmed.hasPrefix("command mode:") || lowerTrimmed.hasPrefix("command mode -") {
            let dropIdx = lowerTrimmed.range(of: "command mode")?.upperBound ?? trimmed.endIndex
            let remainder = String(trimmed[dropIdx...])
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,:;!?-")))
            return .enter(initialCommand: remainder.isEmpty ? nil : remainder)
        }
        return nil
    }
}

/// Zero-latency fast-path parser for common desktop voice actions so simple
/// commands ("scroll down", "open Safari", "click Send", "press enter", "new tab")
/// execute immediately in-process without waiting on an LLM round-trip.
public struct NativeDesktopFastAction: Equatable, Sendable {
    public let tool: String
    public let stringArgs: [String: String]
    public let boolArgs: [String: Bool]
    public let intArgs: [String: Int]
    public let doubleArgs: [String: Double]
    public let arrayArgs: [String: [String]]

    public init(
        tool: String,
        stringArgs: [String: String] = [:],
        boolArgs: [String: Bool] = [:],
        intArgs: [String: Int] = [:],
        doubleArgs: [String: Double] = [:],
        arrayArgs: [String: [String]] = [:]
    ) {
        self.tool = tool
        self.stringArgs = stringArgs
        self.boolArgs = boolArgs
        self.intArgs = intArgs
        self.doubleArgs = doubleArgs
        self.arrayArgs = arrayArgs
    }

    /// Whether executing this action requires walking the frontmost app's Accessibility tree first.
    /// Zero-AX actions (`scroll`, `press_key`, `open_app`, `open_url`, `type_text`, `wait`) skip
    /// `captureDesktopState()` entirely, cutting 15–120 ms of AX IPC overhead per command.
    public var requiresDesktopState: Bool {
        tool == "click_element"
    }

    /// Safety gate for adaptive early-fire streaming in hands-free Command Mode:
    /// destructive or hard-to-undo actions always wait for the full silence window / confirmation.
    public var isDestructive: Bool {
        if tool == "press_key" {
            let key = (stringArgs["key"] ?? "").lowercased()
            let mods = Set((arrayArgs["modifiers"] ?? []).map { $0.lowercased() })
            if key == "delete" || key == "backspace" {
                return true
            }
            if mods.contains("cmd") && (key == "q" || key == "w" || key == "x") {
                return true
            }
        }
        if tool == "click_element" {
            let label = (stringArgs["label"] ?? "").lowercased()
            let risky = ["delete", "remove", "quit", "trash", "send", "submit", "merge", "pay", "buy", "confirm"]
            if risky.contains(where: { label.contains($0) }) {
                return true
            }
        }
        return false
    }
}

public enum NativeDesktopFastPath {
    public static func match(_ spokenCommand: String) -> NativeDesktopFastAction? {
        let trimmed = spokenCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        let lower = cleaned.lowercased()
        guard !lower.isEmpty else { return nil }

        // Scroll
        if lower == "scroll down" || lower == "page down" {
            return NativeDesktopFastAction(tool: "scroll", stringArgs: ["direction": "down"], intArgs: ["amount": 8])
        }
        if lower == "scroll up" || lower == "page up" {
            return NativeDesktopFastAction(tool: "scroll", stringArgs: ["direction": "up"], intArgs: ["amount": 8])
        }
        if lower == "scroll left" {
            return NativeDesktopFastAction(tool: "scroll", stringArgs: ["direction": "left"], intArgs: ["amount": 8])
        }
        if lower == "scroll right" {
            return NativeDesktopFastAction(tool: "scroll", stringArgs: ["direction": "right"], intArgs: ["amount": 8])
        }

        // Common keys & shortcuts
        switch lower {
        case "press enter", "hit enter", "enter", "return":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "enter"])
        case "press escape", "hit escape", "escape", "cancel":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "escape"])
        case "press tab", "tab":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "tab"])
        case "press space", "space", "spacebar":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "space"])
        case "backspace", "delete", "press delete":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "delete"])
        case "arrow up", "press up":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "up"])
        case "arrow down", "press down":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "down"])
        case "arrow left", "press left":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "left"])
        case "arrow right", "press right":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "right"])
        case "new tab", "open new tab":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "t"], arrayArgs: ["modifiers": ["cmd"]])
        case "close tab", "close window":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "w"], arrayArgs: ["modifiers": ["cmd"]])
        case "reopen tab", "reopen closed tab":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "t"], arrayArgs: ["modifiers": ["cmd", "shift"]])
        case "next tab":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "tab"], arrayArgs: ["modifiers": ["ctrl"]])
        case "previous tab", "last tab":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "tab"], arrayArgs: ["modifiers": ["ctrl", "shift"]])
        case "go back", "back":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "["], arrayArgs: ["modifiers": ["cmd"]])
        case "go forward", "forward":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "]"], arrayArgs: ["modifiers": ["cmd"]])
        case "refresh", "reload", "reload page", "refresh page":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "r"], arrayArgs: ["modifiers": ["cmd"]])
        case "find", "search page":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "f"], arrayArgs: ["modifiers": ["cmd"]])
        case "select all":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "a"], arrayArgs: ["modifiers": ["cmd"]])
        case "cut", "cut that":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "x"], arrayArgs: ["modifiers": ["cmd"]])
        case "copy", "copy that":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "c"], arrayArgs: ["modifiers": ["cmd"]])
        case "paste", "paste that":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "v"], arrayArgs: ["modifiers": ["cmd"]])
        case "undo", "undo that":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "z"], arrayArgs: ["modifiers": ["cmd"]])
        case "redo", "redo that":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "z"], arrayArgs: ["modifiers": ["cmd", "shift"]])
        case "save", "save file":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "s"], arrayArgs: ["modifiers": ["cmd"]])
        case "minimize", "minimize window":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "m"], arrayArgs: ["modifiers": ["cmd"]])
        case "hide", "hide window", "hide app":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "h"], arrayArgs: ["modifiers": ["cmd"]])
        case "full screen", "fullscreen", "toggle full screen":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "f"], arrayArgs: ["modifiers": ["ctrl", "cmd"]])
        case "spotlight", "open spotlight":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "space"], arrayArgs: ["modifiers": ["cmd"]])
        case "switch window", "next window":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "`"], arrayArgs: ["modifiers": ["cmd"]])
        case "switch app", "next app":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "tab"], arrayArgs: ["modifiers": ["cmd"]])
        case "quit app", "quit":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "q"], arrayArgs: ["modifiers": ["cmd"]])
        case "zoom in":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "="], arrayArgs: ["modifiers": ["cmd"]])
        case "zoom out":
            return NativeDesktopFastAction(tool: "press_key", stringArgs: ["key": "-"], arrayArgs: ["modifiers": ["cmd"]])
        default:
            break
        }

        // Web search fast path ("google <query>" / "search for <query>")
        for prefix in ["google ", "search for ", "search the web for "] where lower.hasPrefix(prefix) {
            let query = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !query.isEmpty,
               let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                return NativeDesktopFastAction(tool: "open_url", stringArgs: ["url": "https://www.google.com/search?q=\(encoded)"])
            }
        }

        // Open / switch to single app (only when it's a simple single-step request without "and")
        if !lower.contains(" and ") {
            for prefix in ["open ", "switch to ", "launch ", "focus "] where lower.hasPrefix(prefix) {
                let target = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !target.isEmpty else { continue }
                if target.contains(".") && !target.contains(" ") {
                    return NativeDesktopFastAction(tool: "open_url", stringArgs: ["url": target])
                }
                return NativeDesktopFastAction(tool: "open_app", stringArgs: ["name": target])
            }
            for prefix in ["go to ", "navigate to "] where lower.hasPrefix(prefix) {
                let target = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if target.contains(".") && !target.contains(" ") {
                    return NativeDesktopFastAction(tool: "open_url", stringArgs: ["url": target])
                }
            }
            for prefix in ["click ", "click on ", "press ", "tap "] where lower.hasPrefix(prefix) {
                let label = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !label.isEmpty, label.split(separator: " ").count <= 4 {
                    return NativeDesktopFastAction(tool: "click_element", stringArgs: ["label": label])
                }
            }
            for prefix in ["type ", "write "] where lower.hasPrefix(prefix) {
                let text = String(cleaned.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    return NativeDesktopFastAction(tool: "type_text", stringArgs: ["text": text])
                }
            }
        }

        return nil
    }

    /// Deterministic multi-step fast path for 2–3 step spoken desktop chains
    /// (e.g. `"open Safari and new tab"`, `"copy and switch to Slack"`, `"scroll down then click Send"`).
    /// Inserts a brief `wait` settle step after `open_app` before executing subsequent steps.
    /// Returns `nil` if any segment cannot be resolved deterministically so complex intents
    /// fall cleanly through to the AI CUA planner.
    public static func matchChain(_ spokenCommand: String) -> [NativeDesktopFastAction]? {
        if let single = match(spokenCommand) {
            return [single]
        }

        let trimmed = spokenCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Split on explicit chain connectors while avoiding splitting inside "google X and Y" / "type X and Y"
        let lower = trimmed.lowercased()
        let openEndedPrefixes = ["google ", "search for ", "search the web for ", "type ", "write "]
        if openEndedPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return nil
        }

        let segments = splitChainSegments(trimmed)
        guard segments.count >= 2, segments.count <= 3 else { return nil }

        var actions: [NativeDesktopFastAction] = []
        actions.reserveCapacity(segments.count + 1)
        for (idx, seg) in segments.enumerated() {
            guard let act = match(seg) else { return nil }
            actions.append(act)
            if act.tool == "open_app", idx + 1 < segments.count {
                actions.append(NativeDesktopFastAction(tool: "wait", doubleArgs: ["seconds": 0.35]))
            }
        }
        return actions.isEmpty ? nil : actions
    }

    /// Deterministic ranked Accessibility-label matcher for `"click <target>"` commands.
    /// Strips spoken UI chrome suffixes (`"button"`, `"tab"`, `"icon"`, `"link"`, `"the "`)
    /// and ranks exact -> prefix -> word-overlap -> normalized edit similarity.
    public static func matchAccessibleLabel(_ spokenTarget: String, availableLabels: [String]) -> String? {
        let cleaned = normalizeSpokenLabel(spokenTarget)
        guard !cleaned.isEmpty, !availableLabels.isEmpty else { return nil }

        // 1. Exact case-insensitive match
        if let exact = availableLabels.first(where: { normalizeSpokenLabel($0) == cleaned }) {
            return exact
        }
        // 2. Prefix match (prefer shortest matching visible label)
        let prefixHits = availableLabels.filter { normalizeSpokenLabel($0).hasPrefix(cleaned) }
        if let bestPrefix = prefixHits.min(by: { $0.count < $1.count }) {
            return bestPrefix
        }
        // 3. Contains / word-overlap match
        let spokenWords = Set(cleaned.split(separator: " ").map(String.init))
        var bestMatch: String?
        var bestScore: Double = 0.0
        for label in availableLabels {
            let norm = normalizeSpokenLabel(label)
            guard !norm.isEmpty else { continue }
            var score = ContextualTermTrie.normalizedSimilarity(cleaned, norm)
            if norm.contains(cleaned) {
                score = max(score, 0.85)
            } else if !spokenWords.isEmpty {
                let labelWords = Set(norm.split(separator: " ").map(String.init))
                let overlap = spokenWords.intersection(labelWords).count
                if overlap > 0 {
                    let jaccard = Double(overlap) / Double(spokenWords.union(labelWords).count)
                    score = max(score, 0.55 + jaccard * 0.40)
                }
            }
            if score >= 0.72 && score > bestScore {
                bestScore = score
                bestMatch = label
            }
        }
        return bestMatch
    }

    private static func splitChainSegments(_ text: String) -> [String] {
        // Normalize connectors (", then ", " and then ", " then ", " and ") into a single sentinel.
        let sentinel = "\u{001F}"
        var working = text
        let patterns = [
            #"(?i),\s*and\s+then\s+"#,
            #"(?i)\s+and\s+then\s+"#,
            #"(?i),\s*then\s+"#,
            #"(?i)\s+then\s+"#,
            #"(?i),\s*and\s+"#,
            #"(?i)\s+and\s+"#,
        ]
        for pattern in patterns {
            working = working.replacingOccurrences(of: pattern, with: sentinel, options: .regularExpression)
        }
        return working
            .components(separatedBy: sentinel)
            .map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.;"))) }
            .filter { !$0.isEmpty }
    }

    private static func normalizeSpokenLabel(_ raw: String) -> String {
        var s = raw
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        for prefix in ["the ", "that ", "this "] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count))
        }
        for suffix in [" button", " tab", " icon", " link", " menu", " field", " item"] where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count))
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Inline Voice Translation ("in Spanish, ..." / "translate to Japanese, ...")

public struct InlineTranslationRequest: Equatable, Sendable {
    public let targetLanguageCode: String
    public let targetLanguageName: String
    public let text: String

    public init(targetLanguageCode: String, targetLanguageName: String, text: String) {
        self.targetLanguageCode = targetLanguageCode
        self.targetLanguageName = targetLanguageName
        self.text = text
    }
}

public enum InlineTranslationParser {
    public static let supportedLanguages: [(name: String, code: String, flag: String)] = [
        ("Spanish", "es", "🇪🇸"),
        ("French", "fr", "🇫🇷"),
        ("German", "de", "🇩🇪"),
        ("Japanese", "ja", "🇯🇵"),
        ("Chinese", "zh", "🇨🇳"),
        ("Mandarin", "zh", "🇨🇳"),
        ("Korean", "ko", "🇰🇷"),
        ("Italian", "it", "🇮🇹"),
        ("Portuguese", "pt", "🇧🇷"),
        ("Dutch", "nl", "🇳🇱"),
        ("Russian", "ru", "🇷🇺"),
        ("Arabic", "ar", "🇸🇦"),
        ("Hindi", "hi", "🇮🇳"),
        ("Polish", "pl", "🇵🇱"),
        ("Swedish", "sv", "🇸🇪"),
        ("Turkish", "tr", "🇹🇷"),
        ("Vietnamese", "vi", "🇻🇳"),
        ("English", "en", "🇺🇸"),
    ]

    public static func languageInfo(forCode code: String) -> (name: String, code: String, flag: String)? {
        let lower = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return supportedLanguages.first { $0.code == lower }
    }

    public static func parse(_ rawText: String) -> InlineTranslationRequest? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        let prefixes = ["translate to ", "translate into ", "say in ", "in "]
        for prefix in prefixes where lower.hasPrefix(prefix) {
            let afterPrefix = String(trimmed.dropFirst(prefix.count))
            let lowerAfter = afterPrefix.lowercased()
            for lang in supportedLanguages {
                let langLower = lang.name.lowercased()
                if lowerAfter.hasPrefix(langLower) {
                    let boundaryIdx = afterPrefix.index(afterPrefix.startIndex, offsetBy: langLower.count)
                    if boundaryIdx < afterPrefix.endIndex {
                        let nextChar = afterPrefix[boundaryIdx]
                        guard nextChar.isWhitespace || ",:;-.".contains(nextChar) else { continue }
                    }
                    let payload = String(afterPrefix[boundaryIdx...])
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:;-")))
                    guard !payload.isEmpty else { return nil }
                    return InlineTranslationRequest(
                        targetLanguageCode: lang.code,
                        targetLanguageName: lang.name,
                        text: payload
                    )
                }
            }
        }
        return nil
    }
}

// MARK: - Highlight & Transform ("Voice Edit Mode")

public enum VoiceEditDetector {
    private static let editPrefixes = [
        "make this ", "make it ", "rewrite this", "rewrite it", "rephrase",
        "shorten this", "shorten it", "summarize this", "summarize it",
        "expand this", "expand it", "polish this", "polish it",
        "fix grammar", "fix the grammar", "fix spelling", "fix tone", "fix the tone",
        "turn this into ", "convert this to ", "convert to ",
        "translate this to ", "translate to ", "translate into ",
        "explain this", "simplify this", "clean this up", "format this",
        "bullet points", "make bullet points",
    ]

    public static func isEditInstruction(_ spokenText: String, hasSelectedText: Bool) -> Bool {
        guard hasSelectedText else { return false }
        let lower = spokenText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard lower.count >= 6, lower.count <= 160 else { return false }
        return editPrefixes.contains { lower.hasPrefix($0) }
    }
}

// MARK: - Voice Snippets & Dynamic Macros

public struct VoiceSnippet: Codable, Equatable, Identifiable, Hashable, Sendable {
    public var id: String
    public var trigger: String
    public var expansion: String

    public init(id: String = UUID().uuidString, trigger: String, expansion: String) {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }

    public static let defaultSnippets: [VoiceSnippet] = [
        VoiceSnippet(id: "snippet-date", trigger: "today's date", expansion: "{{date}}"),
        VoiceSnippet(id: "snippet-standup", trigger: "standup template", expansion: "**Yesterday:**\n- \n\n**Today:**\n- \n\n**Blockers:**\n- None"),
    ]
}

public enum VoiceSnippetExpander {
    public static func expand(
        _ spokenText: String,
        snippets: [VoiceSnippet],
        now: Date = Date(),
        clipboardText: String = ""
    ) -> String? {
        let normalized = spokenText
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        guard !normalized.isEmpty else { return nil }

        guard let match = snippets.first(where: { snippet in
            let trig = snippet.trigger
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
            return !trig.isEmpty && (normalized == trig || normalized == "insert \(trig)" || normalized == "paste \(trig)")
        }) else {
            return nil
        }

        return match.expansion
            .replacingOccurrences(of: "{{date}}", with: now.formatted(date: .abbreviated, time: .omitted))
            .replacingOccurrences(of: "{{time}}", with: now.formatted(date: .omitted, time: .shortened))
            .replacingOccurrences(of: "{{clipboard}}", with: clipboardText)
    }
}

// MARK: - Per-App Auto-Tone & Code-Aware Formatting

public enum AppToneContext: Equatable, Sendable {
    case coding(appName: String)
    case chat(appName: String)
    case email(appName: String)
    case writing(appName: String)
    case general(appName: String)

    public var formattingHint: String {
        switch self {
        case .coding(let app):
            return "Active app is \(app) (coding/terminal). Preserve exact camelCase/snake_case identifiers, wrap filenames, symbols, and CLI flags in markdown backticks."
        case .chat(let app):
            return "Active app is \(app) (messaging). Keep the reply natural, punchy, and conversational with clean punctuation."
        case .email(let app):
            return "Active app is \(app) (email). Use polished, clear sentences and natural paragraph breaks."
        case .writing(let app):
            return "Active app is \(app) (document editor). Use clean grammar, well-structured sentences, and crisp markdown where helpful."
        case .general(let app):
            return app.isEmpty ? "" : "Active app is \(app)."
        }
    }

    public static func detect(bundleIdentifier: String?, appName: String?) -> AppToneContext {
        let bundle = (bundleIdentifier ?? "").lowercased()
        let name = appName ?? ""
        let lowerName = name.lowercased()

        if bundle.contains("xcode") || bundle.contains("vscode") || bundle.contains("cursor")
            || bundle.contains("windsurf") || bundle.contains("zed") || bundle.contains("terminal")
            || bundle.contains("iterm") || bundle.contains("ghostty") || bundle.contains("warp")
            || bundle.contains("antigravity") || lowerName.contains("antigravity") {
            return .coding(appName: name.isEmpty ? "IDE" : name)
        }
        if bundle.contains("slack") || bundle.contains("mobilesms") || bundle.contains("messages")
            || bundle.contains("discord") || bundle.contains("whatsapp") || bundle.contains("telegram")
            || bundle.contains("teams") {
            return .chat(appName: name.isEmpty ? "Chat" : name)
        }
        if bundle.contains("mail") || bundle.contains("outlook") || bundle.contains("superhuman")
            || bundle.contains("spark") || bundle.contains("mimestream") {
            return .email(appName: name.isEmpty ? "Mail" : name)
        }
        if bundle.contains("notion") || bundle.contains("obsidian") || bundle.contains("notes")
            || bundle.contains("pages") || bundle.contains("word") || bundle.contains("linear") {
            return .writing(appName: name.isEmpty ? "Docs" : name)
        }
        return .general(appName: name)
    }
}

// MARK: - Voice Productivity & WPM Stats

public struct DictationStatsSnapshot: Codable, Equatable, Sendable {
    public var totalWords: Int
    public var todayWords: Int
    public var todayDateKey: String
    public var totalSessions: Int
    public var totalSpeakingSeconds: Double
    public var wordsByApp: [String: Int]

    public init(
        totalWords: Int = 0,
        todayWords: Int = 0,
        todayDateKey: String = DictationStatsSnapshot.dateKey(for: Date()),
        totalSessions: Int = 0,
        totalSpeakingSeconds: Double = 0,
        wordsByApp: [String: Int] = [:]
    ) {
        self.totalWords = totalWords
        self.todayWords = todayWords
        self.todayDateKey = todayDateKey
        self.totalSessions = totalSessions
        self.totalSpeakingSeconds = totalSpeakingSeconds
        self.wordsByApp = wordsByApp
    }

    public mutating func record(text: String, speakingSeconds: Double, appName: String?, at date: Date = Date()) {
        let words = text.split { $0.isWhitespace || $0.isNewline }.count
        guard words > 0 else { return }
        let key = Self.dateKey(for: date)
        if todayDateKey != key {
            todayDateKey = key
            todayWords = 0
        }
        totalWords += words
        todayWords += words
        totalSessions += 1
        totalSpeakingSeconds += max(0.5, speakingSeconds)
        if let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty {
            wordsByApp[app, default: 0] += words
        }
    }

    public var averageWPM: Int {
        guard totalSpeakingSeconds >= 2 else { return 0 }
        return Int((Double(totalWords) / (totalSpeakingSeconds / 60.0)).rounded())
    }

    /// Estimated minutes saved compared to typing at 42 WPM.
    public var estimatedMinutesSaved: Int {
        let typingMinutes = Double(totalWords) / 42.0
        let speakingMinutes = totalSpeakingSeconds / 60.0
        return max(0, Int((typingMinutes - speakingMinutes).rounded()))
    }

    public var topApps: [(name: String, words: Int)] {
        wordsByApp
            .sorted { $0.value > $1.value }
            .prefix(3)
            .map { (name: $0.key, words: $0.value) }
    }

    public static func dateKey(for date: Date) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}
