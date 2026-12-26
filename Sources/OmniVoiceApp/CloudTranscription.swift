import Foundation
import OmniVoiceCore
import OSLog

/// A live cloud speech-to-text stream (Deepgram WebSocket or OpenAI Realtime) that dictation,
/// Command Mode, and the conversation recorder can drive without knowing the vendor.
protocol CloudStreamingTranscriber: AnyObject, Sendable {
    /// Running transcript (committed text + current interim) whenever it changes.
    var onPartial: (@Sendable (String) -> Void)? { get set }
    /// Timestamped segments (speaker-attributed when the vendor diarizes).
    var onDiarizedSegments: (@Sendable ([DeepgramAPIHelper.DiarizedSegment]) -> Void)? { get set }
    /// - Parameter sampleRate: rate of the mono PCM16 passed to `sendPCM16`.
    func start(sampleRate: Int, diarize: Bool, keyterms: [String]) throws
    /// Mono Int16 little-endian PCM at the `start` sample rate.
    func sendPCM16(_ data: Data)
    /// Flushes buffered speech and returns the combined transcript ("" if nothing arrived).
    func finish() async -> String
    func cancel()
}

enum CloudTranscriptionError: LocalizedError {
    case missingAPIKey(provider: CloudTranscriptionProvider)
    case invalidURL(provider: CloudTranscriptionProvider)
    case httpError(provider: CloudTranscriptionProvider, statusCode: Int, message: String)
    case invalidResponse(provider: CloudTranscriptionProvider)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let provider):
            "\(provider.displayName) API key is missing. Add it in Settings → Models → Service Mode."
        case .invalidURL(let provider):
            "Could not build \(provider.displayName) request URL."
        case .httpError(let provider, let code, let message):
            message.isEmpty ? "\(provider.displayName) returned HTTP \(code)." : "\(provider.displayName) (\(code)): \(message)"
        case .invalidResponse(let provider):
            "\(provider.displayName) returned an unexpected response."
        }
    }
}

// MARK: - OpenAI file transcription (REST)

enum OpenAITranscriptionClient {
    static let defaultBaseURL = URL(string: "https://api.openai.com/v1")!

    static func transcribe(
        wavData: Data,
        config: ServiceModeConfiguration,
        apiKey: String,
        keyterms: [String] = [],
        baseURL: URL = defaultBaseURL
    ) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudTranscriptionError.missingAPIKey(provider: .openAI) }
        guard !wavData.isEmpty else { return "" }

        let body = OpenAITranscriptionAPIHelper.transcriptionMultipartBody(
            wavData: wavData,
            model: config.openAIModel,
            language: OpenAITranscriptionAPIHelper.languageCode(from: config.deepgramLanguage),
            prompt: OpenAITranscriptionAPIHelper.vocabularyPrompt(keyterms)
        )
        var request = URLRequest(url: OpenAITranscriptionAPIHelper.transcriptionURL(baseURL: baseURL))
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = body.data

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw CloudTranscriptionError.invalidResponse(provider: .openAI)
        }
        guard (200...299).contains(http.statusCode) else {
            throw CloudTranscriptionError.httpError(
                provider: .openAI,
                statusCode: http.statusCode,
                message: OpenAITranscriptionAPIHelper.parseErrorMessage(from: data)
            )
        }
        return OpenAITranscriptionAPIHelper.parseTranscriptionText(from: data) ?? ""
    }

    /// Validates the key and confirms the selected transcription model is enabled on the account
    /// via `GET /v1/models/{model}` (consumes zero audio credits).
    static func testConnection(
        apiKey: String,
        config: ServiceModeConfiguration,
        baseURL: URL = defaultBaseURL
    ) async throws -> String {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw CloudTranscriptionError.missingAPIKey(provider: .openAI) }

        func probe(_ model: String) async throws -> Int {
            var request = URLRequest(url: OpenAITranscriptionAPIHelper.modelURL(baseURL: baseURL, model: model))
            request.httpMethod = "GET"
            request.timeoutInterval = 12
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw CloudTranscriptionError.invalidResponse(provider: .openAI)
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                throw CloudTranscriptionError.httpError(
                    provider: .openAI,
                    statusCode: http.statusCode,
                    message: OpenAITranscriptionAPIHelper.parseErrorMessage(from: data)
                )
            }
            return http.statusCode
        }

        let fileModel = config.openAIModel.rawValue
        let fileStatus = try await probe(fileModel)
        guard (200...299).contains(fileStatus) else {
            return "Key works, but \(fileModel) isn't available on this account (HTTP \(fileStatus))."
        }
        guard config.openAILiveStreaming else {
            return "Connected to OpenAI (\(fileModel) ready)"
        }
        let liveModel = config.resolvedOpenAIRealtimeModel
        let liveStatus = try await probe(liveModel)
        if (200...299).contains(liveStatus) {
            return "Connected to OpenAI (\(fileModel) + \(liveModel) ready)"
        }
        return "Connected to OpenAI (\(fileModel) ready) — live model \(liveModel) unavailable (HTTP \(liveStatus)); turn off Live Streaming."
    }
}

