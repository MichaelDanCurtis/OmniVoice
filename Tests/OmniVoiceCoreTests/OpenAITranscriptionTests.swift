import Foundation
import XCTest
@testable import OmniVoiceCore

final class OpenAITranscriptionTests: XCTestCase {
    func testServiceModeDecodesLegacyDeepgramOnlyPreferences() throws {
        let legacy = #"{"enabled":true,"deepgramModel":"nova-3","deepgramLanguage":"en","deepgramSmartFormat":true,"deepgramDiarize":false}"#
        let cfg = try JSONDecoder().decode(ServiceModeConfiguration.self, from: Data(legacy.utf8))
        XCTAssertTrue(cfg.enabled)
        XCTAssertEqual(cfg.transcriptionProvider, .deepgram)
        XCTAssertEqual(cfg.openAIModel, .gptTranscribe)
        XCTAssertEqual(cfg.resolvedOpenAIRealtimeModel, "gpt-live-transcribe")
        XCTAssertTrue(cfg.openAILiveStreaming)
        XCTAssertFalse(cfg.cloudDiarizationActive)
    }

    func testServiceModeRoundTripsOpenAISettingsAndToleratesUnknownValues() throws {
        var cfg = ServiceModeConfiguration()
        cfg.transcriptionProvider = .openAI
        cfg.openAIModel = .gpt4oMiniTranscribe
        cfg.openAILiveStreaming = false
        let decoded = try JSONDecoder().decode(ServiceModeConfiguration.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(decoded, cfg)
        XCTAssertFalse(decoded.cloudDiarizationActive, "OpenAI never claims cloud diarization")

        let future = #"{"transcriptionProvider":"some-future-vendor","openAIModel":"gpt-9-transcribe"}"#
        let tolerant = try JSONDecoder().decode(ServiceModeConfiguration.self, from: Data(future.utf8))
        XCTAssertEqual(tolerant.transcriptionProvider, .deepgram)
        XCTAssertEqual(tolerant.openAIModel, .gptTranscribe)
    }

    func testLanguageCodeMapping() {
        XCTAssertNil(OpenAITranscriptionAPIHelper.languageCode(from: "multi"))
        XCTAssertNil(OpenAITranscriptionAPIHelper.languageCode(from: " "))
        XCTAssertEqual(OpenAITranscriptionAPIHelper.languageCode(from: "en-US"), "en")
        XCTAssertEqual(OpenAITranscriptionAPIHelper.languageCode(from: "ja"), "ja")
    }

    func testVocabularyPromptDedupesAndSkipsJunk() {
        let prompt = OpenAITranscriptionAPIHelper.vocabularyPrompt(["OmniCadence", "omnicadence", "x", "Ember"])
        XCTAssertEqual(prompt, "Vocabulary: OmniCadence, Ember.")
        XCTAssertNil(OpenAITranscriptionAPIHelper.vocabularyPrompt([]))
    }

    func testMultipartBodyContainsFieldsAndAudio() throws {
        let wav = Data([0x52, 0x49, 0x46, 0x46, 0x01, 0x02])
        let body = OpenAITranscriptionAPIHelper.transcriptionMultipartBody(
            wavData: wav,
            model: .gptTranscribe,
            language: "en",
            prompt: "Vocabulary: Ember.",
            boundary: "B"
        )
        XCTAssertEqual(body.contentType, "multipart/form-data; boundary=B")
        let text = String(decoding: body.data, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"model\"\r\n\r\ngpt-transcribe\r\n"))
        XCTAssertTrue(text.contains("name=\"language\"\r\n\r\nen\r\n"))
        XCTAssertTrue(text.contains("name=\"prompt\"\r\n\r\nVocabulary: Ember.\r\n"))
        XCTAssertTrue(text.contains("filename=\"audio.wav\"\r\nContent-Type: audio/wav"))
        XCTAssertTrue(text.hasSuffix("\r\n--B--\r\n"))
        XCTAssertNotNil(body.data.range(of: wav))

        let noOptional = OpenAITranscriptionAPIHelper.transcriptionMultipartBody(
            wavData: wav, model: .whisper1, language: nil, prompt: nil, boundary: "B"
        )
        let plain = String(decoding: noOptional.data, as: UTF8.self)
        XCTAssertFalse(plain.contains("name=\"language\""))
        XCTAssertFalse(plain.contains("name=\"prompt\""))
    }

