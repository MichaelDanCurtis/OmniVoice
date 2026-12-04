import Foundation

/// Source that generated a deterministic ghost completion or contextual snap.
public enum DeterministicPredictionSource: String, Codable, Equatable, Sendable {
    case desktopCommand
    case voiceMacro
    case repoSymbol
    case activeWindow
    case personalDictionary
    case recentPhrase
}

/// A sub-millisecond deterministic completion candidate ("Local Intent-1" fast path)
/// projected from streaming partial speech + active desktop/code context.
public struct DeterministicGhostPrediction: Equatable, Sendable {
    public let fullText: String
    public let ghostSuffix: String
    public let confidence: Double
    public let source: DeterministicPredictionSource
    public let fastAction: NativeDesktopFastAction?

    public init(
        fullText: String,
        ghostSuffix: String,
        confidence: Double,
        source: DeterministicPredictionSource,
        fastAction: NativeDesktopFastAction? = nil
    ) {
        self.fullText = fullText
        self.ghostSuffix = ghostSuffix
        self.confidence = confidence
        self.source = source
        self.fastAction = fastAction
    }
}

/// Pure, zero-LLM deterministic prefix-trie + phonetic-skeleton vocabulary snapper.
/// Compiles active-window terms, open-repo symbols, personal dictionary entries, and
/// live Command Mode AX labels in <0.5 ms so multi-word ASR splits (e.g.,
/// `"core ml parakeet transcriber"` -> `CoreMLParakeetTranscriber`,
/// `"lfm 3 audio runtime"` -> `Lfm3AudioRuntime`, `"parakeet mlx"` -> `Parakeet MLX`)
/// resolve on the acoustic pass without waiting for an LLM cleanup round-trip.
public struct ContextualTermTrie: Sendable {
    public struct TermEntry: Equatable, Sendable {
        public let canonical: String
        public let compactAlnum: String
        public let words: [String]
        public let phoneticKey: String
    }

    public let entries: [TermEntry]
    private let exactCompactIndex: [String: TermEntry]
    private let phoneticIndex: [String: [TermEntry]]
    private let maxSpanWords: Int

    public init(terms: [String]) {
        var seen = Set<String>()
        var built: [TermEntry] = []
        var compactMap: [String: TermEntry] = [:]
        var soundMap: [String: [TermEntry]] = [:]
        var maxWords = 1

        for raw in terms {
            let canonical = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard canonical.count >= 3 else { continue }
            let dedupKey = canonical.lowercased()
            guard seen.insert(dedupKey).inserted else { continue }

            let words = Self.splitIdentifierAndWords(canonical)
            guard !words.isEmpty else { continue }
            let compact = words.joined()
            guard compact.count >= 3 else { continue }
            let phonetic = Self.phoneticSkeleton(compact)

            let entry = TermEntry(
                canonical: canonical,
                compactAlnum: compact,
                words: words,
                phoneticKey: phonetic
            )
            built.append(entry)
            compactMap[compact] = entry
            if phonetic.count >= 3 {
                soundMap[phonetic, default: []].append(entry)
            }
            maxWords = max(maxWords, min(words.count + 2, 7))
        }

        self.entries = built
        self.exactCompactIndex = compactMap
        self.phoneticIndex = soundMap
        self.maxSpanWords = maxWords
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// Applies deterministic exact-compact & high-confidence phonetic snapping across a raw transcript.
    /// Preserves whitespace and trailing punctuation on each token span.
    public func snapTranscript(_ raw: String) -> String {
        guard !entries.isEmpty else { return raw }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return raw }

        let tokens = raw.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard !tokens.isEmpty else { return raw }

        var output: [String] = []
        output.reserveCapacity(tokens.count)

        var idx = 0
        while idx < tokens.count {
            let maxWindow = min(maxSpanWords, tokens.count - idx)
            var matched = false

            // Prefer the longest matching span first (e.g., 4-word camelCase symbol before 1-word partial).
            if maxWindow >= 1 {
                for spanLen in stride(from: maxWindow, through: 1, by: -1) {
                    let slice = tokens[idx..<(idx + spanLen)]
                    guard let firstToken = slice.first, let lastToken = slice.last else { continue }
                    let (leadPunct, _, _) = Self.peelPunctuation(firstToken)
                    let (_, _, trailPunct) = Self.peelPunctuation(lastToken)

                    let innerCores = slice.map { Self.peelPunctuation($0).core.lowercased() }
                    if innerCores.contains(where: \.isEmpty) { continue }
                    let compact = innerCores.map(Self.alnumOnly).joined()
                    guard compact.count >= 3 else { continue }

                    // 1. Exact alphanumeric-compact match (handles CamelCase, snake_case, hyphens, spaced acronyms)
                    if let hit = exactCompactIndex[compact] {
                        // Avoid rewriting plain lowercase English words into identical lowercase unless casing differs
                        let rawSpanCore = slice.joined(separator: " ")
                        if rawSpanCore != hit.canonical {
                            output.append(leadPunct + hit.canonical + trailPunct)
                            idx += spanLen
                            matched = true
                            break
                        }
                    }

                    // 2. High-confidence phonetic skeleton + edit-similarity match (catches mild ASR drift)
                    if compact.count >= 5 {
                        let key = Self.phoneticSkeleton(compact)
                        if let candidates = phoneticIndex[key] {
                            var bestCandidate: TermEntry?
                            var bestSim: Double = 0.0
                            for candidate in candidates {
                                // Only rescue terms with distinctive casing/symbols or multi-word compounds
                                let isDistinctive = candidate.canonical.contains(where: { $0.isUppercase || $0 == "_" || $0 == "-" || $0 == "." })
                                    || candidate.words.count >= 2
                                guard isDistinctive else { continue }
                                let sim = Self.normalizedSimilarity(compact, candidate.compactAlnum)
                                let floor = candidate.compactAlnum.count >= 10 ? 0.78 : 0.84
                                if sim >= floor && sim > bestSim {
                                    bestSim = sim
                                    bestCandidate = candidate
                                }
                            }
                            if let hit = bestCandidate {
                                output.append(leadPunct + hit.canonical + trailPunct)
                                idx += spanLen
                                matched = true
                                break
                            }
                        }
                    }
                }
            }

            if !matched {
                output.append(tokens[idx])
                idx += 1
            }
        }

        return output.joined(separator: " ")
    }

