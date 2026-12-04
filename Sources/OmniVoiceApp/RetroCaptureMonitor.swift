import Accelerate
import AVFoundation
import Foundation
import OmniVoiceCore
import OSLog

/// Opt-in, RAM-only 15-second circular microphone monitor ("Time Machine" Retro-Capture).
///
/// Privacy & reliability guarantees:
/// - Never writes audio to disk; disabling immediately zeroes RAM.
/// - Automatically stops its `AVAudioEngine` tap whenever dictation, Conversation Mode,
///   Command Mode, Ember Walkie-Talkie, or an external meeting/call is active so it never
///   contends with active audio capture or captures private meetings unintentionally.
@MainActor
final class RetroCaptureMonitor {
    enum PauseReason: Hashable {
        case dictation
        case conversation
        case commandMode
        case walkieTalkie
        case meetingActive
    }

    private let logger = Logger(subsystem: "com.omnicadence.app", category: "RetroCapture")
    private let ringBuffer: RetroAudioRingBuffer
    private let audioQueue = DispatchQueue(label: "omnicadence.retro.capture")
    private let captureService = AudioCaptureService()
    private var startTask: Task<Void, Never>?
    private var startGeneration: UInt64 = 0
    private var isEngineRunning = false
    private var isEnabled = false
    private var deviceUID: String?
    private var pausedReasons = Set<PauseReason>()

    init(capacitySeconds: Double = 15.0) {
        self.ringBuffer = RetroAudioRingBuffer(capacitySeconds: capacitySeconds, sampleRate: 16_000)
    }

    var bufferedDurationSeconds: Double {
        ringBuffer.bufferedDurationSeconds
    }

    var isCapturing: Bool {
        isEngineRunning && !ringBuffer.isPaused
    }

    func setConfiguration(enabled: Bool, deviceUID: String?) {
        let deviceChanged = self.deviceUID != deviceUID
        self.deviceUID = deviceUID

        if !enabled {
            isEnabled = false
            stopEngine()
            ringBuffer.clear()
            return
        }

        isEnabled = true
        if deviceChanged && isEngineRunning {
            stopEngine()
        }
        reconcileEngineState()
    }

    func setPaused(_ paused: Bool, reason: PauseReason) {
        if paused {
            pausedReasons.insert(reason)
        } else {
            pausedReasons.remove(reason)
        }
        reconcileEngineState()
    }

    func clearBuffer() {
        ringBuffer.clear()
    }

    func shutdown() {
        isEnabled = false
        pausedReasons.removeAll()
        stopEngine()
        ringBuffer.clear()
    }

    /// Snapshots the most recent buffered speech from RAM (chronological oldest → newest)
    /// and optionally encodes WAV directly from the single snapshot (skip WAV when Parakeet ANE only needs Float32).
    func captureSnapshot(lastSeconds: Double = 15.0, encodeWAV: Bool = true) -> (wavData: Data, samples16kHz: [Float], durationSeconds: Double) {
        let samples = ringBuffer.snapshotSamples(lastSeconds: lastSeconds)
        guard !samples.isEmpty else {
            return (Data(), [], 0)
        }
        let duration = Double(samples.count) / Double(ringBuffer.sampleRate)
        guard encodeWAV else {
            return (Data(), samples, duration)
        }
        var pcm16 = [Int16](repeating: 0, count: samples.count)
        var clipped = [Float](repeating: 0, count: samples.count)
        var lo: Float = -1.0
        var hi: Float = 1.0
        var scale: Float = Float(Int16.max)
        samples.withUnsafeBufferPointer { src in
            clipped.withUnsafeMutableBufferPointer { tmp in
                pcm16.withUnsafeMutableBufferPointer { dst in
                    guard let s = src.baseAddress, let t = tmp.baseAddress, let d = dst.baseAddress else { return }
                    vDSP_vclip(s, 1, &lo, &hi, t, 1, vDSP_Length(samples.count))
                    vDSP_vsmul(t, 1, &scale, t, 1, vDSP_Length(samples.count))
                    vDSP_vfix16(t, 1, d, 1, vDSP_Length(samples.count))
                }
            }
        }
        let wavData = PCM16WAVEncoder.encode(samples: pcm16, sampleRate: ringBuffer.sampleRate)
        return (wavData, samples, duration)
    }

