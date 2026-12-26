import Foundation

/// Deepgram speech-to-text models selectable in Service Mode (Cloud / Outbound).
public enum DeepgramModel: String, CaseIterable, Codable, Equatable, Hashable, Identifiable, Sendable {
    case nova3 = "nova-3"
    case nova3Medical = "nova-3-medical"
    case nova2 = "nova-2"
    case flux = "flux-general-en"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nova3:
            "Nova-3"
        case .nova3Medical:
            "Nova-3 Medical"
        case .nova2:
            "Nova-2"
        case .flux:
            "Flux (Conversational)"
        }
    }

    public var badge: String {
        switch self {
        case .nova3:
            "Fastest · Highest Accuracy"
        case .nova3Medical:
            "Clinical Terms"
        case .nova2:
            "Legacy"
        case .flux:
            "Turn-Taking"
        }
    }
}

/// How Service Mode routes LLM work (dictation cleanup, translation, Voice Edit,
/// Command Mode planning, and Meeting Co-Pilot) through the user's subscriptions.
public enum ServiceModeLLMRoute: Codable, Equatable, Hashable, Sendable {
    /// Prefers a configured OAuth / API Text LLM provider, then falls back to the first
    /// installed subscription CLI agent (e.g. Claude, Codex, Gemini, Copilot).
    case auto
    /// Routes directly through an installed subscription CLI agent (`claude`, `codex`, `gemini`, etc.).
    case subscriptionAgent(agentID: String)
    /// Routes through a configured Text LLM provider (OAuth subscription like Codex/Copilot or API key).
    case configuredTextLLM(provider: TextLLMProviderKind)

    public var pickerID: String {
        switch self {
        case .auto:
            "auto"
        case .subscriptionAgent(let agentID):
            "agent:\(agentID)"
        case .configuredTextLLM(let provider):
            "llm:\(provider.rawValue)"
        }
    }

    public init(pickerID: String) {
        if pickerID.hasPrefix("agent:") {
            let id = String(pickerID.dropFirst("agent:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            self = id.isEmpty ? .auto : .subscriptionAgent(agentID: id)
        } else if pickerID.hasPrefix("llm:") {
            let raw = String(pickerID.dropFirst("llm:".count))
            self = .configuredTextLLM(provider: TextLLMProviderKind(providerID: raw))
        } else {
            self = .auto
        }
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case value
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "subscription_agent":
            let agentID = try container.decode(String.self, forKey: .value)
            self = .subscriptionAgent(agentID: agentID)
        case "configured_text_llm":
            let raw = try container.decode(String.self, forKey: .value)
            self = .configuredTextLLM(provider: TextLLMProviderKind(providerID: raw))
        default:
            self = .auto
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .auto:
            try container.encode("auto", forKey: .kind)
        case .subscriptionAgent(let agentID):
            try container.encode("subscription_agent", forKey: .kind)
            try container.encode(agentID, forKey: .value)
        case .configuredTextLLM(let provider):
            try container.encode("configured_text_llm", forKey: .kind)
            try container.encode(provider.rawValue, forKey: .value)
        }
    }
}

/// Configuration for **Service Mode** (Cloud / Outbound): uses a cloud speech-to-text vendor
/// (Deepgram or OpenAI) for voice input and the user's existing AI subscriptions for LLM
/// cleanup and actions.
public struct ServiceModeConfiguration: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var transcriptionProvider: CloudTranscriptionProvider
    public var deepgramModel: DeepgramModel
    /// Shared cloud voice language (`multi` = auto-detect). Named for its Deepgram origin.
    public var deepgramLanguage: String
    public var deepgramSmartFormat: Bool
    public var deepgramDiarize: Bool
    public var openAIModel: OpenAITranscriptionModel
    public var openAIRealtimeModel: String
    /// Stream live partials over the OpenAI Realtime API; when off, transcribe once on release.
    public var openAILiveStreaming: Bool
    public var llmRoute: ServiceModeLLMRoute
    public var unloadLocalModelsWhenEnabled: Bool

    public static let defaults = ServiceModeConfiguration()

    public var resolvedOpenAIRealtimeModel: String {
        let trimmed = openAIRealtimeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? OpenAITranscriptionAPIHelper.defaultRealtimeModel : trimmed
    }

