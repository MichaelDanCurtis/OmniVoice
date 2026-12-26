import Foundation

/// Shared by final dictation and Ember. Never interpret the resulting text as a command.
public enum SpeechPhrasing {
    public enum Mode: String, Codable, Sendable {
        case off, local, astra

        public var endOfTurnSilence: Double { self == .off ? 0.85 : 1.65 }
    }

    public struct Word: Equatable, Sendable {
        public let text: String
        public let start: Double

        public init(_ text: String, start: Double) {
            self.text = text
            self.start = start
        }
    }

    // Token end times can include silence. Find quiet frames in the PCM between
    // word onsets, then attribute a gap only when the text matches the timeline.
    public static func local(_ text: String, words: [Word], samples: [Float]) -> String {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard tokens.count > 1, tokens.count == words.count, !samples.isEmpty else { return text }
        let duration = Double(samples.count) / 16000
        for (token, word) in zip(tokens, words) {
            guard word.start.isFinite, word.start >= 0, word.start <= duration,
                  key(token) == key(word.text) else { return text }
        }

        let frame = 160 // 10 ms at 16 kHz
        var energy = [Float]()
        for start in stride(from: 0, through: samples.count - frame, by: frame) {
            let sum = samples[start..<(start + frame)].reduce(Float.zero) { $0 + $1 * $1 }
            guard sum.isFinite else { return text }
            energy.append((sum / Float(frame)).squareRoot())
        }
        guard let peak = energy.max(), peak > 0.003 else { return text }
        let floor = min(0.012, peak * 0.055)
        var pauses = [Int](repeating: 0, count: words.count)
        let keys = tokens.map { key($0) }
        for i in 1..<words.count {
            guard words[i].start >= words[i-1].start else { return text }
            let first = Int(words[i-1].start * 100)
            let last = min(energy.count, Int(words[i].start * 100) + 8)
            guard first < last else { continue }
            var run = 0, longest = 0
            var quietEnd = first
            for j in first..<last {
                run = energy[j] < floor ? run + 1 : 0
                if run > longest { longest = run; quietEnd = j + 1 }
            }
            // Onsets can lead the first voiced frame by several hundred ms.
            // Follow an existing gap to its end without searching for new ones.
            if quietEnd == last, longest > 0 {
                while quietEnd < min(energy.count, last + 35), energy[quietEnd] < floor {
                    quietEnd += 1
                    longest += 1
                }
            }
            guard longest >= 32, last - quietEnd <= 30, quietEnd - longest > first,
                  energy[max(0, quietEnd - longest - 40)..<(quietEnd - longest)].contains(where: { $0 > floor * 2 }),
                  energy[quietEnd..<min(energy.count, last + 40)].contains(where: { $0 > floor * 2 })
            else { continue }

            let left = tokens[i-1], right = tokens[i]
            guard editable(stem(left)), right.first?.isLetter == true,
                  !text[left.endIndex..<right.startIndex].contains(where: \.isNewline)
            else { continue }
            pauses[i-1] = longest
        }

        var edits: [Int: String] = [:]
        let unfinished = ["think", "want", "need", "believe", "suspect", "guess", "mean", "that", "if", "when", "because", "and", "but", "what"]
        for i in 1..<words.count where pauses[i-1] > 0 {
            let longest = pauses[i-1]
            let left = tokens[i-1]
            let next = keys[i]
            let openClause = unfinished.contains(keys[i-1])
            // Keep ordinary sentence boundaries, including "We finished. Wait here."
            if left.last == ".", !openClause { continue }
            let leadIn = ["well", "actually", "honestly", "anyway", "so", "yeah", "however"]
            let continuation = ["and", "but", "because", "though", "which", "or", "so"]
            if ["sorry", "wait", "correction"].contains(next) {
                edits[i-1] = " —"
            } else if left.last == "." {
                if longest >= 70 { edits[i-1] = "…" }
            } else if longest >= 85 && ["i", "we", "it", "they", "he", "she", "that", "this", "you", "then"].contains(next)
                        && !openClause && keys[i-1] != "know" {
                edits[i-1] = "."
            } else if longest >= 70 {
                edits[i-1] = "…"
            } else if leadIn.contains(key(left)) || continuation.contains(next) || longest >= 52 {
                edits[i-1] = ","
            }
        }
        // An aside needs a pause at BOTH edges and a plausible return to
        // an unfinished clause. Bound the search to a short uninterrupted phrase.
        let openers = [["and", "this"], ["and", "i"], ["and", "by", "the", "way"],
                       ["by", "the", "way"], ["if", "i"], ["to", "be"], ["for", "what"]]
        let resumptions = ["i", "we", "it", "he", "she", "they", "you", "that", "this", "the", "to"]
        for start in 1..<words.count where pauses[start-1] > 0 && unfinished.contains(keys[start-1]) {
            guard openers.contains(where: { keys[start...].starts(with: $0) }) else { continue }
            let limit = min(words.count - 1, start + 14)
            guard let end = (start..<limit).first(where: { pauses[$0] > 0 }),
                  end >= start + 2, resumptions.contains(keys[end+1]),
                  tokens[start..<end].allSatisfy({ !$0.contains(where: { ".!?".contains($0) }) }),
                  !text[tokens[start].startIndex..<tokens[end].endIndex].contains(where: \.isNewline)
            else { continue }
            edits[start-1] = " —"
            edits[end] = " —"
        }
        return render(text, tokens, edits)
    }

    private static func key(_ token: some StringProtocol) -> String {
        String(token).trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    private static func editable(_ token: Substring) -> Bool {
        token.last?.isLetter == true && token.allSatisfy { $0.isLetter || "'’‑-".contains($0) }
    }

    // Recognizers can split one thought into fragments.
    private static func stem(_ token: Substring) -> Substring {
        token.last == "," || token.last == "." ? token.dropLast() : token
    }

    // Reconstruct from source tokens, keeping technical names and whitespace.
    static func render(_ text: String, _ tokens: [Substring], _ edits: [Int: String]) -> String {
        var out = ""
        var cursor = text.startIndex
        var capitalize = false
        var join = false
        let joinWords = ["And", "But", "So", "If", "Maybe", "Sorry", "We", "They", "It", "You",
                         "That", "This", "He", "She", "The", "To", "By", "For", "Wait", "Correction"]
        for (i, token) in tokens.enumerated() {
            out += text[cursor..<token.startIndex]
            let bare = stem(token)
            var mark = editable(bare) ? edits[i] : nil
            if token.last == ".", mark != nil {
                if ![" —", "…"].contains(mark ?? "") || i + 1 == tokens.count ||
                    bare.count < 2 || bare.allSatisfy(\.isUppercase) { mark = nil }
            }
            let source = mark == nil ? token : bare
            if capitalize, editable(bare), bare.allSatisfy(\.isLowercase), let initial = source.first {
                out += initial.uppercased() + source.dropFirst()
            } else if join, joinWords.contains(String(bare)), let initial = source.first {
                out += initial.lowercased() + source.dropFirst()
            } else {
                out += source
            }
            capitalize = false
            join = token.last == "." && mark != nil
            if let mark {
                out += mark
                capitalize = [".", "?", "!"].contains(mark)
            }
            cursor = token.endIndex
        }
        out += text[cursor...]
        return out
    }
}
