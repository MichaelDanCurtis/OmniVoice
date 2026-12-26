import Foundation

/// Which cloud speech-to-text vendor Service Mode (Cloud / Outbound) uses.
public enum CloudTranscriptionProvider: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case deepgram
    case openAI = "openai"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .deepgram: "Deepgram"
        case .openAI: "OpenAI"
        }
    }

    /// Whether the vendor labels speakers itself in a single mixed stream.
    /// OpenAI live transcription does not, so conversations rely on 2-track Me/Them lanes.
    public var supportsCloudDiarization: Bool {
        switch self {
        case .deepgram: true
        case .openAI: false
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .deepgram
    }
}

/// OpenAI file-transcription models (`POST /v1/audio/transcriptions`).
public enum OpenAITranscriptionModel: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case gptTranscribe = "gpt-transcribe"
    case gpt4oTranscribe = "gpt-4o-transcribe"
    case gpt4oMiniTranscribe = "gpt-4o-mini-transcribe"
    case whisper1 = "whisper-1"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .gptTranscribe: "GPT Transcribe"
        case .gpt4oTranscribe: "GPT-4o Transcribe"
        case .gpt4oMiniTranscribe: "GPT-4o mini Transcribe"
        case .whisper1: "Whisper"
        }
    }

    public var badge: String {
        switch self {
        case .gptTranscribe: "Recommended"
        case .gpt4oTranscribe: "Previous Gen"
        case .gpt4oMiniTranscribe: "Cheapest"
        case .whisper1: "Legacy"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Self(rawValue: raw) ?? .gptTranscribe
    }
}

/// Pure request building and response parsing for OpenAI's speech-to-text APIs:
/// file transcription (REST multipart) and live transcription (Realtime WebSocket).
public enum OpenAITranscriptionAPIHelper {
    public static let defaultRealtimeModel = "gpt-live-transcribe"
    /// The Realtime API expects 24 kHz mono PCM16 for `audio/pcm` input.
    public static let realtimeSampleRate = 24_000

    // MARK: Shared

    /// Maps the Service Mode language picker value to an ISO-639-1 code, or `nil` for auto-detect.
    public static func languageCode(from serviceLanguage: String) -> String? {
        let trimmed = serviceLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "multi", trimmed != "auto" else { return nil }
        let base = trimmed.split(separator: "-").first.map(String.init) ?? trimmed
        return base.isEmpty ? nil : base
    }

    /// OpenAI has no keyterm parameter; custom vocabulary is passed as a spelling-hint prompt.
    public static func vocabularyPrompt(_ keyterms: [String], maxCount: Int = 40) -> String? {
        let terms = DeepgramAPIHelper.normalizedKeyterms(keyterms, maxCount: maxCount)
        guard !terms.isEmpty else { return nil }
        return "Vocabulary: \(terms.joined(separator: ", "))."
    }

