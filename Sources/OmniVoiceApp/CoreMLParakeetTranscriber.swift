import Accelerate
import FluidAudio
import Foundation
import OmniVoiceCore

/// Native CoreML / Apple Neural Engine Parakeet TDT v3 transcriber powered by `FluidAudio`.
/// Runs directly in-process on Apple Silicon ANE without requiring the Python engine.
actor CoreMLParakeetTranscriber {
    static let shared = CoreMLParakeetTranscriber()

    private var manager: AsrManager?
    private var cachedDecoderLayerCount: Int?
    private var loadingTask: Task<AsrManager, Error>?
    private var idleUnloadTask: Task<Void, Never>?
    private var activeTranscriptions = 0
    private var idleUnloadSeconds: TimeInterval = 20 * 60
    private let converter = AudioConverter(sampleRate: 16_000)

    var isLoadedInMemory: Bool {
        manager != nil
    }

    func setIdleAutoUnload(minutes: Int) {
        idleUnloadSeconds = minutes > 0 ? TimeInterval(minutes * 60) : 0
        if idleUnloadSeconds <= 0 {
            idleUnloadTask?.cancel()
            idleUnloadTask = nil
        } else if manager != nil && activeTranscriptions == 0 {
            scheduleIdleUnload()
        }
    }

    func unload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        loadingTask?.cancel()
        loadingTask = nil
        manager = nil
        cachedDecoderLayerCount = nil
    }

    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        guard idleUnloadSeconds > 0 else { return }
        let waitSeconds = idleUnloadSeconds
        idleUnloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(waitSeconds))
            guard !Task.isCancelled, let self else { return }
            await self.performIdleUnloadIfUnused()
        }
    }

    private func performIdleUnloadIfUnused() {
        guard activeTranscriptions == 0 else { return }
        unload()
    }

    nonisolated var isModelCached: Bool {
        AsrModels.modelsExist(at: AsrModels.defaultCacheDirectory(for: .v3))
    }

    nonisolated static var cacheDirectoryPath: String {
        AsrModels.defaultCacheDirectory(for: .v3).path
    }

    func prepareIfNeeded() async throws {
        _ = try await loadedManager()
    }

    func transcribe(wavData: Data) async throws -> String {
        guard !wavData.isEmpty else { return "" }

        // Fast zero-disk path for standard mono 16-bit PCM WAV buffers produced by AudioCaptureService.
        if let samples = Self.decodeMonoPCM16WAVInMemory(wavData) {
            return try await transcribe(samples16kHz: samples)
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("omnivoice-ane-\(UUID().uuidString).wav")
        try wavData.write(to: tempURL, options: .atomic)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let samples = try converter.resampleAudioFile(tempURL)
        return try await transcribe(samples16kHz: samples)
    }

    private static func decodeMonoPCM16WAVInMemory(_ data: Data) -> [Float]? {
        guard data.count >= 44 else { return nil }
        return data.withUnsafeBytes { raw -> [Float]? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
            // Check "RIFF" ... "WAVEfmt "
            guard base[0] == 0x52, base[1] == 0x49, base[2] == 0x46, base[3] == 0x46,
                  base[8] == 0x57, base[9] == 0x41, base[10] == 0x56, base[11] == 0x45,
                  base[12] == 0x66, base[13] == 0x6D, base[14] == 0x74, base[15] == 0x20 else {
                return nil
            }
            let audioFormat = UInt16(base[20]) | (UInt16(base[21]) << 8)
            let channels = UInt16(base[22]) | (UInt16(base[23]) << 8)
            let sampleRate = UInt32(base[24]) | (UInt32(base[25]) << 8) | (UInt32(base[26]) << 16) | (UInt32(base[27]) << 24)
            let bitsPerSample = UInt16(base[34]) | (UInt16(base[35]) << 8)
            guard audioFormat == 1, channels == 1, bitsPerSample == 16, sampleRate > 0 else { return nil }

            // Locate the "data" chunk (standard offset 36, or scan forward if extra chunks exist)
            var offset = 36
            while offset + 8 <= data.count {
                let isData = base[offset] == 0x64 && base[offset + 1] == 0x61
                    && base[offset + 2] == 0x74 && base[offset + 3] == 0x61
                let chunkSize = Int(UInt32(base[offset + 4])
                    | (UInt32(base[offset + 5]) << 8)
                    | (UInt32(base[offset + 6]) << 16)
                    | (UInt32(base[offset + 7]) << 24))
                offset += 8
                if isData {
                    let byteCount = min(chunkSize, data.count - offset)
                    let sampleCount = byteCount / 2
                    guard sampleCount > 0 else { return [] }
                    var pcm16 = [Int16](repeating: 0, count: sampleCount)
                    pcm16.withUnsafeMutableBytes { dst in
                        if let dstBase = dst.baseAddress {
                            memcpy(dstBase, base.advanced(by: offset), sampleCount * 2)
                        }
                    }
                    return AudioCaptureService.resamplePCM16To16kHzFloat(pcm16, sourceSampleRate: Double(sampleRate))
                }
                offset += chunkSize
            }
            return nil
        }
    }

    func transcribe(samples16kHz: [Float], contextBiasTerms: [String] = []) async throws -> String {
        try await transcribeTimed(samples16kHz: samples16kHz, contextBiasTerms: contextBiasTerms).text
    }

    func transcribeTimed(samples16kHz: [Float], contextBiasTerms: [String] = []) async throws -> TranscribeResult {
        let empty = TranscribeResult(text: "", provider: .parakeetCoreMLANE)
        // Short-circuit ultra-short taps (< 0.15s) or digital silence before invoking ANE.
        guard samples16kHz.count >= 2_400 else { return empty }
        var peakAmplitude: Float = 0
        samples16kHz.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_maxmgv(base, 1, &peakAmplitude, vDSP_Length(buf.count))
        }
        guard peakAmplitude >= 0.0015 else { return empty }

        idleUnloadTask?.cancel()
        activeTranscriptions += 1
        defer {
            activeTranscriptions = max(0, activeTranscriptions - 1)
            if activeTranscriptions == 0 {
                scheduleIdleUnload()
            }
        }

        let asrManager = try await loadedManager()
        let layerCount: Int
        if let cached = cachedDecoderLayerCount {
            layerCount = cached
        } else {
            let resolved = await asrManager.decoderLayerCount
            cachedDecoderLayerCount = resolved
            layerCount = resolved
        }
        // Pad 80 ms leading + 320 ms trailing silence so Parakeet's Conformer-TDT
        // right-context window flushes the final word cleanly when push-to-talk ends
        // right on the last syllable.
        let leadPad = 1_280
        let tailPad = 5_120
        let leadPadSeconds = Double(leadPad) / 16_000.0
        var padded = [Float](repeating: 0, count: leadPad + samples16kHz.count + tailPad)
        padded.replaceSubrange(leadPad..<(leadPad + samples16kHz.count), with: samples16kHz)

        var decoderState = try TdtDecoderState(decoderLayers: layerCount)
        let result = try await asrManager.transcribe(padded, decoderState: &decoderState)
        let raw = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = raw.isEmpty || contextBiasTerms.isEmpty
            ? raw : ContextualTermTrie(terms: contextBiasTerms).snapTranscript(raw)
        var transcript = TranscribeResult(text: text, provider: .parakeetCoreMLANE)
        transcript.timingWords = buildWordTimings(from: result.tokenTimings ?? []).map {
            SpeechPhrasing.Word($0.word, start: max(0, $0.startTime - leadPadSeconds))
        }
        return transcript
    }

    private func loadedManager() async throws -> AsrManager {
        if let manager, await manager.isAvailable {
            return manager
        }
        if let loadingTask {
            return try await loadingTask.value
        }

        let task = Task<AsrManager, Error> {
            let models = try await AsrModels.downloadAndLoad(version: .v3)
            let instance = AsrManager(config: .default)
            try await instance.loadModels(models)
            return instance
        }
        loadingTask = task
        do {
            let loaded = try await task.value
            manager = loaded
            loadingTask = nil
            return loaded
        } catch {
            loadingTask = nil
            throw error
        }
    }
}