    // MARK: - Helpers

    static func splitIdentifierAndWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        let chars = Array(text)

        for i in 0..<chars.count {
            let ch = chars[i]
            if !ch.isLetter && !ch.isNumber {
                if !current.isEmpty {
                    words.append(current.lowercased())
                    current = ""
                }
                continue
            }
            if !current.isEmpty {
                let prev = chars[i - 1]
                let nextIsLower = (i + 1 < chars.count) && chars[i + 1].isLowercase
                let camelBoundary = (prev.isLowercase && ch.isUppercase)
                    || (prev.isUppercase && ch.isUppercase && nextIsLower)
                    || (prev.isLetter && ch.isNumber)
                    || (prev.isNumber && ch.isLetter)
                if camelBoundary {
                    words.append(current.lowercased())
                    current = ""
                }
            }
            current.append(ch)
        }
        if !current.isEmpty {
            words.append(current.lowercased())
        }
        return words
    }

    static func alnumOnly(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func phoneticSkeleton(_ compactLower: String) -> String {
        var out = ""
        out.reserveCapacity(compactLower.count)
        let normalized = compactLower
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "ck", with: "k")
            .replacingOccurrences(of: "qu", with: "kw")
            .replacingOccurrences(of: "x", with: "ks")
        var prev: Character?
        for (i, ch) in normalized.enumerated() {
            let mapped: Character
            switch ch {
            case "c": mapped = "k"
            case "z": mapped = "s"
            case "y": mapped = "i"
            default: mapped = ch
            }
            // Keep first char, digits, and consonants; drop interior vowels to tolerate vowel drift.
            let isVowel = "aeiou".contains(mapped)
            if i > 0 && isVowel { continue }
            if mapped != prev {
                out.append(mapped)
                prev = mapped
            }
        }
        return out
    }

    static func peelPunctuation(_ token: String) -> (leading: String, core: String, trailing: String) {
        let chars = Array(token)
        var start = 0
        var end = chars.count
        let boundaryChars = CharacterSet.punctuationCharacters.union(.symbols)

        while start < end {
            let scalars = chars[start].unicodeScalars
            if scalars.allSatisfy({ boundaryChars.contains($0) }) {
                start += 1
            } else {
                break
            }
        }
        while end > start {
            let scalars = chars[end - 1].unicodeScalars
            if scalars.allSatisfy({ boundaryChars.contains($0) }) {
                end -= 1
            } else {
                break
            }
        }
        let leading = start > 0 ? String(chars[0..<start]) : ""
        let core = start < end ? String(chars[start..<end]) : ""
        let trailing = end < chars.count ? String(chars[end..<chars.count]) : ""
        return (leading, core, trailing)
    }

    static func normalizedSimilarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        let lhs = Array(a)
        let rhs = Array(b)
        let maxLen = max(lhs.count, rhs.count)
        guard maxLen > 0 else { return 1.0 }
        var prev = Array(0...rhs.count)
        var curr = [Int](repeating: 0, count: rhs.count + 1)
        for i in 1...lhs.count {
            curr[0] = i
            for j in 1...rhs.count {
                let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
                curr[j] = min(
                    prev[j] + 1,
                    min(curr[j - 1] + 1, prev[j - 1] + cost)
                )
            }
            swap(&prev, &curr)
        }
        return 1.0 - (Double(prev[rhs.count]) / Double(maxLen))
    }
}