    public static func parseErrorMessage(from data: Data) -> String {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let error = root["error"] as? [String: Any],
               let message = error["message"] as? String, !message.isEmpty {
                return message
            }
            if let message = root["message"] as? String, !message.isEmpty { return message }
            if let error = root["error"] as? String, !error.isEmpty { return error }
        }
        return String(data: data.prefix(200), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    // MARK: File transcription (REST)

    public struct MultipartBody: Sendable {
        public let boundary: String
        public let data: Data

        public var contentType: String { "multipart/form-data; boundary=\(boundary)" }
    }

    public static func transcriptionURL(baseURL: URL) -> URL {
        baseURL.appendingPathComponent("audio").appendingPathComponent("transcriptions")
    }

    public static func modelURL(baseURL: URL, model: String) -> URL {
        baseURL.appendingPathComponent("models").appendingPathComponent(model)
    }

    public static func transcriptionMultipartBody(
        wavData: Data,
        model: OpenAITranscriptionModel,
        language: String?,
        prompt: String?,
        boundary: String = "OmniCadence-\(UUID().uuidString)"
    ) -> MultipartBody {
        var body = Data()
        body.reserveCapacity(wavData.count + 512)
        func appendField(_ name: String, _ value: String) {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        appendField("model", model.rawValue)
        appendField("response_format", "json")
        appendField("temperature", "0")
        if let language, !language.isEmpty {
            appendField("language", language)
        }
        if let prompt, !prompt.isEmpty {
            appendField("prompt", prompt)
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\n".utf8))
        body.append(Data("Content-Type: audio/wav\r\n\r\n".utf8))
        body.append(wavData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return MultipartBody(boundary: boundary, data: body)
    }

    public static func parseTranscriptionText(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = root["text"] as? String else {
            return nil
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Live transcription (Realtime WebSocket)

    /// `wss://…/v1/realtime?intent=transcription` — no `model` query item, so the server opens a
    /// transcription-only session instead of a conversational voice session.
    public static func realtimeTranscriptionURL(baseURL: URL) -> URL? {
        guard var components = URLComponents(url: baseURL.appendingPathComponent("realtime"), resolvingAgainstBaseURL: false) else {
            return nil
        }
        switch components.scheme?.lowercased() {
        case "https": components.scheme = "wss"
        case "http": components.scheme = "ws"
        default: break
        }
        components.queryItems = [URLQueryItem(name: "intent", value: "transcription")]
        return components.url
    }

    public static func realtimeSessionUpdateJSON(model: String, language: String?, prompt: String?) -> String {
        var transcription: [String: Any] = ["model": model]
        if let language, !language.isEmpty { transcription["language"] = language }
        if let prompt, !prompt.isEmpty { transcription["prompt"] = prompt }
        let payload: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "transcription",
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": realtimeSampleRate],
                        "transcription": transcription,
                        // Client-side commits: OmniCadence decides turn boundaries locally.
                        "turn_detection": NSNull(),
                    ],
                ],
            ],
        ]
        return jsonString(payload)
    }

    public static func realtimeAppendJSON(pcm16: Data) -> String {
        jsonString(["type": "input_audio_buffer.append", "audio": pcm16.base64EncodedString()])
    }

    public static let realtimeCommitJSON = #"{"type":"input_audio_buffer.commit"}"#
    public static let realtimeClearJSON = #"{"type":"input_audio_buffer.clear"}"#

    public enum RealtimeEvent: Equatable, Sendable {
        case sessionReady
        case committed(itemID: String)
        case delta(itemID: String, text: String)
        case completed(itemID: String, transcript: String)
        case failed(itemID: String?, message: String)
        case error(code: String?, message: String)
        case other(type: String)
    }

    public static func parseRealtimeEvent(_ text: String) -> RealtimeEvent? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["type"] as? String else {
            return nil
        }
        let itemID = root["item_id"] as? String
        switch type {
        case "session.created", "session.updated", "transcription_session.created", "transcription_session.updated":
            return .sessionReady
        case "input_audio_buffer.committed":
            guard let itemID else { return .other(type: type) }
            return .committed(itemID: itemID)
        case "conversation.item.input_audio_transcription.delta":
            guard let itemID else { return .other(type: type) }
            return .delta(itemID: itemID, text: (root["delta"] as? String) ?? "")
        case "conversation.item.input_audio_transcription.completed":
            guard let itemID else { return .other(type: type) }
            return .completed(itemID: itemID, transcript: (root["transcript"] as? String) ?? "")
        case "conversation.item.input_audio_transcription.failed":
            let error = root["error"] as? [String: Any]
            return .failed(itemID: itemID, message: (error?["message"] as? String) ?? "Transcription failed")
        case "error":
            let error = root["error"] as? [String: Any]
            return .error(
                code: error?["code"] as? String,
                message: (error?["message"] as? String) ?? "OpenAI Realtime error"
            )
        default:
            return .other(type: type)
        }
    }

    private static func jsonString(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return string
    }
}

/// Decides when to commit (or discard) the uncommitted Realtime audio buffer using a cheap
/// local energy gate, so long dictations and conversations finalize turn-by-turn and pure
/// silence is never sent for transcription (which is where cloud ASR hallucinates "Thank you.").
public struct RealtimeCommitPolicy: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case none
        case commit
        case clear
    }

    public var speechRMSThreshold: Float
    public var silenceToCommitMs: Int
    public var minSpeechMs: Int
    public var maxUncommittedMs: Int

    public private(set) var uncommittedMs = 0
    public private(set) var speechMsSinceCommit = 0
    public private(set) var trailingSilenceMs = 0

    public init(
        speechRMSThreshold: Float = 0.012,
        silenceToCommitMs: Int = 700,
        minSpeechMs: Int = 300,
        maxUncommittedMs: Int = 15_000
    ) {
        self.speechRMSThreshold = speechRMSThreshold
        self.silenceToCommitMs = silenceToCommitMs
        self.minSpeechMs = minSpeechMs
        self.maxUncommittedMs = maxUncommittedMs
    }

    /// The Realtime API rejects commits of less than ~100 ms of audio.
    public var hasCommittableSpeech: Bool {
        speechMsSinceCommit > 0 && uncommittedMs >= 100
    }

    public mutating func ingest(durationMs: Int, rms: Float) -> Action {
        guard durationMs > 0 else { return .none }
        uncommittedMs += durationMs
        if rms >= speechRMSThreshold {
            speechMsSinceCommit += durationMs
            trailingSilenceMs = 0
        } else {
            trailingSilenceMs += durationMs
        }

        if speechMsSinceCommit >= minSpeechMs, trailingSilenceMs >= silenceToCommitMs {
            return .commit
        }
        if uncommittedMs >= maxUncommittedMs {
            return speechMsSinceCommit > 0 ? .commit : .clear
        }
        return .none
    }

    public mutating func reset() {
        uncommittedMs = 0
        speechMsSinceCommit = 0
        trailingSilenceMs = 0
    }
}