    /// Cloud speaker labels in one mixed stream (Deepgram only; OpenAI uses 2-track Me/Them).
    public var cloudDiarizationActive: Bool {
        transcriptionProvider.supportsCloudDiarization && deepgramDiarize
    }

    public static let languageOptions: [(code: String, label: String)] = [
        ("multi", "Auto (Multilingual)"),
        ("en", "English"),
        ("en-US", "English (US)"),
        ("es", "Spanish"),
        ("fr", "French"),
        ("de", "German"),
        ("ja", "Japanese"),
        ("zh", "Chinese"),
        ("pt", "Portuguese"),
        ("it", "Italian"),
        ("ko", "Korean"),
    ]

    public init(
        enabled: Bool = false,
        deepgramModel: DeepgramModel = .nova3,
        deepgramLanguage: String = "multi",
        deepgramSmartFormat: Bool = true,
        deepgramDiarize: Bool = true,
        llmRoute: ServiceModeLLMRoute = .auto,
        unloadLocalModelsWhenEnabled: Bool = true,
        transcriptionProvider: CloudTranscriptionProvider = .deepgram,
        openAIModel: OpenAITranscriptionModel = .gptTranscribe,
        openAIRealtimeModel: String = OpenAITranscriptionAPIHelper.defaultRealtimeModel,
        openAILiveStreaming: Bool = true
    ) {
        self.enabled = enabled
        self.transcriptionProvider = transcriptionProvider
        self.deepgramModel = deepgramModel
        let cleanLang = deepgramLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deepgramLanguage = cleanLang.isEmpty ? "multi" : cleanLang
        self.deepgramSmartFormat = deepgramSmartFormat
        self.deepgramDiarize = deepgramDiarize
        self.openAIModel = openAIModel
        let cleanRealtime = openAIRealtimeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.openAIRealtimeModel = cleanRealtime.isEmpty ? OpenAITranscriptionAPIHelper.defaultRealtimeModel : cleanRealtime
        self.openAILiveStreaming = openAILiveStreaming
        self.llmRoute = llmRoute
        self.unloadLocalModelsWhenEnabled = unloadLocalModelsWhenEnabled
    }

    private enum CodingKeys: String, CodingKey {
        case enabled
        case transcriptionProvider
        case deepgramModel
        case deepgramLanguage
        case deepgramSmartFormat
        case deepgramDiarize
        case openAIModel
        case openAIRealtimeModel
        case openAILiveStreaming
        case llmRoute
        case unloadLocalModelsWhenEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            deepgramModel: (try? c.decodeIfPresent(DeepgramModel.self, forKey: .deepgramModel)) ?? .nova3,
            deepgramLanguage: try c.decodeIfPresent(String.self, forKey: .deepgramLanguage) ?? "multi",
            deepgramSmartFormat: try c.decodeIfPresent(Bool.self, forKey: .deepgramSmartFormat) ?? true,
            deepgramDiarize: try c.decodeIfPresent(Bool.self, forKey: .deepgramDiarize) ?? true,
            llmRoute: try c.decodeIfPresent(ServiceModeLLMRoute.self, forKey: .llmRoute) ?? .auto,
            unloadLocalModelsWhenEnabled: try c.decodeIfPresent(Bool.self, forKey: .unloadLocalModelsWhenEnabled) ?? true,
            transcriptionProvider: (try? c.decodeIfPresent(CloudTranscriptionProvider.self, forKey: .transcriptionProvider)) ?? .deepgram,
            openAIModel: (try? c.decodeIfPresent(OpenAITranscriptionModel.self, forKey: .openAIModel)) ?? .gptTranscribe,
            openAIRealtimeModel: (try? c.decodeIfPresent(String.self, forKey: .openAIRealtimeModel)) ?? OpenAITranscriptionAPIHelper.defaultRealtimeModel,
            openAILiveStreaming: (try? c.decodeIfPresent(Bool.self, forKey: .openAILiveStreaming)) ?? true
        )
    }
}

/// Pure URL construction and JSON parsing for Deepgram REST & WebSocket APIs.
public enum DeepgramAPIHelper {
    public struct StreamEvent: Equatable, Sendable {
        public let transcript: String
        public let isFinal: Bool
        public let speechFinal: Bool

        public init(transcript: String, isFinal: Bool, speechFinal: Bool) {
            self.transcript = transcript
            self.isFinal = isFinal
            self.speechFinal = speechFinal
        }
    }

