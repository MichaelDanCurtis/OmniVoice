import Foundation
import XCTest
@testable import OmniVoiceCore

final class SpeechPhrasingTests: XCTestCase, @unchecked Sendable {
    private func clip(_ text: String, gaps: [Int]) -> ([SpeechPhrasing.Word], [Float]) {
        var samples: [Float] = []
        var words: [SpeechPhrasing.Word] = []
        for (i, word) in text.split(whereSeparator: \.isWhitespace).enumerated() {
            words.append(.init(String(word), start: Double(samples.count) / 16000))
            samples.append(contentsOf: repeatElement(0.2, count: 3200))
            if i < gaps.count { samples.append(contentsOf: repeatElement(0, count: gaps[i] * 16)) }
        }
        return (words, samples)
    }

    private func local(_ text: String, _ gaps: [Int]) -> String {
        let (words, samples) = clip(text, gaps: gaps)
        return SpeechPhrasing.local(text, words: words, samples: samples)
    }

    func testSameWordsDifferentPauses() {
        XCTAssertEqual(local("Well I think maybe", [100, 80, 200]), "Well I think maybe")
        XCTAssertEqual(local("Well I think maybe", [400, 80, 800]), "Well, I think… maybe")
        XCTAssertEqual(local("We can stop we can listen", [50, 50, 1020, 0, 0]), "We can stop. We can listen")
        XCTAssertEqual(local("I want sorry I need", [0, 440, 80, 0]), "I want — sorry I need")
    }

    func testPunctuationWhitespaceAndTechnicalNames() {
        XCTAssertEqual(local("Well,  I\nthink maybe?", [430, 900, 800]), "Well,  I\nthink… maybe?")
        XCTAssertEqual(local("Try foo.swift v1.2.3 again", [0, 900, 800]), "Try foo.swift v1.2.3 again")
        XCTAssertEqual(local("Well... so what", [900, 0]), "Well... so what")
        XCTAssertEqual(local("Well, I think", [800, 0]), "Well… I think")
    }

    func testBadTimingOrUnmatchedTextDoesNothing() {
        let text = "Well then"
        let (words, samples) = clip(text, gaps: [800])
        XCTAssertEqual(SpeechPhrasing.local(text, words: [], samples: samples), text)
        XCTAssertEqual(SpeechPhrasing.local("Well now", words: words, samples: samples), "Well now")
        for offsets in [[0.1, 0.0], [0, Double.nan], [-1, 1], [0, 100]] {
            let timeline: [SpeechPhrasing.Word] = [.init("Well", start: offsets[0]), .init("then", start: offsets[1])]
            XCTAssertEqual(SpeechPhrasing.local(text, words: timeline, samples: samples), text)
        }
        var truncated = samples
        truncated.replaceSubrange(16000..., with: repeatElement(0, count: 3200))
        XCTAssertEqual(SpeechPhrasing.local(text, words: words, samples: truncated), text)
        XCTAssertEqual(SpeechPhrasing.local(text, words: words, samples: [0]), text)
    }

    func testOptInAndFallback() async {
        let text = "Well then"
        let (words, samples) = clip(text, gaps: [420])
        for mode in [SpeechPhrasing.Mode.off, .local, .astra] {
            let output = await AudioPunctuation.format(text, samples: samples, words: words, mode: mode, provider: nil)
            XCTAssertEqual(output, mode == .off ? text : "Well, then")
        }
        var provider = TextLLMProviderConfiguration(provider: .openAI, authMode: .apiKey)
        XCTAssertFalse(AudioPunctuation.available(provider))
        provider.apiKey = "unit-test-placeholder"
        XCTAssertTrue(AudioPunctuation.available(provider))
        provider.enabled = false
        XCTAssertFalse(AudioPunctuation.available(provider))
        provider.enabled = true
        provider.baseURL = "https://example.invalid/v1"
        XCTAssertFalse(AudioPunctuation.available(provider))
    }