    func testParsesTranscriptionTextAndErrors() {
        XCTAssertEqual(
            OpenAITranscriptionAPIHelper.parseTranscriptionText(from: Data(#"{"text":"  Hello there. "}"#.utf8)),
            "Hello there."
        )
        XCTAssertEqual(
            OpenAITranscriptionAPIHelper.parseErrorMessage(from: Data(#"{"error":{"message":"Incorrect API key provided","code":"invalid_api_key"}}"#.utf8)),
            "Incorrect API key provided"
        )
    }

    func testRealtimeURLAndSessionUpdate() throws {
        let url = try XCTUnwrap(OpenAITranscriptionAPIHelper.realtimeTranscriptionURL(baseURL: URL(string: "https://api.openai.com/v1")!))
        XCTAssertEqual(url.absoluteString, "wss://api.openai.com/v1/realtime?intent=transcription")

        let json = OpenAITranscriptionAPIHelper.realtimeSessionUpdateJSON(model: "gpt-live-transcribe", language: "en", prompt: nil)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(root["type"] as? String, "session.update")
        let session = try XCTUnwrap(root["session"] as? [String: Any])
        XCTAssertEqual(session["type"] as? String, "transcription")
        let input = try XCTUnwrap((session["audio"] as? [String: Any])?["input"] as? [String: Any])
        XCTAssertTrue(input["turn_detection"] is NSNull)
        let format = try XCTUnwrap(input["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "audio/pcm")
        XCTAssertEqual(format["rate"] as? Int, 24_000)
        let transcription = try XCTUnwrap(input["transcription"] as? [String: Any])
        XCTAssertEqual(transcription["model"] as? String, "gpt-live-transcribe")
        XCTAssertEqual(transcription["language"] as? String, "en")
        XCTAssertNil(transcription["prompt"])
    }

    func testRealtimeAppendIsBase64() throws {
        let json = OpenAITranscriptionAPIHelper.realtimeAppendJSON(pcm16: Data([1, 2, 3]))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(root["type"] as? String, "input_audio_buffer.append")
        XCTAssertEqual(root["audio"] as? String, "AQID")
    }

    func testParsesRealtimeEvents() {
        typealias H = OpenAITranscriptionAPIHelper
        XCTAssertEqual(H.parseRealtimeEvent(#"{"type":"session.updated"}"#), .sessionReady)
        XCTAssertEqual(H.parseRealtimeEvent(#"{"type":"input_audio_buffer.committed","item_id":"i1"}"#), .committed(itemID: "i1"))
        XCTAssertEqual(
            H.parseRealtimeEvent(#"{"type":"conversation.item.input_audio_transcription.delta","item_id":"i1","delta":"Hel"}"#),
            .delta(itemID: "i1", text: "Hel")
        )
        XCTAssertEqual(
            H.parseRealtimeEvent(#"{"type":"conversation.item.input_audio_transcription.completed","item_id":"i1","transcript":"Hello."}"#),
            .completed(itemID: "i1", transcript: "Hello.")
        )
        XCTAssertEqual(
            H.parseRealtimeEvent(#"{"type":"error","error":{"code":"input_audio_buffer_commit_empty","message":"buffer too small"}}"#),
            .error(code: "input_audio_buffer_commit_empty", message: "buffer too small")
        )
        XCTAssertEqual(H.parseRealtimeEvent(#"{"type":"rate_limits.updated"}"#), .other(type: "rate_limits.updated"))
        XCTAssertNil(H.parseRealtimeEvent("not json"))
    }

    func testCommitPolicyCommitsAfterSpeechThenSilence() {
        var policy = RealtimeCommitPolicy()
        XCTAssertEqual(policy.ingest(durationMs: 200, rms: 0.0), .none)
        for _ in 0..<4 { XCTAssertEqual(policy.ingest(durationMs: 100, rms: 0.1), .none) }
        XCTAssertTrue(policy.hasCommittableSpeech)
        var action = RealtimeCommitPolicy.Action.none
        for _ in 0..<7 { action = policy.ingest(durationMs: 100, rms: 0.001) }
        XCTAssertEqual(action, .commit)
    }

    func testCommitPolicyClearsLongSilenceAndForceCommitsLongSpeech() {
        var silent = RealtimeCommitPolicy(maxUncommittedMs: 1_000)
        var action = RealtimeCommitPolicy.Action.none
        for _ in 0..<10 { action = silent.ingest(durationMs: 100, rms: 0.0) }
        XCTAssertEqual(action, .clear, "Pure silence is discarded, never transcribed")
        XCTAssertFalse(silent.hasCommittableSpeech)

        var talker = RealtimeCommitPolicy(maxUncommittedMs: 1_000)
        for _ in 0..<10 { action = talker.ingest(durationMs: 100, rms: 0.2) }
        XCTAssertEqual(action, .commit, "Non-stop speech is committed at the max window")
    }

    func testResamplerDownsamplesAndUpsamples() {
        let samples: [Int16] = [100, 300, 1_000, 3_000, -200, -400]
        let data = samples.withUnsafeBufferPointer { Data(buffer: $0) }

        let down = PCM16Resampler.resample(data, from: 48_000, to: 24_000)
        let downSamples = down.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }
        XCTAssertEqual(downSamples, [200, 2_000, -300])

        let same = PCM16Resampler.resample(data, from: 24_000, to: 24_000)
        XCTAssertEqual(same, data)

        let up = PCM16Resampler.resample(data, from: 16_000, to: 24_000)
        XCTAssertEqual(up.count / 2, 9)

        XCTAssertEqual(PCM16Resampler.durationMs(byteCount: 48_000, sampleRate: 24_000), 1_000)
        XCTAssertEqual(PCM16Resampler.rmsLevel(Data()), 0)
        XCTAssertGreaterThan(PCM16Resampler.rmsLevel(data), 0)
    }
}