/// Pure, sub-millisecond local "Intent-1" ghost-completion and early-commit engine.
/// Narrows live streaming partials against desktop commands, Voice Macros, open repo symbols,
/// active window identifiers, and recent user phrases.
public enum DeterministicIntentPredictor {
    public struct Context: Sendable {
        public let isCommandMode: Bool
        public let repoSymbols: [String]
        public let activeWindowTerms: [String]
        public let dictionaryTerms: [String]
        public let recentPhrases: [String]
        public let macros: [VoiceActionMacro]
        public let visibleAXLabels: [String]

        public init(
            isCommandMode: Bool = false,
            repoSymbols: [String] = [],
            activeWindowTerms: [String] = [],
            dictionaryTerms: [String] = [],
            recentPhrases: [String] = [],
            macros: [VoiceActionMacro] = [],
            visibleAXLabels: [String] = []
        ) {
            self.isCommandMode = isCommandMode
            self.repoSymbols = repoSymbols
            self.activeWindowTerms = activeWindowTerms
            self.dictionaryTerms = dictionaryTerms
            self.recentPhrases = recentPhrases
            self.macros = macros
            self.visibleAXLabels = visibleAXLabels
        }
    }

    private static let builtInCommandPhrases: [String] = [
        "scroll down", "scroll up", "scroll left", "scroll right",
        "new tab", "close tab", "reopen tab", "next tab", "previous tab",
        "go back", "go forward", "refresh page", "select all",
        "copy that", "paste that", "undo that", "redo", "save file",
        "minimize window", "hide app", "full screen", "spotlight",
        "switch window", "switch app", "zoom in", "zoom out",
    ]

    /// Predicts a single high-confidence ghost completion for a live streaming partial.
    public static func predict(
        partial: String,
        context: Context
    ) -> DeterministicGhostPrediction? {
        let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return nil }
        let lower = trimmed.lowercased()

        // 1. In Command Mode, prioritize closed desktop commands & visible AX targets.
        if context.isCommandMode {
            if let axPrediction = predictCommandClick(partial: trimmed, lower: lower, labels: context.visibleAXLabels) {
                return axPrediction
            }
            if let cmdPrediction = matchPrefixCandidate(
                partial: trimmed,
                lower: lower,
                candidates: builtInCommandPhrases,
                source: .desktopCommand,
                attachFastAction: true
            ) {
                return cmdPrediction
            }
        }

        // 2. Voice Action Macro trigger completion (e.g., "send briefing to..." -> "send briefing to ember")
        let macroTriggers = context.macros
            .filter(\.enabled)
            .flatMap(\.triggers)
        if let macroPred = matchPrefixCandidate(
            partial: trimmed,
            lower: lower,
            candidates: macroTriggers,
            source: .voiceMacro,
            attachFastAction: false
        ) {
            return macroPred
        }

        // 3. Last-token symbol completion for code/window/dictionary identifiers
        //    (e.g., "refactor CoreMLPara" -> "refactor CoreMLParakeetTranscriber")
        if let symbolPred = predictTrailingIdentifier(
            partial: trimmed,
            repoSymbols: context.repoSymbols,
            windowTerms: context.activeWindowTerms,
            dictionaryTerms: context.dictionaryTerms
        ) {
            return symbolPred
        }

        // 4. Recent-phrase completion (e.g., repeating a frequent prompt opener)
        if let recentPred = matchPrefixCandidate(
            partial: trimmed,
            lower: lower,
            candidates: context.recentPhrases,
            source: .recentPhrase,
            attachFastAction: false
        ) {
            return recentPred
        }

