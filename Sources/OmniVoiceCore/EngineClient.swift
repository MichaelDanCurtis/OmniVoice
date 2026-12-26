import Foundation

public enum EngineCoding {
    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()
}

public struct TranscribeResult: Codable, Equatable, Sendable {
    public let text: String
    public let provider: ASRProviderKind

    // Per-utterance only. Keep timing metadata out of persisted transcripts and wire payloads.
    private enum CodingKeys: String, CodingKey { case text, provider }
    public var timingWords: [SpeechPhrasing.Word] = []

    public init(text: String, provider: ASRProviderKind) {
        self.text = text
        self.provider = provider
    }
}

public struct OmniKvMemoryStatus: Codable, Equatable, Sendable {
    public let enabled: Bool
    public let autoSync: Bool
    public let maxTokens: Int
    public let tokens: Int
    public let bytes: Int
    public let layers: Int
    public let entries: Int
    public let persistedPath: String?

    enum CodingKeys: String, CodingKey {
        case enabled
        case autoSync = "auto_sync"
        case maxTokens = "max_tokens"
        case tokens
        case bytes
        case layers
        case entries
        case persistedPath = "persisted_path"
    }
}

public struct OmniRuntimeStatus: Codable, Equatable, Sendable {
    public let providerID: String
    public let installed: Bool
    public let loaded: Bool
    public let visionCapable: Bool?
    public let visionLoaded: Bool?
    public let precision: String
    public let modelDir: String
    public let missingFiles: [String]
    public let loadTimeMs: Int?
    public let lastUsedSecondsAgo: Int?
    public let kvMemoryEnabled: Bool?
    public let kvMemoryTokens: Int?
    public let kvMemoryBytes: Int?
    public let kvMemoryEntries: Int?

    enum CodingKeys: String, CodingKey {
        case providerID = "provider_id"
        case installed
        case loaded
        case visionCapable = "vision_capable"
        case visionLoaded = "vision_loaded"
        case precision
        case modelDir = "model_dir"
        case missingFiles = "missing_files"
        case loadTimeMs = "load_time_ms"
        case lastUsedSecondsAgo = "last_used_seconds_ago"
        case kvMemoryEnabled = "kv_memory_enabled"
        case kvMemoryTokens = "kv_memory_tokens"
        case kvMemoryBytes = "kv_memory_bytes"
        case kvMemoryEntries = "kv_memory_entries"
    }
}

public struct OmniMemoryRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let createdAt: String
    public let updatedAt: String
    public let category: String
    public let content: String
    public let tags: [String]
    public let source: String
    public let importance: Int
    public let recallCount: Int
}

public struct OmniDictateRequest: Encodable, Sendable {
    public let audioBase64: String
    public let style: String
    public let language: String?
    public let vocabulary: [String]
    public let appContext: String
    public let maxTokens: Int?

    public init(
        audioBase64: String,
        style: String,
        language: String? = nil,
        vocabulary: [String] = [],
        appContext: String = "",
        maxTokens: Int? = nil
    ) {
        self.audioBase64 = audioBase64
        self.style = style
        self.language = language
        self.vocabulary = vocabulary
        self.appContext = appContext
        self.maxTokens = maxTokens
    }
}

public struct OmniDictateResult: Codable, Equatable, Sendable {
    public let text: String
    public let provider: String
    public let mode: String
    public let llmApplied: Bool
    public let latencyMs: Int
}

public struct OmniTranslateRequest: Encodable, Sendable {
    public let audioBase64: String
    public let sourceLanguage: String
    public let targetLanguage: String
    public let speak: Bool
    public let voice: String

    public init(
        audioBase64: String,
        sourceLanguage: String = "auto",
        targetLanguage: String,
        speak: Bool = false,
        voice: String = "female"
    ) {
        self.audioBase64 = audioBase64
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.speak = speak
        self.voice = voice
    }
}

public struct OmniTranslateResult: Codable, Equatable, Sendable {
    public let text: String
    public let sourceLanguage: String
    public let targetLanguage: String
    public let wavBase64: String?
    public let latencyMs: Int
}

public struct OmniRouteRequest: Encodable, Sendable {
    public let audioBase64: String?
    public let imageBase64: String?
    public let text: String?
    public let vocabulary: [String]
    public let speak: Bool
    public let voice: String?
    public let language: String?
    public let personaPrompt: String?
    public let audioTemperature: Double?
    public let audioRepetitionPenalty: Double?
    public let hasActiveContext: Bool
    public let recallMemories: Bool
    public let useKvMemory: Bool?

