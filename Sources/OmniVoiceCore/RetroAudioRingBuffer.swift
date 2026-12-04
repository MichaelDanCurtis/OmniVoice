import Foundation

/// Thread-safe, RAM-only circular Float32 PCM buffer retaining the most recent
/// `capacitySeconds` of 16 kHz mono audio for instant retro-capture.
public final class RetroAudioRingBuffer: @unchecked Sendable {
    public let capacitySamples: Int
    public let sampleRate: Int

    private let lock = NSLock()
    private var storage: [Float]
    private var writeIndex: Int = 0
    private var count: Int = 0
    private var paused: Bool = false

    public init(capacitySeconds: Double = 15.0, sampleRate: Int = 16_000) {
        let clampedSampleRate = max(1, sampleRate)
        let computedCapacity = max(1, Int((max(0.0, capacitySeconds) * Double(clampedSampleRate)).rounded()))
        self.sampleRate = clampedSampleRate
        self.capacitySamples = computedCapacity
        self.storage = [Float](repeating: 0, count: computedCapacity)
    }

    /// When `true`, incoming `append(samples16kHz:)` calls are ignored without clearing existing audio.
    public var isPaused: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return paused
        }
        set {
            lock.lock()
            paused = newValue
            lock.unlock()
        }
    }

    public var bufferedDurationSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(count) / Double(sampleRate)
    }

    public func append(samples16kHz: [Float]) {
        guard !samples16kHz.isEmpty else { return }

        lock.lock()
        defer { lock.unlock() }

        guard !paused else { return }

        let incomingCount = samples16kHz.count
        if incomingCount >= capacitySamples {
            let startOffset = incomingCount - capacitySamples
            samples16kHz.withUnsafeBufferPointer { src in
                storage.withUnsafeMutableBufferPointer { dst in
                    guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                    dstBase.update(from: srcBase.advanced(by: startOffset), count: capacitySamples)
                }
            }
            writeIndex = 0
            count = capacitySamples
            return
        }

        let firstChunk = min(incomingCount, capacitySamples - writeIndex)
        let remaining = incomingCount - firstChunk

        samples16kHz.withUnsafeBufferPointer { src in
            storage.withUnsafeMutableBufferPointer { dst in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                dstBase.advanced(by: writeIndex).update(from: srcBase, count: firstChunk)
                if remaining > 0 {
                    dstBase.update(from: srcBase.advanced(by: firstChunk), count: remaining)
                }
            }
        }

        writeIndex = remaining > 0 ? remaining : (writeIndex + firstChunk) % capacitySamples
        count = min(capacitySamples, count + incomingCount)
    }

    /// Immediately zeroes all samples in RAM and resets the buffer state.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }

        storage.withUnsafeMutableBytes { rawBuffer in
            _ = rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        }
        writeIndex = 0
        count = 0
    }

    /// Returns buffered Float32 PCM samples in chronological order (oldest -> newest).
    public func snapshotSamples(lastSeconds: Double? = nil) -> [Float] {
        lock.lock()
        defer { lock.unlock() }

        guard count > 0 else { return [] }

        let takeCount: Int
        if let lastSeconds {
            guard lastSeconds > 0 else { return [] }
            let requestedSamples = Int((lastSeconds * Double(sampleRate)).rounded())
            guard requestedSamples > 0 else { return [] }
            takeCount = min(count, requestedSamples)
        } else {
            takeCount = count
        }

        let startIndex = ((writeIndex - takeCount) % capacitySamples + capacitySamples) % capacitySamples
        let firstChunk = min(takeCount, capacitySamples - startIndex)
        let remaining = takeCount - firstChunk

        var result = [Float](repeating: 0, count: takeCount)
        storage.withUnsafeBufferPointer { src in
            result.withUnsafeMutableBufferPointer { dst in
                guard let srcBase = src.baseAddress, let dstBase = dst.baseAddress else { return }
                dstBase.update(from: srcBase.advanced(by: startIndex), count: firstChunk)
                if remaining > 0 {
                    dstBase.advanced(by: firstChunk).update(from: srcBase, count: remaining)
                }
            }
        }

        return result
    }

    /// Encodes the chronological snapshot as a 16-bit mono PCM RIFF/WAVE payload.
    public func snapshotWAVData(lastSeconds: Double? = nil) -> Data {
        let floats = snapshotSamples(lastSeconds: lastSeconds)
        var pcm16: [Int16] = []
        pcm16.reserveCapacity(floats.count)

        let scale = Float(Int16.max)
        for sample in floats {
            let finite = sample.isFinite ? sample : 0
            let clamped = max(-1.0 as Float, min(1.0 as Float, finite))
            let rounded = (clamped * scale).rounded()
            pcm16.append(Int16(clamping: Int(rounded)))
        }

        return PCM16WAVEncoder.encode(samples: pcm16, sampleRate: sampleRate)
    }
}