        return nil
    }

    /// Deterministic early-endpointing gate for Command Mode:
    /// returns the fast action when a short, crisp, **reversible** command has stabilized
    /// after ~0.30s of silence (cutting ~450–500 ms off the standard 0.80s VAD tail).
    public static func earlyCommitCommand(
        partial: String,
        silenceSeconds: TimeInterval,
        utteranceSeconds: TimeInterval
    ) -> NativeDesktopFastAction? {
        guard silenceSeconds >= 0.30, utteranceSeconds >= 0.18, utteranceSeconds <= 2.4 else {
            return nil
        }
        let trimmed = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        // Never early-commit if the speaker appears to be starting a conjunction/chain.
        let trailingIncomplete = [" and", " then", " to", " for", " on", " in", " with", " the", " a"]
        if trailingIncomplete.contains(where: { lower.hasSuffix($0) }) {
            return nil
        }

        guard let action = NativeDesktopFastPath.match(trimmed) else { return nil }
        // Safety rail: never early-fire destructive commands or open-ended type_text/search!
        if action.isDestructive || action.tool == "type_text" || action.tool == "open_url" {
            return nil
        }
        return action
    }

    // MARK: - Private Matchers

    private static func predictCommandClick(
        partial: String,
        lower: String,
        labels: [String]
    ) -> DeterministicGhostPrediction? {
        guard !labels.isEmpty else { return nil }
        for prefix in ["click on ", "click ", "press ", "tap "] where lower.hasPrefix(prefix) {
            let typedTarget = String(partial.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard typedTarget.count >= 2 else { return nil }
            let targetLower = typedTarget.lowercased()
            if let hit = labels.first(where: {
                let candLower = $0.lowercased()
                return candLower.hasPrefix(targetLower) && candLower.count > targetLower.count
            }) {
                let suffix = String(hit.dropFirst(typedTarget.count))
                let full = partial + suffix
                return DeterministicGhostPrediction(
                    fullText: full,
                    ghostSuffix: suffix,
                    confidence: 0.92,
                    source: .desktopCommand,
                    fastAction: NativeDesktopFastAction(tool: "click_element", stringArgs: ["label": hit])
                )
            }
        }
        return nil
    }

    private static func matchPrefixCandidate(
        partial: String,
        lower: String,
        candidates: [String],
        source: DeterministicPredictionSource,
        attachFastAction: Bool
    ) -> DeterministicGhostPrediction? {
        var best: String?
        for cand in candidates {
            let trimmedCand = cand.trimmingCharacters(in: .whitespacesAndNewlines)
            let candLower = trimmedCand.lowercased()
            guard candLower.hasPrefix(lower), candLower.count > lower.count else { continue }
            if best == nil || trimmedCand.count < best!.count {
                best = trimmedCand
            }
        }
        guard let hit = best else { return nil }
        let suffix = String(hit.dropFirst(partial.count))
        guard !suffix.isEmpty else { return nil }
        let coverage = Double(partial.count) / Double(hit.count)
        let confidence = min(0.98, 0.65 + coverage * 0.33)
        return DeterministicGhostPrediction(
            fullText: partial + suffix,
            ghostSuffix: suffix,
            confidence: confidence,
            source: source,
            fastAction: attachFastAction ? NativeDesktopFastPath.match(hit) : nil
        )
    }

    private static func predictTrailingIdentifier(
        partial: String,
        repoSymbols: [String],
        windowTerms: [String],
        dictionaryTerms: [String]
    ) -> DeterministicGhostPrediction? {
        // Extract the trailing word fragment being spoken
        guard let lastWordRange = partial.range(of: #"[A-Za-z0-9_\-\.]+$"#, options: .regularExpression) else {
            return nil
        }
        let fragment = String(partial[lastWordRange])
        guard fragment.count >= 4 else { return nil }
        let fragLower = fragment.lowercased()

        let pools: [(DeterministicPredictionSource, [String])] = [
            (.repoSymbol, repoSymbols),
            (.activeWindow, windowTerms),
            (.personalDictionary, dictionaryTerms),
        ]

        for (source, pool) in pools {
            if let hit = pool.first(where: {
                let clean = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanLower = clean.lowercased()
                return cleanLower.hasPrefix(fragLower) && clean.count > fragment.count
            }) {
                let prefixBeforeFragment = String(partial[..<lastWordRange.lowerBound])
                let suffix = String(hit.dropFirst(fragment.count))
                return DeterministicGhostPrediction(
                    fullText: prefixBeforeFragment + hit,
                    ghostSuffix: suffix,
                    confidence: 0.86,
                    source: source
                )
            }
        }
        return nil
    }
}