    public init(
        audioBase64: String? = nil,
        imageBase64: String? = nil,
        text: String? = nil,
        vocabulary: [String] = [],
        speak: Bool = false,
        voice: String? = nil,
        language: String? = nil,
        personaPrompt: String? = nil,
        audioTemperature: Double? = nil,
        audioRepetitionPenalty: Double? = nil,
        hasActiveContext: Bool = false,
        recallMemories: Bool = true,
        useKvMemory: Bool? = nil
    ) {
        self.audioBase64 = audioBase64
        self.imageBase64 = imageBase64
        self.text = text
        self.vocabulary = vocabulary
        self.speak = speak
        self.voice = voice
        self.language = language
        self.personaPrompt = personaPrompt
        self.audioTemperature = audioTemperature
        self.audioRepetitionPenalty = audioRepetitionPenalty
        self.hasActiveContext = hasActiveContext
        self.recallMemories = recallMemories
        self.useKvMemory = useKvMemory
    }
}

public struct OmniRouteResult: Codable, Equatable, Sendable {
    public let decision: String
    public let text: String
    public let transcript: String?
    public let refinedQuery: String?
    public let reason: String
    public let toolName: String?
    public let complexityScore: Double
    public let wavBase64: String?
    public let latencyMs: Int
    public let recalledMemories: [OmniMemoryRecord]?
    public let savedMemory: OmniMemoryRecord?
}

public struct EngineHealth: Codable, Equatable, Sendable {
    public let status: String

    public init(status: String) {
        self.status = status
    }
}

public struct EngineRuntimeStatus: Codable, Equatable, Sendable {
    public let status: String
    public let engine: String
    public let uptimeSeconds: Int
    public let transcripts: Int
    public let events: Int
    public let conversations: Int

    public init(
        status: String,
        engine: String = "omnivoice-core-rs",
        uptimeSeconds: Int = 0,
        transcripts: Int = 0,
        events: Int = 0,
        conversations: Int = 0
    ) {
        self.status = status
        self.engine = engine
        self.uptimeSeconds = uptimeSeconds
        self.transcripts = transcripts
        self.events = events
        self.conversations = conversations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.status = (try? container.decode(String.self, forKey: .status)) ?? "ok"
        self.engine = (try? container.decode(String.self, forKey: .engine)) ?? "omnivoice-engine"
        self.uptimeSeconds = (try? container.decode(Int.self, forKey: .uptimeSeconds)) ?? 0
        self.transcripts = (try? container.decode(Int.self, forKey: .transcripts)) ?? 0
        self.events = (try? container.decode(Int.self, forKey: .events)) ?? 0
        self.conversations = (try? container.decode(Int.self, forKey: .conversations)) ?? 0
    }
}

public struct EngineVoiceProfileInfo: Codable, Equatable, Identifiable, Sendable {
    public let profileId: String
    public let updatedAt: String?

    public var id: String { profileId }

    public init(profileId: String, updatedAt: String? = nil) {
        self.profileId = profileId
        self.updatedAt = updatedAt
    }
}

public struct EngineEventRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let createdAt: String
    public let eventType: String
    public let message: String
    public let level: String

    public init(
        id: String,
        createdAt: String,
        eventType: String,
        message: String,
        level: String = "info"
    ) {
        self.id = id
        self.createdAt = createdAt
        self.eventType = eventType
        self.message = message
        self.level = level
    }
}

public struct GrammarCheckRequest: Codable, Equatable, Sendable {
    public let text: String
    public let protectedTerms: [String]
    public let ruleOverrides: [String: Bool]

    public init(
        text: String,
        protectedTerms: [String] = [],
        ruleOverrides: [String: Bool] = [:]
    ) {
        self.text = text
        self.protectedTerms = protectedTerms
        self.ruleOverrides = ruleOverrides
    }
}

public struct GrammarRuleInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let description: String
    public let defaultEnabled: Bool

    public init(id: String, description: String, defaultEnabled: Bool) {
        self.id = id
        self.description = description
        self.defaultEnabled = defaultEnabled
    }

    /// Formats CamelCase rule identifiers (`"AvoidCurses"`) into readable titles (`"Avoid Curses"`).
    public var displayName: String {
        var result = ""
        let chars = Array(id)
        for idx in chars.indices {
            let ch = chars[idx]
            if idx > 0, ch.isUppercase {
                let prev = chars[idx - 1]
                let nextIsLower = (idx + 1 < chars.count) && chars[idx + 1].isLowercase
                if prev.isLowercase || (prev.isUppercase && nextIsLower) {
                    result.append(" ")
                }
            }
            result.append(ch)
        }
        return result.replacingOccurrences(of: "_", with: " ")
    }
}

public struct GrammarCheckResponse: Codable, Equatable, Sendable {
    public let text: String
    public let appliedCount: Int
    public let engine: String

    public init(text: String, appliedCount: Int = 0, engine: String = "harper-core") {
        self.text = text
        self.appliedCount = appliedCount
        self.engine = engine
    }
}

public struct EngineProviderInfo: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let available: Bool
    public let reason: String?

    public init(id: String, label: String, available: Bool, reason: String? = nil) {
        self.id = id
        self.label = label
        self.available = available
        self.reason = reason
    }
}