    public struct DiarizedSegment: Equatable, Sendable {
        public let speakerIndex: Int?
        public let text: String
        public let startMs: Int
        public let endMs: Int
        public let isFinal: Bool
        public let speechFinal: Bool

        public init(
            speakerIndex: Int?,
            text: String,
            startMs: Int,
            endMs: Int,
            isFinal: Bool,
            speechFinal: Bool
        ) {
            self.speakerIndex = speakerIndex
            self.text = text
            self.startMs = startMs
            self.endMs = endMs
            self.isFinal = isFinal
            self.speechFinal = speechFinal
        }

        public var speakerID: String? {
            guard let speakerIndex else { return nil }
            return "deepgram_speaker_\(speakerIndex + 1)"
        }

        public var speakerDisplayName: String? {
            guard let speakerIndex else { return nil }
            return "Speaker \(speakerIndex + 1)"
        }
    }

    /// Sanitizes and bounds custom vocabulary terms for Deepgram query parameters.
    /// Nova-3 accepts `keyterm=<phrase>` (up to 50 concise terms); Nova-2 accepts `keywords=<word>:2`.
    public static func normalizedKeyterms(_ rawTerms: [String], maxCount: Int = 50) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        result.reserveCapacity(min(rawTerms.count, maxCount))
        for raw in rawTerms {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, trimmed.count <= 48, !trimmed.contains("\n") else { continue }
            let key = trimmed.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(trimmed)
            if result.count >= maxCount { break }
        }
        return result
    }

    private static func appendVocabularyQueryItems(
        _ keyterms: [String],
        model: DeepgramModel,
        to items: inout [URLQueryItem]
    ) {
        let terms = normalizedKeyterms(keyterms)
        guard !terms.isEmpty else { return }
        switch model {
        case .nova3, .nova3Medical:
            for term in terms {
                items.append(URLQueryItem(name: "keyterm", value: term))
            }
        case .nova2:
            for term in terms where !term.contains(" ") {
                items.append(URLQueryItem(name: "keywords", value: "\(term):2"))
            }
        case .flux:
            break
        }
    }

    public static func restListenURL(
        config: ServiceModeConfiguration,
        diarize: Bool = false,
        keyterms: [String] = []
    ) -> URL? {
        var components = URLComponents(string: "https://api.deepgram.com/v1/listen")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "model", value: config.deepgramModel.rawValue),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "smart_format", value: config.deepgramSmartFormat ? "true" : "false"),
        ]
        if config.deepgramModel != .flux {
            items.append(URLQueryItem(name: "language", value: config.deepgramLanguage))
            if diarize {
                items.append(URLQueryItem(name: "diarize", value: "true"))
            }
        }
        appendVocabularyQueryItems(keyterms, model: config.deepgramModel, to: &items)
        components?.queryItems = items
        return components?.url
    }

    public static func streamingListenURL(
        config: ServiceModeConfiguration,
        sampleRate: Int,
        diarize: Bool = false,
        keyterms: [String] = []
    ) -> URL? {
        var components = URLComponents(string: "wss://api.deepgram.com/v1/listen")
        let clampedRate = max(8_000, sampleRate)
        var items: [URLQueryItem] = [
            URLQueryItem(name: "model", value: config.deepgramModel.rawValue),
            URLQueryItem(name: "encoding", value: "linear16"),
            URLQueryItem(name: "sample_rate", value: String(clampedRate)),
            URLQueryItem(name: "channels", value: "1"),
            URLQueryItem(name: "interim_results", value: "true"),
            URLQueryItem(name: "punctuate", value: "true"),
            URLQueryItem(name: "smart_format", value: config.deepgramSmartFormat ? "true" : "false"),
        ]
        if config.deepgramModel != .flux {
            items.append(URLQueryItem(name: "language", value: config.deepgramLanguage))
            if diarize {
                items.append(URLQueryItem(name: "diarize", value: "true"))
            }
        }
        appendVocabularyQueryItems(keyterms, model: config.deepgramModel, to: &items)
        components?.queryItems = items
        return components?.url
    }

    public static func parseRESTTranscript(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any],
              let channels = results["channels"] as? [[String: Any]],
              let firstChannel = channels.first,
              let alternatives = firstChannel["alternatives"] as? [[String: Any]],
              let firstAlt = alternatives.first,
              let transcript = firstAlt["transcript"] as? String else {
            return nil
        }
        return transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parseStreamEvent(from text: String) -> StreamEvent? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["type"] as? String,
              type == "Results",
              let channel = root["channel"] as? [String: Any],
              let alternatives = channel["alternatives"] as? [[String: Any]],
              let firstAlt = alternatives.first,
              let transcript = firstAlt["transcript"] as? String else {
            return nil
        }
        let isFinal = (root["is_final"] as? Bool) ?? false
        let speechFinal = (root["speech_final"] as? Bool) ?? false
        return StreamEvent(
            transcript: transcript.trimmingCharacters(in: .whitespacesAndNewlines),
            isFinal: isFinal,
            speechFinal: speechFinal
        )
    }

    /// Parses a Deepgram streaming JSON message (`diarize=true`) into one or more
    /// contiguous speaker-attributed segments. When a single utterance spans multiple
    /// speakers (e.g., speaker 0 then speaker 1), words are grouped into separate
    /// segments with accurate millisecond timestamps.
    public static func parseStreamDiarizedSegments(from text: String) -> [DiarizedSegment]? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = root["type"] as? String,
              type == "Results",
              let channel = root["channel"] as? [String: Any],
              let alternatives = channel["alternatives"] as? [[String: Any]],
              let firstAlt = alternatives.first else {
            return nil
        }

        let isFinal = (root["is_final"] as? Bool) ?? false
        let speechFinal = (root["speech_final"] as? Bool) ?? false
        let fallbackStartMs = max(0, Int((((root["start"] as? Double) ?? 0) * 1000).rounded()))
        let fallbackDurationMs = max(0, Int((((root["duration"] as? Double) ?? 0) * 1000).rounded()))

        if let words = firstAlt["words"] as? [[String: Any]], !words.isEmpty {
            var segments: [DiarizedSegment] = []
            var currentSpeaker: Int?
            var hasCurrent = false
            var currentTokens: [String] = []
            var currentStartMs = fallbackStartMs
            var currentEndMs = fallbackStartMs + fallbackDurationMs

            for wordObj in words {
                let token = ((wordObj["punctuated_word"] as? String) ?? (wordObj["word"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { continue }
                let speaker: Int?
                if let intVal = wordObj["speaker"] as? Int {
                    speaker = intVal
                } else if let numVal = wordObj["speaker"] as? NSNumber {
                    speaker = numVal.intValue
                } else {
                    speaker = nil
                }
                let wordStartMs = max(0, Int((((wordObj["start"] as? Double) ?? 0) * 1000).rounded()))
                let wordEndMs = max(wordStartMs, Int((((wordObj["end"] as? Double) ?? 0) * 1000).rounded()))

                if !hasCurrent {
                    hasCurrent = true
                    currentSpeaker = speaker
                    currentTokens = [token]
                    currentStartMs = wordStartMs
                    currentEndMs = wordEndMs
                } else if speaker == currentSpeaker {
                    currentTokens.append(token)
                    currentEndMs = max(currentEndMs, wordEndMs)
                } else {
                    let joined = currentTokens.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !joined.isEmpty {
                        segments.append(
                            DiarizedSegment(
                                speakerIndex: currentSpeaker,
                                text: joined,
                                startMs: currentStartMs,
                                endMs: currentEndMs,
                                isFinal: isFinal,
                                speechFinal: speechFinal
                            )
                        )
                    }
                    currentSpeaker = speaker
                    currentTokens = [token]
                    currentStartMs = wordStartMs
                    currentEndMs = wordEndMs
                }
            }

            if hasCurrent {
                let joined = currentTokens.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !joined.isEmpty {
                    segments.append(
                        DiarizedSegment(
                            speakerIndex: currentSpeaker,
                            text: joined,
                            startMs: currentStartMs,
                            endMs: currentEndMs,
                            isFinal: isFinal,
                            speechFinal: speechFinal
                        )
                    )
                }
            }

            if !segments.isEmpty {
                return segments
            }
        }

        guard let transcript = (firstAlt["transcript"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !transcript.isEmpty else {
            return []
        }

        return [
            DiarizedSegment(
                speakerIndex: nil,
                text: transcript,
                startMs: fallbackStartMs,
                endMs: fallbackStartMs + fallbackDurationMs,
                isFinal: isFinal,
                speechFinal: speechFinal
            ),
        ]
    }
}