    func testPreferences() throws {
        let decoder = JSONDecoder()
        var prefs = try decoder.decode(NextGenVoiceConfiguration.self, from: Data("{}".utf8))
        XCTAssertEqual(prefs.speechPhrasing, .off)
        XCTAssertEqual(prefs.speechPhrasing.endOfTurnSilence, 0.85)
        prefs.speechPhrasing = .local
        let read = try decoder.decode(NextGenVoiceConfiguration.self, from: JSONEncoder().encode(prefs))
        XCTAssertEqual(read.speechPhrasing, .local)
        XCTAssertEqual(read.speechPhrasing.endOfTurnSilence, 1.65)
    }

    func testAudioRequest() throws {
        XCTAssertNil(try AudioPunctuation.makeBody("no audio", samples: []))
        XCTAssertNil(try AudioPunctuation.makeBody("word", samples: [0]))
        XCTAssertNil(try AudioPunctuation.makeBody("too long", samples: [Float](repeating: 0, count: 120 * 16000 + 1)))
        let body = try XCTUnwrap(AudioPunctuation.makeBody("Well then", samples: [0, .nan, 0.5, -2]))
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(request["store"] as? Bool, false)
        let input = try XCTUnwrap(request["input"] as? [[String: Any]])
        let parts = try XCTUnwrap(input.first?["content"] as? [[String: String]])
        XCTAssertEqual(parts.first?["text"], "0 Well\n1 then")
        let dataURL = try XCTUnwrap(parts.last?["audio_url"])
        let wav = try XCTUnwrap(Data(base64Encoded: String(dataURL.split(separator: ",").last!)))
        XCTAssertEqual(String(decoding: wav.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(wav.count, 44 + 8)
    }

    private func apply(_ edits: String, to text: String, status: String = "completed") throws -> String? {
        let data = try JSONSerialization.data(withJSONObject: [
            "status": status, "output": [["type": "message", "content": [
                ["type": "output_text", "text": "{\"edits\":[\(edits)]}"]
            ]]]
        ] as [String: Any])
        return try AudioPunctuation.applyResponse(data, to: text)
    }

    func testLocalAsideNeedsBothPauses() {
        let text = "I think. And this is important. We should wait."
        XCTAssertEqual(local(text, [0, 470, 0, 0, 0, 530]), "I think — and this is important — we should wait.")
        XCTAssertEqual(local(text, [0, 470, 0, 0, 0, 100]), text)
        XCTAssertEqual(local("We finished. Wait here.", [0, 990]), "We finished. Wait here.")
        XCTAssertEqual(local("I want. Sorry I need another minute.", [0, 480]), "I want — sorry I need another minute.")
    }

    func testEarlyWordOnsetInsideLongPause() {
        let text = "I think. Maybe we should wait."
        var (words, samples) = clip(text, gaps: [0, 850])
        words[2] = .init("Maybe", start: words[2].start - 0.32)
        XCTAssertEqual(SpeechPhrasing.local(text, words: words, samples: samples), "I think… maybe we should wait.")
    }

    func testPairedAsideRetainsWords() throws {
        let text = "I think and this is important we should wait."
        XCTAssertEqual(try apply(#"{"after":1,"mark":"—"},{"after":5,"mark":"—"}"#, to: text),
                       "I think — and this is important — we should wait.")
    }

    func testRejectsInvalidResponses() throws {
        let text = "Well then"
        for edit in [#"{"after":2,"mark":"?"}"#, #"{"after":-1,"mark":"?"}"#,
                     #"{"after":0,"mark":"rewrite"}"#, #"{"after":0,"mark":"…"},{"after":0,"mark":"."}"#] {
            XCTAssertNil(try apply(edit, to: text))
        }
        XCTAssertNil(try apply("", to: text, status: "incomplete"))
        XCTAssertEqual(try apply("", to: text), text)
    }
}