public struct EngineModelStatus: Codable, Equatable, Identifiable, Sendable {
    public let providerId: String
    public let label: String
    public let repoId: String
    public let localPath: String
    public let installed: Bool
    public let category: String
    public let recommendation: String?
    public let detail: String?
    public let size: String?
    public let precision: String?
    public let requiresHfAuth: Bool
    public let agreementUrl: String?
    public let license: String?
    public let installedRevision: String?
    public let remoteRevision: String?
    public let updateAvailable: Bool?
    public let missingFiles: [String]
    public let downloadState: String
    public let downloadMessage: String?

    public var id: String { providerId }
    public var providerID: String { providerId }
    public var repoID: String { repoId }
    public var requiresHFAuth: Bool { requiresHfAuth }
    public var agreementURL: String? { agreementUrl }

    public init(
        providerID: String,
        label: String,
        repoID: String,
        localPath: String,
        installed: Bool,
        category: String = "asr",
        recommendation: String? = nil,
        detail: String? = nil,
        size: String? = nil,
        precision: String? = nil,
        requiresHFAuth: Bool = false,
        agreementURL: String? = nil,
        license: String? = nil,
        installedRevision: String? = nil,
        remoteRevision: String? = nil,
        updateAvailable: Bool? = nil,
        missingFiles: [String] = [],
        downloadState: String = "idle",
        downloadMessage: String? = nil
    ) {
        self.providerId = providerID
        self.label = label
        self.repoId = repoID
        self.localPath = localPath
        self.installed = installed
        self.category = category
        self.recommendation = recommendation
        self.detail = detail
        self.size = size
        self.precision = precision
        self.requiresHfAuth = requiresHFAuth
        self.agreementUrl = agreementURL
        self.license = license
        self.installedRevision = installedRevision
        self.remoteRevision = remoteRevision
        self.updateAvailable = updateAvailable
        self.missingFiles = missingFiles
        self.downloadState = downloadState
        self.downloadMessage = downloadMessage
    }
}

public struct EngineModelUpdateInfo: Codable, Equatable, Sendable {
    public let providerId: String
    public let repoId: String
    public let installedRevision: String?
    public let remoteRevision: String
    public let updateAvailable: Bool
    public var providerID: String { providerId }
    public var repoID: String { repoId }

    public init(
        providerID: String,
        repoID: String,
        installedRevision: String? = nil,
        remoteRevision: String,
        updateAvailable: Bool
    ) {
        self.providerId = providerID
        self.repoId = repoID
        self.installedRevision = installedRevision
        self.remoteRevision = remoteRevision
        self.updateAvailable = updateAvailable
    }
}

public struct EngineModelDownloadStatus: Codable, Equatable, Sendable {
    public let providerId: String
    public let state: String
    public let message: String?
    public let localPath: String
    public let revision: String?
    public var providerID: String { providerId }

    public init(
        providerID: String,
        state: String,
        message: String? = nil,
        localPath: String,
        revision: String? = nil
    ) {
        self.providerId = providerID
        self.state = state
        self.message = message
        self.localPath = localPath
        self.revision = revision
    }
}

public struct HuggingFaceTokenValidationRequest: Codable, Equatable, Sendable {
    public let token: String
    public let providerId: String
    public var providerID: String { providerId }

    public init(token: String, providerID: String) {
        self.token = token
        self.providerId = providerID
    }
}

public struct HuggingFaceAuthStatus: Codable, Equatable, Sendable {
    public let connected: Bool
    public let source: String
    public let username: String?
    public let providerId: String?
    public let repoId: String?
    public let accessGranted: Bool?
    public let message: String

    public var providerID: String? { providerId }
    public var repoID: String? { repoId }

    public init(
        connected: Bool,
        source: String,
        username: String? = nil,
        providerID: String? = nil,
        repoID: String? = nil,
        accessGranted: Bool? = nil,
        message: String
    ) {
        self.connected = connected
        self.source = source
        self.username = username
        self.providerId = providerID
        self.repoId = repoID
        self.accessGranted = accessGranted
        self.message = message
    }
}

public struct TranslationLanguageOption: Codable, Equatable, Identifiable, Sendable {
    public let code: String
    public let name: String
    public let isDefault: Bool

    public var id: String { code }

    public init(code: String, name: String, isDefault: Bool = false) {
        self.code = code
        self.name = name
        self.isDefault = isDefault
    }
}

public struct TranslationCapabilities: Codable, Equatable, Sendable {
    public let providerId: String
    public let modelProviderId: String?
    public let sourceLanguageLocked: Bool
    public let sourceLanguageReason: String?
    public let sourceLanguages: [TranslationLanguageOption]
    public let targetLanguages: [TranslationLanguageOption]
    public let capabilitySource: String
    public let message: String?

    public var providerID: String { providerId }
    public var modelProviderID: String? { modelProviderId }

