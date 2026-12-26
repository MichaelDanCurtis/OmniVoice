import Accelerate
import Foundation
import OmniVoiceCore
import OSLog

/// On-device CoreML ANE Parakeet live conversation session that conforms to
/// `CloudStreamingTranscriber`, enabling 100% offline 2-track (Me / Them)
/// meeting & conversation recording without requiring Python or cloud APIs.
final class LocalParakeetConversationSession: CloudStreamingTranscriber, @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.omnicadence.app", category: "LocalConversationASR")
    private static let sampleRate16k = 16_000
    private static let maxLivePreviewSamples = 16_000 * 12

    private let keytermsStorage: [String]
    private let lock = NSLock()
    private var sourceRate: Int = 16_000
    private var policy = RealtimeCommitPolicy(
        speechRMSThreshold: 0.012,
        silenceToCommitMs: 750,
        minSpeechMs: 320,
        maxUncommittedMs: 12_000
    )
    private var audioMsTotal = 0
    private var segmentStartMs = 0
    private var currentSamples16k: [Float] = []
    private var lastLivePreviewMs = 0
    private var isLivePreviewInFlight = false
    private var committedTexts: [String] = []
    private var latestPreviewText = ""
    private var isClosed = false
    private var pendingTasks: [Task<Void, Never>] = []
    private var keyterms: [String] = []

    private var onPartialStorage: (@Sendable (String) -> Void)?
    private var onSegmentsStorage: (@Sendable ([DeepgramAPIHelper.DiarizedSegment]) -> Void)?

    var onPartial: (@Sendable (String) -> Void)? {
        get { lock.withLock { onPartialStorage } }
        set { lock.withLock { onPartialStorage = newValue } }
    }

    var onDiarizedSegments: (@Sendable ([DeepgramAPIHelper.DiarizedSegment]) -> Void)? {
        get { lock.withLock { onSegmentsStorage } }
        set { lock.withLock { onSegmentsStorage = newValue } }
    }

    init(keyterms: [String] = []) {
        self.keytermsStorage = keyterms
    }

    func start(sampleRate: Int, diarize _: Bool, keyterms: [String]) throws {
        lock.withLock {
            sourceRate = max(8_000, sampleRate)
            policy.reset()
            audioMsTotal = 0
            segmentStartMs = 0
            currentSamples16k.removeAll(keepingCapacity: true)
            currentSamples16k.reserveCapacity(Self.sampleRate16k * 6)
            lastLivePreviewMs = 0
            isLivePreviewInFlight = false
            committedTexts = []
            latestPreviewText = ""
            isClosed = false
            self.keyterms = keyterms.isEmpty ? keytermsStorage : keyterms
        }
        Task {
            try? await CoreMLParakeetTranscriber.shared.prepareIfNeeded()
        }
    }

    func sendPCM16(_ data: Data) {
        guard !data.isEmpty else { return }
        let sampleCount = data.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        var pcm16 = [Int16](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            pcm16.withUnsafeMutableBytes { dst in
                guard let dstBase = dst.baseAddress else { return }
                memcpy(dstBase, base, sampleCount * MemoryLayout<Int16>.size)
            }
        }

        let rate: Int = lock.withLock { sourceRate }
        let samples16k = AudioCaptureService.resamplePCM16To16kHzFloat(pcm16, sourceSampleRate: Double(rate))
        guard !samples16k.isEmpty else { return }

        var rms: Float = 0
        samples16k.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_rmsqv(base, 1, &rms, vDSP_Length(samples16k.count))
        }
        let durationMs = max(1, Int((Double(samples16k.count) * 1000.0 / Double(Self.sampleRate16k)).rounded()))

        var commitPayload: (samples: [Float], startMs: Int, endMs: Int, terms: [String])?
        var previewPayload: (samples: [Float], startMs: Int, endMs: Int, terms: [String])?

        lock.withLock {
            guard !isClosed else { return }
            currentSamples16k.append(contentsOf: samples16k)
            audioMsTotal += durationMs
            let action = policy.ingest(durationMs: durationMs, rms: rms)

            switch action {
            case .commit:
                let captured = currentSamples16k
                let start = segmentStartMs
                let end = audioMsTotal
                currentSamples16k.removeAll(keepingCapacity: true)
                segmentStartMs = audioMsTotal
                lastLivePreviewMs = audioMsTotal
                policy.reset()
                if captured.count >= 2_400 {
                    commitPayload = (captured, start, end, keyterms)
                }
            case .clear:
                currentSamples16k.removeAll(keepingCapacity: true)
                segmentStartMs = audioMsTotal
                lastLivePreviewMs = audioMsTotal
                policy.reset()
            case .none:
                // Emit an occasional live preview (~1.5s cadence) while the speaker is talking.
                if !isLivePreviewInFlight,
                   policy.speechMsSinceCommit >= 700,
                   audioMsTotal - lastLivePreviewMs >= 1_500,
                   currentSamples16k.count >= 4_000,
                   currentSamples16k.count <= Self.maxLivePreviewSamples {
                    isLivePreviewInFlight = true
                    lastLivePreviewMs = audioMsTotal
                    previewPayload = (currentSamples16k, segmentStartMs, audioMsTotal, keyterms)
                }
            }
        }

        if let commitPayload {
            enqueueDecode(
                samples: commitPayload.samples,
                startMs: commitPayload.startMs,
                endMs: commitPayload.endMs,
                terms: commitPayload.terms,
                isFinal: true
            )
        } else if let previewPayload {
            enqueueDecode(
                samples: previewPayload.samples,
                startMs: previewPayload.startMs,
                endMs: previewPayload.endMs,
                terms: previewPayload.terms,
                isFinal: false
            )
        }
    }

    func finish() async -> String {
        var finalPayload: (samples: [Float], startMs: Int, endMs: Int, terms: [String])?
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            if policy.hasCommittableSpeech && currentSamples16k.count >= 2_400 {
                finalPayload = (currentSamples16k, segmentStartMs, audioMsTotal, keyterms)
            }
            currentSamples16k.removeAll(keepingCapacity: false)
            policy.reset()
        }

        if let finalPayload {
            enqueueDecode(
                samples: finalPayload.samples,
                startMs: finalPayload.startMs,
                endMs: finalPayload.endMs,
                terms: finalPayload.terms,
                isFinal: true
            )
        }

        let tasksToWait: [Task<Void, Never>] = lock.withLock {
            let copy = pendingTasks
            pendingTasks.removeAll()
            return copy
        }
        for task in tasksToWait {
            await task.value
        }
        return lock.withLock { committedTexts.joined(separator: " ") }
    }

    func cancel() {
        let tasksToCancel: [Task<Void, Never>] = lock.withLock {
            isClosed = true
            currentSamples16k.removeAll(keepingCapacity: false)
            policy.reset()
            let copy = pendingTasks
            pendingTasks.removeAll()
            return copy
        }
        for task in tasksToCancel {
            task.cancel()
        }
    }

    private func enqueueDecode(
        samples: [Float],
        startMs: Int,
        endMs: Int,
        terms: [String],
        isFinal: Bool
    ) {
        let task = Task { [weak self] in
            defer {
                if !isFinal {
                    self?.lock.withLock { self?.isLivePreviewInFlight = false }
                }
            }
            do {
                let raw = try await CoreMLParakeetTranscriber.shared.transcribe(
                    samples16kHz: samples,
                    contextBiasTerms: terms
                )
                guard !Task.isCancelled, let self else { return }
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return }

                let (combined, partialCB, segCB): (
                    String,
                    (@Sendable (String) -> Void)?,
                    (@Sendable ([DeepgramAPIHelper.DiarizedSegment]) -> Void)?
                ) = self.lock.withLock {
                    if isFinal {
                        self.committedTexts.append(text)
                        self.latestPreviewText = ""
                    } else {
                        self.latestPreviewText = text
                    }
                    var parts = self.committedTexts
                    if !self.latestPreviewText.isEmpty {
                        parts.append(self.latestPreviewText)
                    }
                    return (parts.joined(separator: " "), self.onPartialStorage, self.onSegmentsStorage)
                }

                let segment = DeepgramAPIHelper.DiarizedSegment(
                    speakerIndex: nil,
                    text: text,
                    startMs: startMs,
                    endMs: max(startMs, endMs),
                    isFinal: isFinal,
                    speechFinal: isFinal
                )
                segCB?([segment])
                if !combined.isEmpty {
                    partialCB?(combined)
                }
            } catch {
                Self.logger.debug("Local conversation segment decode skipped: \(error.localizedDescription, privacy: .public)")
            }
        }
        lock.withLock {
            // Keep pendingTasks pruned to active tasks so long meetings don't accumulate handles.
            pendingTasks.removeAll { $0.isCancelled }
            if pendingTasks.count > 64 {
                pendingTasks.removeFirst(pendingTasks.count - 32)
            }
            pendingTasks.append(task)
        }
    }
}