// MARK: - OpenAI live transcription (Realtime WebSocket)

/// Streams microphone PCM to OpenAI's Realtime API in a transcription-only session.
/// Turn boundaries are decided locally (`RealtimeCommitPolicy`) so long dictations finalize
/// incrementally and silent stretches are discarded instead of being transcribed.
final class OpenAIRealtimeTranscriptionSession: CloudStreamingTranscriber, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.omnicadence.app", category: "OpenAIRealtime")
    private static let finishTimeout: Duration = .milliseconds(3_500)

    private struct Span {
        var startMs: Int
        var endMs: Int
    }

    private let apiKey: String
    private let model: String
    private let language: String?
    private let baseURL: URL

    private let lock = NSLock()
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var sourceRate = 16_000
    private var policy = RealtimeCommitPolicy()
    private var audioMsTotal = 0
    private var uncommittedStartMs = 0
    private var pendingCommitSpans: [Span] = []
    private var outstandingCommits = 0
    private var itemOrder: [String] = []
    private var itemText: [String: String] = [:]
    private var itemSpans: [String: Span] = [:]
    private var completedItems: Set<String> = []
    private var isClosed = false
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var onPartialStorage: (@Sendable (String) -> Void)?
    private var onSegmentsStorage: (@Sendable ([DeepgramAPIHelper.DiarizedSegment]) -> Void)?
    private(set) var lastError: String?

    var onPartial: (@Sendable (String) -> Void)? {
        get { lock.withLock { onPartialStorage } }
        set { lock.withLock { onPartialStorage = newValue } }
    }

    var onDiarizedSegments: (@Sendable ([DeepgramAPIHelper.DiarizedSegment]) -> Void)? {
        get { lock.withLock { onSegmentsStorage } }
        set { lock.withLock { onSegmentsStorage = newValue } }
    }

    init(config: ServiceModeConfiguration, apiKey: String, baseURL: URL = OpenAITranscriptionClient.defaultBaseURL) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.model = config.resolvedOpenAIRealtimeModel
        self.language = OpenAITranscriptionAPIHelper.languageCode(from: config.deepgramLanguage)
        self.baseURL = baseURL
    }

    func start(sampleRate: Int, diarize _: Bool, keyterms: [String]) throws {
        guard !apiKey.isEmpty else { throw CloudTranscriptionError.missingAPIKey(provider: .openAI) }
        guard let url = OpenAITranscriptionAPIHelper.realtimeTranscriptionURL(baseURL: baseURL) else {
            throw CloudTranscriptionError.invalidURL(provider: .openAI)
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        let task = URLSession.shared.webSocketTask(with: request)
        lock.withLock {
            webSocketTask = task
            sourceRate = max(8_000, sampleRate)
            policy.reset()
            audioMsTotal = 0
            uncommittedStartMs = 0
            pendingCommitSpans = []
            outstandingCommits = 0
            itemOrder = []
            itemText = [:]
            itemSpans = [:]
            completedItems = []
            isClosed = false
            lastError = nil
        }
        task.resume()
        let sessionUpdate = OpenAITranscriptionAPIHelper.realtimeSessionUpdateJSON(
            model: model,
            language: language,
            prompt: OpenAITranscriptionAPIHelper.vocabularyPrompt(keyterms)
        )
        task.send(.string(sessionUpdate)) { error in
            if let error {
                Self.logger.error("session.update send failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        receiveTask = Task { [weak self] in
            await self?.receiveLoop(task: task)
        }
    }

    func sendPCM16(_ data: Data) {
        guard !data.isEmpty else { return }
        let rate: Int = lock.withLock { sourceRate }
        let pcm24k = PCM16Resampler.resample(data, from: rate, to: OpenAITranscriptionAPIHelper.realtimeSampleRate)
        guard !pcm24k.isEmpty else { return }
        let durationMs = PCM16Resampler.durationMs(byteCount: pcm24k.count, sampleRate: OpenAITranscriptionAPIHelper.realtimeSampleRate)
        let rms = PCM16Resampler.rmsLevel(pcm24k)

        let (task, action): (URLSessionWebSocketTask?, RealtimeCommitPolicy.Action) = lock.withLock {
            guard !isClosed, let task = webSocketTask else { return (nil, .none) }
            audioMsTotal += durationMs
            return (task, policy.ingest(durationMs: durationMs, rms: rms))
        }
        guard let task else { return }
        task.send(.string(OpenAITranscriptionAPIHelper.realtimeAppendJSON(pcm16: pcm24k))) { _ in }

        switch action {
        case .none:
            break
        case .commit:
            sendCommit(on: task)
        case .clear:
            lock.withLock {
                uncommittedStartMs = audioMsTotal
                policy.reset()
            }
            task.send(.string(OpenAITranscriptionAPIHelper.realtimeClearJSON)) { _ in }
        }
    }

    func finish() async -> String {
        let task: URLSessionWebSocketTask? = lock.withLock {
            isClosed ? nil : webSocketTask
        }
        guard let task else { return combinedTranscript() }

        let shouldCommit = lock.withLock { policy.hasCommittableSpeech }
        if shouldCommit {
            sendCommit(on: task)
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                guard let self else { return }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let ready: Bool = self.lock.withLock {
                        if self.isClosed || self.outstandingCommits == 0 {
                            return true
                        }
                        self.finishContinuation = continuation
                        return false
                    }
                    if ready { continuation.resume() }
                }
            }
            group.addTask {
                try? await Task.sleep(for: Self.finishTimeout)
            }
            _ = await group.next()
            group.cancelAll()
            self.resumeFinishIfWaiting()
        }

        let transcript = combinedTranscript()
        cancel()
        return transcript
    }

    func cancel() {
        let task: URLSessionWebSocketTask? = lock.withLock {
            isClosed = true
            let t = webSocketTask
            webSocketTask = nil
            return t
        }
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .normalClosure, reason: nil)
        resumeFinishIfWaiting()
    }

    // MARK: Private

    private func sendCommit(on task: URLSessionWebSocketTask) {
        lock.withLock {
            pendingCommitSpans.append(Span(startMs: uncommittedStartMs, endMs: audioMsTotal))
            outstandingCommits += 1
            uncommittedStartMs = audioMsTotal
            policy.reset()
        }
        task.send(.string(OpenAITranscriptionAPIHelper.realtimeCommitJSON)) { _ in }
    }

    private func resumeFinishIfWaiting() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            let c = finishContinuation
            finishContinuation = nil
            return c
        }
        continuation?.resume()
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                switch message {
                case .string(let text):
                    handleServerMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handleServerMessage(text)
                    }
                @unknown default:
                    break
                }
            } catch {
                let closedByUs = lock.withLock { isClosed }
                if !closedByUs {
                    Self.logger.error("Realtime socket closed: \(error.localizedDescription, privacy: .public)")
                    lock.withLock { lastError = lastError ?? error.localizedDescription }
                }
                break
            }
        }
        lock.withLock { isClosed = true }
        resumeFinishIfWaiting()
    }

    private func handleServerMessage(_ text: String) {
        guard let event = OpenAITranscriptionAPIHelper.parseRealtimeEvent(text) else { return }
        switch event {
        case .sessionReady, .other:
            return
        case .committed(let itemID):
            lock.withLock {
                registerItemLocked(itemID)
                if !pendingCommitSpans.isEmpty {
                    itemSpans[itemID] = pendingCommitSpans.removeFirst()
                }
            }
        case .delta(let itemID, let delta):
            guard !delta.isEmpty else { return }
            lock.withLock {
                registerItemLocked(itemID)
                if itemSpans[itemID] == nil {
                    itemSpans[itemID] = Span(startMs: uncommittedStartMs, endMs: audioMsTotal)
                }
                if !completedItems.contains(itemID) {
                    itemText[itemID, default: ""] += delta
                }
            }
            emitUpdates(for: itemID, isFinal: false)
        case .completed(let itemID, let transcript):
            let shouldResume: Bool = lock.withLock {
                registerItemLocked(itemID)
                itemText[itemID] = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if completedItems.insert(itemID).inserted {
                    outstandingCommits = max(0, outstandingCommits - 1)
                }
                return outstandingCommits == 0
            }
            emitUpdates(for: itemID, isFinal: true)
            if shouldResume { resumeFinishIfWaiting() }
        case .failed(let itemID, let message):
            Self.logger.error("Transcription failed: \(message, privacy: .public)")
            let shouldResume: Bool = lock.withLock {
                lastError = message
                if let itemID, completedItems.insert(itemID).inserted {
                    outstandingCommits = max(0, outstandingCommits - 1)
                }
                return outstandingCommits == 0
            }
            if shouldResume { resumeFinishIfWaiting() }
        case .error(let code, let message):
            Self.logger.error("Realtime error \(code ?? "-", privacy: .public): \(message, privacy: .public)")
            let shouldResume: Bool = lock.withLock {
                lastError = message
                // A rejected commit (e.g. buffer too small) will never produce a completion.
                if let code, code.contains("commit") || code.contains("buffer") {
                    if !pendingCommitSpans.isEmpty { pendingCommitSpans.removeFirst() }
                    outstandingCommits = max(0, outstandingCommits - 1)
                }
                return outstandingCommits == 0
            }
            if shouldResume { resumeFinishIfWaiting() }
            if let code, code.contains("api_key") || code.contains("auth") || code.contains("model_not_found") {
                cancel()
            }
        }
    }

    private func registerItemLocked(_ itemID: String) {
        if !itemOrder.contains(itemID) {
            itemOrder.append(itemID)
        }
    }

    private func emitUpdates(for itemID: String, isFinal: Bool) {
        let (combined, partialCallback, segmentCallback, segment): (
            String,
            (@Sendable (String) -> Void)?,
            (@Sendable ([DeepgramAPIHelper.DiarizedSegment]) -> Void)?,
            DeepgramAPIHelper.DiarizedSegment?
        ) = lock.withLock {
            let text = (itemText[itemID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let span = itemSpans[itemID] ?? Span(startMs: uncommittedStartMs, endMs: audioMsTotal)
            let segment: DeepgramAPIHelper.DiarizedSegment? = text.isEmpty ? nil : DeepgramAPIHelper.DiarizedSegment(
                speakerIndex: nil,
                text: text,
                startMs: span.startMs,
                endMs: max(span.startMs, isFinal ? span.endMs : audioMsTotal),
                isFinal: isFinal,
                speechFinal: isFinal
            )
            return (buildTranscriptLocked(), onPartialStorage, onSegmentsStorage, segment)
        }
        if let segment, let segmentCallback {
            segmentCallback([segment])
        }
        if !combined.isEmpty {
            partialCallback?(combined)
        }
    }

    private func combinedTranscript() -> String {
        lock.withLock { buildTranscriptLocked() }
    }

    private func buildTranscriptLocked() -> String {
        itemOrder
            .compactMap { itemText[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