    public init(
        providerID: String,
        modelProviderID: String? = nil,
        sourceLanguageLocked: Bool,
        sourceLanguageReason: String? = nil,
        sourceLanguages: [TranslationLanguageOption],
        targetLanguages: [TranslationLanguageOption],
        capabilitySource: String,
        message: String? = nil
    ) {
        self.providerId = providerID
        self.modelProviderId = modelProviderID
        self.sourceLanguageLocked = sourceLanguageLocked
        self.sourceLanguageReason = sourceLanguageReason
        self.sourceLanguages = sourceLanguages
        self.targetLanguages = targetLanguages
        self.capabilitySource = capabilitySource
        self.message = message
    }
}

public struct TranslationValidationRequest: Codable, Equatable, Sendable {
    public let text: String
    public let provider: TranslationProviderKind
    public let sourceLanguage: String
    public let modelPath: String
    public let targetLanguages: [String]
    public let maxLanguages: Int?

    public init(
        text: String = "Hello, thank you for coming.",
        provider: TranslationProviderKind,
        sourceLanguage: String = "en",
        modelPath: String = "",
        targetLanguages: [String] = [],
        maxLanguages: Int? = nil
    ) {
        self.text = text
        self.provider = provider
        self.sourceLanguage = sourceLanguage
        self.modelPath = modelPath
        self.targetLanguages = targetLanguages
        self.maxLanguages = maxLanguages
    }
}

public struct TranslationValidationItem: Codable, Equatable, Sendable, Identifiable {
    public let code: String
    public let name: String
    public let text: String
    public let status: String
    public let expectedScripts: [String]
    public let dominantScript: String?
    public let scripts: [String: Int]
    public let letterCount: Int?
    public let expectedScriptCharacters: Int?
    public let expectedScriptRatio: Double?
    public let replacementCharacters: Int
    public let outputPreview: String?
    public let failureCategory: String?
    public let notes: [String]

    public var id: String { code }

    public init(
        code: String,
        name: String,
        text: String,
        status: String,
        expectedScripts: [String] = [],
        dominantScript: String? = nil,
        scripts: [String: Int] = [:],
        letterCount: Int? = nil,
        expectedScriptCharacters: Int? = nil,
        expectedScriptRatio: Double? = nil,
        replacementCharacters: Int = 0,
        outputPreview: String? = nil,
        failureCategory: String? = nil,
        notes: [String] = []
    ) {
        self.code = code
        self.name = name
        self.text = text
        self.status = status
        self.expectedScripts = expectedScripts
        self.dominantScript = dominantScript
        self.scripts = scripts
        self.letterCount = letterCount
        self.expectedScriptCharacters = expectedScriptCharacters
        self.expectedScriptRatio = expectedScriptRatio
        self.replacementCharacters = replacementCharacters
        self.outputPreview = outputPreview
        self.failureCategory = failureCategory
        self.notes = notes
    }
}

public struct TranslationValidationResponse: Codable, Equatable, Sendable {
    public let provider: TranslationProviderKind
    public let sourceLanguage: String
    public let text: String
    public let capabilitySource: String
    public let tested: Int
    public let passed: Int
    public let review: Int
    public let failed: Int
    public let items: [TranslationValidationItem]

    public init(
        provider: TranslationProviderKind,
        sourceLanguage: String,
        text: String,
        capabilitySource: String,
        tested: Int,
        passed: Int,
        review: Int,
        failed: Int,
        items: [TranslationValidationItem]
    ) {
        self.provider = provider
        self.sourceLanguage = sourceLanguage
        self.text = text
        self.capabilitySource = capabilitySource
        self.tested = tested
        self.passed = passed
        self.review = review
        self.failed = failed
        self.items = items
    }
}

public struct EngineTranscriptRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let createdAt: String
    public let source: String
    public let rawText: String
    public let cleanedText: String?
    public let provider: String?
    public let style: String?
    public let audioBytes: Int?
    public let sampleRate: Int?
    public let durationMs: Int?

    public var displayText: String {
        let cleaned = cleanedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cleaned.isEmpty ? rawText : cleaned
    }

    public var createdDate: Date {
        Self.parseTimestamp(createdAt) ?? .distantPast
    }

    /// Returns transcripts ordered strictly newest → oldest (top-down), preserving
    /// stable order for identical timestamps.
    public static func sortedNewestFirst(_ records: [EngineTranscriptRecord]) -> [EngineTranscriptRecord] {
        records.enumerated().sorted { lhs, rhs in
            let leftDate = lhs.element.createdDate
            let rightDate = rhs.element.createdDate
            if leftDate != rightDate {
                return leftDate > rightDate
            }
            if lhs.element.createdAt != rhs.element.createdAt {
                return lhs.element.createdAt > rhs.element.createdAt
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    private static func parseTimestamp(_ value: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: value) {
            return date
        }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: value)
    }

    public init(
        id: String,
        createdAt: String,
        source: String,
        rawText: String,
        cleanedText: String? = nil,
        provider: String? = nil,
        style: String? = nil,
        audioBytes: Int? = nil,
        sampleRate: Int? = nil,
        durationMs: Int? = nil
    ) {
        self.id = id
        self.createdAt = createdAt
        self.source = source
        self.rawText = rawText
        self.cleanedText = cleanedText
        self.provider = provider
        self.style = style
        self.audioBytes = audioBytes
        self.sampleRate = sampleRate
        self.durationMs = durationMs
    }
}