/// Stateless mono PCM16 helpers for feeding 24 kHz Realtime sessions from arbitrary device rates.
public enum PCM16Resampler {
    public static func resample(_ data: Data, from sourceRate: Int, to targetRate: Int) -> Data {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0, sourceRate > 0, targetRate > 0 else { return Data() }
        guard sourceRate != targetRate else { return data }

        let ratio = Double(sourceRate) / Double(targetRate)
        let outCount = max(1, Int((Double(sampleCount) / ratio).rounded(.down)))
        var out = [Int16](repeating: 0, count: outCount)
        data.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            if ratio >= 1.0 {
                // Downsample: box-average each output window (cheap anti-aliasing).
                for i in 0..<outCount {
                    let start = Int(Double(i) * ratio)
                    let end = min(sampleCount, max(start + 1, Int(Double(i + 1) * ratio)))
                    var sum = 0
                    for j in start..<end { sum += Int(src[j]) }
                    out[i] = Int16(clamping: sum / max(1, end - start))
                }
            } else {
                // Upsample: linear interpolation.
                for i in 0..<outCount {
                    let position = Double(i) * ratio
                    let index = Int(position)
                    let fraction = position - Double(index)
                    let a = Double(src[min(index, sampleCount - 1)])
                    let b = Double(src[min(index + 1, sampleCount - 1)])
                    out[i] = Int16(clamping: Int((a + (b - a) * fraction).rounded()))
                }
            }
        }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Root-mean-square level normalized to 0…1.
    public static func rmsLevel(_ data: Data) -> Float {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return 0 }
        var sumSquares: Double = 0
        data.withUnsafeBytes { raw in
            let src = raw.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                let v = Double(src[i]) / Double(Int16.max)
                sumSquares += v * v
            }
        }
        return Float((sumSquares / Double(sampleCount)).squareRoot())
    }

    public static func durationMs(byteCount: Int, sampleRate: Int) -> Int {
        guard sampleRate > 0 else { return 0 }
        let samples = byteCount / MemoryLayout<Int16>.size
        return Int((Double(samples) * 1000.0 / Double(sampleRate)).rounded())
    }
}