    private func reconcileEngineState() {
        guard isEnabled, pausedReasons.isEmpty else {
            ringBuffer.isPaused = true
            stopEngine()
            return
        }

        // Only start tapping if mic permission is already granted — never trigger a surprise
        // permission prompt on startup just from toggling or relaunching.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            ringBuffer.isPaused = true
            stopEngine()
            return
        }

        ringBuffer.isPaused = false
        if !isEngineRunning {
            startEngine()
        }
    }

    private func startEngine() {
        stopEngine()

        startGeneration &+= 1
        let generation = startGeneration
        let targetUID = deviceUID
        let bufferRef = ringBuffer
        let queue = audioQueue
        let service = captureService
        let sourceRateBox = OSAllocatedUnfairLock(initialState: 48_000.0)

        service.onLevel = nil
        service.onPCM16Chunk = nil
        service.onPCMChunk = { data in
            let sampleCount = data.count / MemoryLayout<Float>.size
            guard sampleCount > 0 else { return }
            let mono: [Float] = data.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: Float.self).baseAddress else { return [] }
                return Array(UnsafeBufferPointer(start: base, count: sampleCount))
            }
            let rate = sourceRateBox.withLock { $0 }
            let resampled = Self.resampleTo16kHz(mono, sourceSampleRate: rate)
            guard !resampled.isEmpty else { return }
            queue.async {
                bufferRef.append(samples16kHz: resampled)
            }
        }

        startTask = Task { @MainActor [weak self] in
            do {
                let actualRate = try await service.startAsync(
                    deviceUID: targetUID,
                    retainSamples: false,
                    gainBoost: 1.0
                )
                sourceRateBox.withLock { $0 = actualRate }
                guard let self,
                      !Task.isCancelled,
                      self.startGeneration == generation,
                      self.isEnabled,
                      self.pausedReasons.isEmpty else {
                    service.onPCMChunk = nil
                    service.stop()
                    return
                }
                self.isEngineRunning = true
                self.logger.info("Retro-capture 15s RAM ring buffer active (AUHAL)")
            } catch {
                guard let self else { return }
                service.onPCMChunk = nil
                self.isEngineRunning = false
                self.logger.warning("Retro-capture start failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private func stopEngine() {
        startGeneration &+= 1
        startTask?.cancel()
        startTask = nil
        captureService.onPCMChunk = nil
        if isEngineRunning {
            let service = captureService
            audioQueue.async {
                service.stop()
            }
        }
        isEngineRunning = false
    }

    private nonisolated static func resampleTo16kHz(_ input: [Float], sourceSampleRate: Double) -> [Float] {
        guard !input.isEmpty else { return [] }
        if abs(sourceSampleRate - 16_000.0) < 1.0 {
            return input
        }
        let ratio = Float(sourceSampleRate / 16_000.0)
        guard ratio > 0 else { return input }
        let outputCount = max(1, Int((Double(input.count) / Double(ratio)).rounded(.down)))
        var start: Float = 0
        var step: Float = ratio
        var lo: Float = 0
        var hi: Float = Float(max(0, input.count - 1))
        var control = [Float](unsafeUninitializedCapacity: outputCount) { buffer, initializedCount in
            guard let ptr = buffer.baseAddress else { return }
            let n = vDSP_Length(outputCount)
            vDSP_vramp(&start, &step, ptr, 1, n)
            vDSP_vclip(ptr, 1, &lo, &hi, ptr, 1, n)
            initializedCount = outputCount
        }
        return [Float](unsafeUninitializedCapacity: outputCount) { buffer, initializedCount in
            guard let dst = buffer.baseAddress else { return }
            input.withUnsafeBufferPointer { src in
                control.withUnsafeBufferPointer { ctrl in
                    guard let s = src.baseAddress, let c = ctrl.baseAddress else { return }
                    vDSP_vlint(s, c, 1, dst, 1, vDSP_Length(outputCount), vDSP_Length(input.count))
                }
            }
            initializedCount = outputCount
        }
    }
}