public struct EngineTranscriptCreateRequest: Codable, Equatable, Sendable {
    public let source: String
    public let rawText: String
    public let cleanedText: String?
    public let provider: String?
    public let style: String?
    public let durationMs: Int?

    public init(
        source: String = "dictation",
        rawText: String,
        cleanedText: String? = nil,
        provider: String? = nil,
        style: String? = nil,
        durationMs: Int? = nil
    ) {
        self.source = source
        self.rawText = rawText
        self.cleanedText = cleanedText
        self.provider = provider
        self.style = style
        self.durationMs = durationMs
    }
}

public struct EngineClient: Sendable {
    public enum EngineError: Error, Equatable {
        case badStatus(Int, String?)
        case invalidURL
    }

    public let baseURL: URL
    private let urlSession: URLSession
    private let authTokenProvider: @Sendable () -> String?

    public init(
        baseURL: URL = URL(string: "http://127.0.0.1:8765")!,
        urlSession: URLSession? = nil,
        authTokenProvider: @escaping @Sendable () -> String? = { EngineAuthTokenStore.shared.token }
    ) {
        self.baseURL = baseURL
        self.urlSession = urlSession ?? EngineClient.defaultSession()
        self.authTokenProvider = authTokenProvider
    }

    /// Default session with bounded timeouts so a hung engine surfaces an error instead of
    /// awaiting indefinitely: 60s idle (no response) and a 15-min hard ceiling per request
    /// (the URLSession default resource timeout is 7 days). Per-request `timeoutInterval`
    /// overrides (e.g. the 600s validate call) still apply on top.
    private static func defaultSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 900
        return URLSession(configuration: config)
    }

    public func health() async throws -> EngineHealth {
        let endpoint = baseURL.appending(path: "health")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "GET"
        urlRequest.timeoutInterval = 2.0
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(EngineHealth.self, from: data)
    }

    public func providers() async throws -> [EngineProviderInfo] {
        let endpoint = baseURL.appending(path: "providers")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode([EngineProviderInfo].self, from: data)
    }

    public func diarizationProviders() async throws -> [EngineProviderInfo] {
        let endpoint = baseURL.appending(path: "diarization").appending(path: "providers")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode([EngineProviderInfo].self, from: data)
    }

    public func models() async throws -> [EngineModelStatus] {
        let endpoint = baseURL.appending(path: "models")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode([EngineModelStatus].self, from: data)
    }

    public func transcripts(limit: Int = 200) async throws -> [EngineTranscriptRecord] {
        var components = URLComponents(url: baseURL.appending(path: "api").appending(path: "transcripts"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        guard let endpoint = components?.url else { throw EngineError.invalidURL }

        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        let decoded = try EngineCoding.decoder.decode([EngineTranscriptRecord].self, from: data)
        return EngineTranscriptRecord.sortedNewestFirst(decoded)
    }

    public func recordTranscript(_ request: EngineTranscriptCreateRequest) async throws -> EngineTranscriptRecord {
        let endpoint = baseURL.appending(path: "api").appending(path: "transcripts")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 5.0
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(EngineTranscriptRecord.self, from: data)
    }

    public func createConversation(_ request: ConversationSessionCreateRequest) async throws -> ConversationSession {
        let endpoint = baseURL.appending(path: "api").appending(path: "conversations")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationSession.self, from: data)
    }

    public func conversations(limit: Int = 100) async throws -> [ConversationSession] {
        var components = URLComponents(url: baseURL.appending(path: "api").appending(path: "conversations"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: String(limit))]
        guard let endpoint = components?.url else { throw EngineError.invalidURL }

        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode([ConversationSession].self, from: data)
    }

    public func conversationDetail(sessionID: String) async throws -> ConversationDetail {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: sessionID)
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationDetail.self, from: data)
    }

    public func updateConversation(sessionID: String, request: ConversationDetailUpdateRequest) async throws -> ConversationDetail {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: sessionID)
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "PATCH"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationDetail.self, from: data)
    }

    public func deleteConversation(sessionID: String) async throws {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: sessionID)
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "DELETE"

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
    }

    public func importConversation(_ detail: ConversationDetail) async throws -> ConversationImportResult {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: "import")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(detail)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationImportResult.self, from: data)
    }

    public func addConversationSegment(sessionID: String, request: ConversationSegmentCreateRequest) async throws -> ConversationSegment {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: sessionID)
            .appending(path: "segments")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationSegment.self, from: data)
    }

    public func previewConversationSegment(sessionID: String, request: ConversationSegmentCreateRequest) async throws -> ConversationSegment {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: sessionID)
            .appending(path: "segments")
            .appending(path: "preview")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationSegment.self, from: data)
    }

    public func addConversationAssistCard(sessionID: String, request: ConversationAssistCardCreateRequest) async throws -> ConversationAssistCard {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: sessionID)
            .appending(path: "assist-cards")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationAssistCard.self, from: data)
    }

    public func stopConversation(sessionID: String) async throws -> ConversationSession {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "conversations")
            .appending(path: sessionID)
            .appending(path: "stop")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(ConversationSession.self, from: data)
    }

    public func checkModelUpdate(provider: ASRProviderKind, huggingFaceToken: String = "") async throws -> EngineModelUpdateInfo {
        try await checkModelUpdate(providerID: provider.rawValue, huggingFaceToken: huggingFaceToken)
    }

    public func checkModelUpdate(providerID: String, huggingFaceToken: String = "") async throws -> EngineModelUpdateInfo {
        let endpoint = baseURL
            .appending(path: "models")
            .appending(path: providerID)
            .appending(path: "update")
        var urlRequest = URLRequest(url: endpoint)
        setHuggingFaceAuthorization(huggingFaceToken, on: &urlRequest)
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(EngineModelUpdateInfo.self, from: data)
    }

    public func downloadModel(provider: ASRProviderKind, huggingFaceToken: String = "") async throws -> EngineModelDownloadStatus {
        try await downloadModel(providerID: provider.rawValue, huggingFaceToken: huggingFaceToken)
    }

    public func downloadModel(providerID: String, huggingFaceToken: String = "") async throws -> EngineModelDownloadStatus {
        let endpoint = baseURL
            .appending(path: "models")
            .appending(path: providerID)
            .appending(path: "download")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        setHuggingFaceAuthorization(huggingFaceToken, on: &urlRequest)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(EngineModelDownloadStatus.self, from: data)
    }

    public func modelDownloadStatus(provider: ASRProviderKind) async throws -> EngineModelDownloadStatus {
        try await modelDownloadStatus(providerID: provider.rawValue)
    }

    public func modelDownloadStatus(providerID: String) async throws -> EngineModelDownloadStatus {
        let endpoint = baseURL
            .appending(path: "models")
            .appending(path: providerID)
            .appending(path: "download")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(EngineModelDownloadStatus.self, from: data)
    }

    public func deleteModel(provider: ASRProviderKind) async throws -> EngineModelStatus {
        try await deleteModel(providerID: provider.rawValue)
    }

    public func deleteModel(providerID: String) async throws -> EngineModelStatus {
        let endpoint = baseURL
            .appending(path: "models")
            .appending(path: providerID)
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "DELETE"

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(EngineModelStatus.self, from: data)
    }

    public func validateHuggingFaceAccess(_ request: HuggingFaceTokenValidationRequest) async throws -> HuggingFaceAuthStatus {
        let endpoint = baseURL.appending(path: "huggingface").appending(path: "validate")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(HuggingFaceAuthStatus.self, from: data)
    }

    public func cleanup(_ request: CleanupRequest) async throws -> CleanupResult {
        let endpoint = baseURL.appending(path: "cleanup")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(CleanupResult.self, from: data)
    }

    public func translationProviders() async throws -> [TranslationProviderInfo] {
        let endpoint = baseURL
            .appending(path: "translation")
            .appending(path: "providers")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode([TranslationProviderInfo].self, from: data)
    }

    public func translationCapabilities(
        providerID: String,
        modelProviderID: String = "",
        modelPath: String = "",
        asrProviderID: String = ASRProviderKind.parakeetTDTMLX.rawValue
    ) async throws -> TranslationCapabilities {
        let endpoint = baseURL
            .appending(path: "translation")
            .appending(path: "capabilities")
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "provider_id", value: providerID),
            URLQueryItem(name: "model_provider_id", value: modelProviderID),
            URLQueryItem(name: "model_path", value: modelPath),
            URLQueryItem(name: "asr_provider", value: asrProviderID),
        ]
        guard let url = components?.url else {
            throw URLError(.badURL)
        }

        let (data, response) = try await performGET(url)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(TranslationCapabilities.self, from: data)
    }

    public func translate(_ request: TranslationRequest) async throws -> TranslationResult {
        let endpoint = baseURL.appending(path: "translate")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(TranslationResult.self, from: data)
    }

    public func validateTranslations(_ request: TranslationValidationRequest) async throws -> TranslationValidationResponse {
        let endpoint = baseURL
            .appending(path: "translation")
            .appending(path: "validate")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 600
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(TranslationValidationResponse.self, from: data)
    }

    public func aiHandoff(_ request: AIHandoffRequest) async throws -> AIHandoffResult {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "ai")
            .appending(path: "handoff")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(AIHandoffResult.self, from: data)
    }

    public func aiChat(_ request: AIChatRequest) async throws -> AIChatResult {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "ai")
            .appending(path: "chat")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(AIChatResult.self, from: data)
    }

    public func textLLMModels(_ request: TextLLMModelListRequest) async throws -> TextLLMModelListResponse {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "ai")
            .appending(path: "models")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(TextLLMModelListResponse.self, from: data)
    }

    public func transcribe(audio: Data, provider: ASRProviderKind) async throws -> TranscribeResult {
        var components = URLComponents(url: baseURL.appending(path: "transcribe"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "provider", value: provider.rawValue)]
        guard let endpoint = components?.url else { throw EngineError.invalidURL }

        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.httpBody = audio

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(TranscribeResult.self, from: data)
    }

    public func engineStatus() async throws -> EngineRuntimeStatus {
        let endpoint = baseURL.appending(path: "api").appending(path: "status")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(EngineRuntimeStatus.self, from: data)
    }

    public func voiceSettingsProfiles() async throws -> [EngineVoiceProfileInfo] {
        struct ProfilesEnvelope: Decodable {
            let profiles: [EngineVoiceProfileInfo]
        }
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "settings")
            .appending(path: "profiles")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try JSONDecoder().decode(ProfilesEnvelope.self, from: data).profiles
    }

    public func events(limit: Int = 12) async throws -> [EngineEventRecord] {
        var components = URLComponents(
            url: baseURL.appending(path: "api").appending(path: "events"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "limit", value: String(max(1, limit)))]
        guard let endpoint = components?.url else { throw EngineError.invalidURL }
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode([EngineEventRecord].self, from: data)
    }

    public func checkGrammar(
        text: String,
        protectedTerms: [String] = [],
        ruleOverrides: [String: Bool] = [:]
    ) async throws -> GrammarCheckResponse {
        let endpoint = baseURL.appending(path: "api").appending(path: "grammar")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 0.35
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(
            GrammarCheckRequest(
                text: text,
                protectedTerms: protectedTerms,
                ruleOverrides: ruleOverrides
            )
        )
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(GrammarCheckResponse.self, from: data)
    }

    public func grammarRules() async throws -> [GrammarRuleInfo] {
        let endpoint = baseURL.appending(path: "api").appending(path: "grammar").appending(path: "rules")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode([GrammarRuleInfo].self, from: data)
    }

    // MARK: - LFM3-Audio-2B Omni & Smart Complexity Router

    public func omniStatus() async throws -> OmniRuntimeStatus {
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "status")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try JSONDecoder().decode(OmniRuntimeStatus.self, from: data)
    }

    @discardableResult
    public func omniUnload() async throws -> Bool {
        struct UnloadResponse: Decodable { let unloaded: Bool }
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "unload")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(UnloadResponse.self, from: data).unloaded
    }

    public func omniDictate(_ request: OmniDictateRequest, timeoutSeconds: Double = 60.0) async throws -> OmniDictateResult {
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "dictate")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(OmniDictateResult.self, from: data)
    }

    public func omniTranslate(_ request: OmniTranslateRequest, timeoutSeconds: Double = 60.0) async throws -> OmniTranslateResult {
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "translate")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(OmniTranslateResult.self, from: data)
    }

    public func omniRoute(_ request: OmniRouteRequest, timeoutSeconds: Double = 45.0) async throws -> OmniRouteResult {
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "route")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(request)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(OmniRouteResult.self, from: data)
    }

    public func omniTTS(
        text: String,
        language: String? = nil,
        voice: String? = nil,
        audioTemperature: Double? = nil,
        audioRepetitionPenalty: Double? = nil
    ) async throws -> Data {
        struct TtsPayload: Encodable {
            let text: String
            let language: String?
            let voice: String?
            let audioTemperature: Double?
            let audioRepetitionPenalty: Double?
        }
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "tts")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 45.0
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(
            TtsPayload(
                text: text,
                language: language,
                voice: voice,
                audioTemperature: audioTemperature,
                audioRepetitionPenalty: audioRepetitionPenalty
            )
        )

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return data
    }

    public func emberVoicePersona() async throws -> EmberVoicePersona {
        let endpoint = baseURL.appending(path: "api").appending(path: "ember").appending(path: "voice-persona")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try JSONDecoder().decode(EmberVoicePersona.self, from: data)
    }

    @discardableResult
    public func saveEmberVoicePersona(_ persona: EmberVoicePersona) async throws -> EmberVoicePersona {
        let endpoint = baseURL.appending(path: "api").appending(path: "ember").appending(path: "voice-persona")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "PUT"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(persona)

        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(EmberVoicePersona.self, from: data)
    }

    public func omniMemories() async throws -> [OmniMemoryRecord] {
        struct MemoriesEnvelope: Decodable {
            let memories: [OmniMemoryRecord]
        }
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "memories")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(MemoriesEnvelope.self, from: data).memories
    }

    @discardableResult
    public func saveOmniMemory(
        category: String = "fact",
        content: String,
        tags: [String] = [],
        source: String = "user",
        importance: Int = 4
    ) async throws -> OmniMemoryRecord {
        struct SaveRequest: Encodable {
            let category: String
            let content: String
            let tags: [String]
            let source: String
            let importance: Int
        }
        struct SaveEnvelope: Decodable {
            let memory: OmniMemoryRecord
        }
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "memories")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try EngineCoding.encoder.encode(
            SaveRequest(category: category, content: content, tags: tags, source: source, importance: importance)
        )
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try EngineCoding.decoder.decode(SaveEnvelope.self, from: data).memory
    }

    @discardableResult
    public func deleteOmniMemory(id: String) async throws -> Bool {
        struct DeleteEnvelope: Decodable { let deleted: Bool }
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "memories").appending(path: id)
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "DELETE"
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(DeleteEnvelope.self, from: data).deleted
    }

    @discardableResult
    public func clearOmniMemories() async throws -> Int {
        struct ClearEnvelope: Decodable { let cleared: Int }
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "memories")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "DELETE"
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(ClearEnvelope.self, from: data).cleared
    }

    @discardableResult
    public func omniWarm(timeoutSeconds: Double = 60.0) async throws -> OmniRuntimeStatus {
        let endpoint = baseURL.appending(path: "api").appending(path: "omni").appending(path: "warm")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeoutSeconds
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(OmniRuntimeStatus.self, from: data)
    }

    public func omniKvMemoryStatus() async throws -> OmniKvMemoryStatus {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "omni")
            .appending(path: "memories")
            .appending(path: "kv")
        let (data, response) = try await performGET(endpoint)
        try validate(response, data: data)
        return try JSONDecoder().decode(OmniKvMemoryStatus.self, from: data)
    }

    @discardableResult
    public func configureOmniKvMemory(
        enabled: Bool? = nil,
        autoSync: Bool? = nil,
        maxTokens: Int? = nil
    ) async throws -> OmniKvMemoryStatus {
        struct ConfigBody: Encodable {
            let enabled: Bool?
            let auto_sync: Bool?
            let max_tokens: Int?
        }
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "omni")
            .appending(path: "memories")
            .appending(path: "kv")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(
            ConfigBody(enabled: enabled, auto_sync: autoSync, max_tokens: maxTokens)
        )
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(OmniKvMemoryStatus.self, from: data)
    }

    @discardableResult
    public func rememberOmniKvMemory(text: String, timeoutSeconds: Double = 60.0) async throws -> OmniKvMemoryStatus {
        struct UpsertBody: Encodable {
            let text: String
        }
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "omni")
            .appending(path: "memories")
            .appending(path: "kv")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(UpsertBody(text: text))
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(OmniKvMemoryStatus.self, from: data)
    }

    @discardableResult
    public func syncOmniKvMemoryFromStore(timeoutSeconds: Double = 60.0) async throws -> OmniKvMemoryStatus {
        struct SyncBody: Encodable {
            let sync_from_store: Bool
        }
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "omni")
            .appending(path: "memories")
            .appending(path: "kv")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = timeoutSeconds
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = try JSONEncoder().encode(SyncBody(sync_from_store: true))
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(OmniKvMemoryStatus.self, from: data)
    }

    @discardableResult
    public func clearOmniKvMemory() async throws -> OmniKvMemoryStatus {
        let endpoint = baseURL
            .appending(path: "api")
            .appending(path: "omni")
            .appending(path: "memories")
            .appending(path: "kv")
        var urlRequest = URLRequest(url: endpoint)
        urlRequest.httpMethod = "DELETE"
        let (data, response) = try await perform(urlRequest)
        try validate(response, data: data)
        return try JSONDecoder().decode(OmniKvMemoryStatus.self, from: data)
    }

    private func performGET(_ url: URL) async throws -> (Data, URLResponse) {
        try await perform(URLRequest(url: url))
    }

    private func perform(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var authenticatedRequest = request
        if let token = authTokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            authenticatedRequest.setValue(token, forHTTPHeaderField: EngineAuthTokenStore.headerName)
        }
        return try await urlSession.data(for: authenticatedRequest)
    }

    private func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            throw EngineError.badStatus(http.statusCode, Self.errorDetail(from: data))
        }
    }

    private func setHuggingFaceAuthorization(_ token: String, on request: inout URLRequest) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        request.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
    }

    private static func errorDetail(from data: Data) -> String? {
        struct ErrorPayload: Decodable {
            let detail: String
        }

        if let payload = try? EngineCoding.decoder.decode(ErrorPayload.self, from: data) {
            return payload.detail
        }

        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

extension EngineClient.EngineError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .badStatus(let status, let detail):
            if let detail, !detail.isEmpty {
                return "Engine returned \(status): \(detail)"
            }
            return "Engine returned \(status)"
        case .invalidURL:
            return "Invalid engine URL"
        }
    }
}
