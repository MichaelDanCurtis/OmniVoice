import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import OmniVoiceCore
import os

/// Captures microphone audio via a dedicated input-only CoreAudio `AUHAL` (`kAudioUnitSubType_HALOutput`).
///
/// Why input-only `AUHAL` instead of `AVAudioEngine`:
/// `AVAudioEngine.inputNode` implicitly initializes a duplex input+output HAL unit, which forces
/// CoreAudio to inspect/manage an implicit aggregate device combining the microphone and output
/// speakers/monitors (e.g. HDMI displays). Output sample-rate switches or muting (`beginDictationMute`,
/// `NSSound`) can trigger `IOUnitConfigurationChanged()` and deadlock/livelock `AVAudioIOUnit::_GetHWFormat`
/// on the main thread. Disabling output (`kAudioOutputUnitProperty_EnableIO = 0` on bus 0) completely
/// isolates mic capture from output devices.
final class AudioCaptureService: @unchecked Sendable {
    enum CaptureError: LocalizedError {
        case microphoneNotFound(String)
        case inputNodeUnavailable
        case invalidInputFormat
        case setInputDeviceFailed(OSStatus)
        case audioUnitSetupFailed(OSStatus)
        case startTimedOut

        var errorDescription: String? {
            switch self {
            case .microphoneNotFound(let id):
                "Microphone not found: \(id)"
            case .inputNodeUnavailable:
                "Audio input unit is unavailable"
            case .invalidInputFormat:
                "Could not create a compatible microphone format"
            case .setInputDeviceFailed(let status):
                "Could not select microphone (\(status))"
            case .audioUnitSetupFailed(let status):
                "Could not start audio input (\(status))"
            case .startTimedOut:
                "Audio input hardware timed out while starting"
            }
        }
    }

    private final class RenderContext: @unchecked Sendable {
        let audioUnit: AudioComponentInstance
        let channelCount: Int
        let gainBoost: Float
        let retainSamples: Bool
        weak var service: AudioCaptureService?

        var bufferList: UnsafeMutableAudioBufferListPointer
        private var rawBufferList: UnsafeMutablePointer<AudioBufferList>
        private var channelStorage: [UnsafeMutableRawPointer] = []
        private var scratchFloat: UnsafeMutablePointer<Float>
        private var allocatedFrames: Int

        init(
            audioUnit: AudioComponentInstance,
            channelCount: Int,
            gainBoost: Float,
            retainSamples: Bool,
            service: AudioCaptureService,
            initialFrames: Int = 4096
        ) {
            self.audioUnit = audioUnit
            self.channelCount = max(1, channelCount)
            self.gainBoost = gainBoost
            self.retainSamples = retainSamples
            self.service = service
            self.allocatedFrames = max(512, initialFrames)
            self.bufferList = AudioBufferList.allocate(maximumBuffers: self.channelCount)
            self.rawBufferList = self.bufferList.unsafeMutablePointer
            self.scratchFloat = UnsafeMutablePointer<Float>.allocate(capacity: self.allocatedFrames)
            allocateChannelStorage(frameCapacity: self.allocatedFrames)
        }

        private func allocateChannelStorage(frameCapacity: Int) {
            for ptr in channelStorage {
                ptr.deallocate()
            }
            channelStorage.removeAll(keepingCapacity: true)
            let byteSize = frameCapacity * MemoryLayout<Float32>.size
            for index in 0..<channelCount {
                let ptr = UnsafeMutableRawPointer.allocate(
                    byteCount: byteSize,
                    alignment: MemoryLayout<Float32>.alignment
                )
                channelStorage.append(ptr)
                bufferList[index] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(byteSize),
                    mData: ptr
                )
            }
            if frameCapacity != allocatedFrames {
                scratchFloat.deallocate()
                scratchFloat = UnsafeMutablePointer<Float>.allocate(capacity: frameCapacity)
            }
            allocatedFrames = frameCapacity
        }

        func prepareBuffers(forFrameCount frameCount: UInt32) -> UnsafeMutablePointer<AudioBufferList> {
            let frames = Int(frameCount)
            if frames > allocatedFrames {
                allocateChannelStorage(frameCapacity: max(frames, allocatedFrames * 2))
            }
            let byteSize = UInt32(frames * MemoryLayout<Float32>.size)
            for index in 0..<channelCount {
                bufferList[index].mNumberChannels = 1
                bufferList[index].mDataByteSize = byteSize
                bufferList[index].mData = channelStorage[index]
            }
            return rawBufferList
        }

        var scratchBuffer: UnsafeMutablePointer<Float> {
            scratchFloat
        }

        func floatChannelPointer(at channel: Int) -> UnsafePointer<Float>? {
            guard channel >= 0, channel < channelStorage.count else { return nil }
            return UnsafePointer(channelStorage[channel].assumingMemoryBound(to: Float.self))
        }

        deinit {
            for ptr in channelStorage {
                ptr.deallocate()
            }
            scratchFloat.deallocate()
            rawBufferList.deallocate()
        }
    }

    private let lifecycleLock = NSLock()
    private let lifecycleQueue = DispatchQueue(label: "omnicadence.audio.capture.lifecycle", qos: .userInitiated)
    private var activeUnit: AudioComponentInstance?
    private var activeRenderContextPtr: Unmanaged<RenderContext>?
    private var activeSampleRate: Double = 0
    private var lifecycleGeneration: UInt64 = 0

    private let queue = DispatchQueue(label: "omnicadence.audio.capture")
    private var samples: [Int16] = []
    private var captureSampleRate: Double = 16_000
    private var retainCapturedSamples = true
    private var lastLevelEmitTime: TimeInterval = 0

    var onLevel: ((Float) -> Void)?
    var onPCMChunk: ((Data) -> Void)?
    var onPCM16Chunk: ((Data) -> Void)?

    deinit {
        teardownEngine()
    }

    func inputSampleRate() -> Double {
        lifecycleLock.lock()
        let activeRate = activeSampleRate
        lifecycleLock.unlock()
        if activeRate > 0 {
            return activeRate
        }
        return MicrophoneDeviceService.nominalSampleRate(for: nil) ?? 48_000
    }

    func inputSampleRate(deviceUID: String?) -> Double {
        MicrophoneDeviceService.nominalSampleRate(for: deviceUID) ?? inputSampleRate()
    }

    private func bumpLifecycleGeneration() -> UInt64 {
        lifecycleLock.lock()
        lifecycleGeneration &+= 1
        let generation = lifecycleGeneration
        lifecycleLock.unlock()
        return generation
    }

    private func expireLifecycleGeneration(_ expectedGeneration: UInt64) {
        lifecycleLock.lock()
        if lifecycleGeneration == expectedGeneration {
            lifecycleGeneration &+= 1
        }
        lifecycleLock.unlock()
    }

    /// Starts microphone capture asynchronously off the calling thread (never blocks `@MainActor`
    /// if CoreAudio HAL hardware is slow to respond), guarding against stalled audio drivers.
    @discardableResult
    func startAsync(
        deviceUID: String?,
        retainSamples: Bool = true,
        gainBoost: Float = 1.0,
        timeoutSeconds: TimeInterval = 3.0
    ) async throws -> Double {
        let targetGeneration = bumpLifecycleGeneration()
        let timeoutNanoseconds = UInt64(max(0.5, timeoutSeconds) * 1_000_000_000)

        return try await withCheckedThrowingContinuation { continuation in
            let resumed = OSAllocatedUnfairLock(initialState: false)

            @Sendable func resumeOnce(_ result: Result<Double, Error>) {
                let shouldResume = resumed.withLock { alreadyResumed -> Bool in
                    guard !alreadyResumed else { return false }
                    alreadyResumed = true
                    return true
                }
                guard shouldResume else { return }
                continuation.resume(with: result)
            }

            let timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard !Task.isCancelled else { return }
                self?.expireLifecycleGeneration(targetGeneration)
                resumeOnce(.failure(CaptureError.startTimedOut))
            }

            self.lifecycleQueue.async { [weak self] in
                guard let self else {
                    timeoutTask.cancel()
                    resumeOnce(.failure(CancellationError()))
                    return
                }
                do {
                    let rate = try self.startInternal(
                        deviceUID: deviceUID,
                        retainSamples: retainSamples,
                        gainBoost: gainBoost,
                        expectedGeneration: targetGeneration
                    )
                    timeoutTask.cancel()
                    resumeOnce(.success(rate))
                } catch {
                    timeoutTask.cancel()
                    resumeOnce(.failure(error))
                }
            }
        }
    }

    @discardableResult
    func start(deviceUID: String?, retainSamples: Bool = true, gainBoost: Float = 1.0) throws -> Double {
        lifecycleLock.lock()
        lifecycleGeneration &+= 1
        let targetGeneration = lifecycleGeneration
        lifecycleLock.unlock()

        return try startInternal(
            deviceUID: deviceUID,
            retainSamples: retainSamples,
            gainBoost: gainBoost,
            expectedGeneration: targetGeneration
        )
    }

    private func startInternal(
        deviceUID: String?,
        retainSamples: Bool,
        gainBoost: Float,
        expectedGeneration: UInt64
    ) throws -> Double {
        // Ensure any prior unit is fully stopped & disposed before configuring a new one.
        teardownUnitOnly()

        lifecycleLock.lock()
        let stillCurrentBeforeSetup = (lifecycleGeneration == expectedGeneration)
        lifecycleLock.unlock()
        guard stillCurrentBeforeSetup else {
            throw CancellationError()
        }

        let effectiveGain = min(max(gainBoost.isFinite ? gainBoost : 1.0, 1.0), 3.0)
        queue.sync {
            samples.removeAll()
            retainCapturedSamples = retainSamples
            lastLevelEmitTime = 0
        }

        guard let deviceID = MicrophoneDeviceService.deviceID(for: deviceUID) else {
            throw CaptureError.microphoneNotFound(deviceUID ?? "system default")
        }

        var componentDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &componentDesc) else {
            throw CaptureError.inputNodeUnavailable
        }

        var maybeUnit: AudioComponentInstance?
        let instantiateStatus = AudioComponentInstanceNew(component, &maybeUnit)
        guard instantiateStatus == noErr, let unit = maybeUnit else {
            throw CaptureError.inputNodeUnavailable
        }

        var ownershipTransferred = false
        defer {
            if !ownershipTransferred {
                AudioOutputUnitStop(unit)
                AudioUnitUninitialize(unit)
                AudioComponentInstanceDispose(unit)
            }
        }

        // Disable output on bus 0 FIRST so CoreAudio never attaches speaker/HDMI aggregate devices.
        var disableOutput: UInt32 = 0
        var status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Output,
            0,
            &disableOutput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard status == noErr else {
            throw CaptureError.audioUnitSetupFailed(status)
        }

        // Enable input on bus 1.
        var enableInput: UInt32 = 1
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_EnableIO,
            kAudioUnitScope_Input,
            1,
            &enableInput,
            UInt32(MemoryLayout<UInt32>.size)
        )
        guard status == noErr else {
            throw CaptureError.audioUnitSetupFailed(status)
        }

        // Select the requested input device.
        var mutableDeviceID = deviceID
        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableDeviceID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else {
            throw CaptureError.setInputDeviceFailed(status)
        }

        // Read hardware input format from (kAudioUnitScope_Input, element 1).
        var hwFormat = AudioStreamBasicDescription()
        var hwFormatSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        status = AudioUnitGetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Input,
            1,
            &hwFormat,
            &hwFormatSize
        )
        if status != noErr {
            hwFormat.mSampleRate = 0
            hwFormat.mChannelsPerFrame = 1
        }

        let preferredRate = AudioCaptureFormatResolver.sampleRate(
            selectedDeviceSampleRate: MicrophoneDeviceService.nominalSampleRate(for: deviceUID),
            nodeSampleRate: hwFormat.mSampleRate
        )
        let hardwareRate = hwFormat.mSampleRate > 0 ? hwFormat.mSampleRate : preferredRate
        let channelCount = max(UInt32(1), hwFormat.mChannelsPerFrame)
        let bytesPerSample = UInt32(MemoryLayout<Float32>.size)

        func makeClientASBD(sampleRate: Double) -> AudioStreamBasicDescription {
            AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: bytesPerSample,
                mFramesPerPacket: 1,
                mBytesPerFrame: bytesPerSample,
                mChannelsPerFrame: channelCount,
                mBitsPerChannel: bytesPerSample * 8,
                mReserved: 0
            )
        }

        var chosenRate = preferredRate
        var clientFormat = makeClientASBD(sampleRate: chosenRate)
        status = AudioUnitSetProperty(
            unit,
            kAudioUnitProperty_StreamFormat,
            kAudioUnitScope_Output,
            1,
            &clientFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        )
        if status != noErr, abs(hardwareRate - chosenRate) > 1 {
            chosenRate = hardwareRate
            clientFormat = makeClientASBD(sampleRate: chosenRate)
            status = AudioUnitSetProperty(
                unit,
                kAudioUnitProperty_StreamFormat,
                kAudioUnitScope_Output,
                1,
                &clientFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            )
        }
        guard status == noErr else {
            throw CaptureError.invalidInputFormat
        }

        var maxFramesPerSlice: UInt32 = 4096
        var maxFramesSize = UInt32(MemoryLayout<UInt32>.size)
        _ = AudioUnitGetProperty(
            unit,
            kAudioUnitProperty_MaximumFramesPerSlice,
            kAudioUnitScope_Global,
            0,
            &maxFramesPerSlice,
            &maxFramesSize
        )

        let context = RenderContext(
            audioUnit: unit,
            channelCount: Int(channelCount),
            gainBoost: effectiveGain,
            retainSamples: retainSamples,
            service: self,
            initialFrames: max(4096, Int(maxFramesPerSlice))
        )
        let contextUnmanaged = Unmanaged.passRetained(context)
        var callbackStruct = AURenderCallbackStruct(
            inputProc: Self.auhalInputCallback,
            inputProcRefCon: contextUnmanaged.toOpaque()
        )

        status = AudioUnitSetProperty(
            unit,
            kAudioOutputUnitProperty_SetInputCallback,
            kAudioUnitScope_Global,
            0,
            &callbackStruct,
            UInt32(MemoryLayout<AURenderCallbackStruct>.size)
        )
        guard status == noErr else {
            contextUnmanaged.release()
            throw CaptureError.audioUnitSetupFailed(status)
        }

        status = AudioUnitInitialize(unit)
        guard status == noErr else {
            contextUnmanaged.release()
            throw CaptureError.audioUnitSetupFailed(status)
        }

        // Bail before starting hardware if stop() was called while we were initializing.
        lifecycleLock.lock()
        let stillCurrentBeforeStart = (lifecycleGeneration == expectedGeneration)
        lifecycleLock.unlock()
        guard stillCurrentBeforeStart else {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            contextUnmanaged.release()
            ownershipTransferred = true
            throw CancellationError()
        }

        status = AudioOutputUnitStart(unit)
        guard status == noErr else {
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            contextUnmanaged.release()
            ownershipTransferred = true
            throw CaptureError.audioUnitSetupFailed(status)
        }

        lifecycleLock.lock()
        guard lifecycleGeneration == expectedGeneration else {
            lifecycleLock.unlock()
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
            contextUnmanaged.release()
            ownershipTransferred = true
            throw CancellationError()
        }
        activeUnit = unit
        activeRenderContextPtr = contextUnmanaged
        activeSampleRate = chosenRate
        ownershipTransferred = true
        lifecycleLock.unlock()

        queue.sync {
            self.captureSampleRate = chosenRate
        }
        return chosenRate
    }

    private static let auhalInputCallback: AURenderCallback = {
        inRefCon,
        ioActionFlags,
        inTimeStamp,
        _,
        inNumberFrames,
        _ in
        guard inNumberFrames > 0 else { return noErr }
        let context = Unmanaged<RenderContext>.fromOpaque(inRefCon).takeUnretainedValue()
        let bufferListPtr = context.prepareBuffers(forFrameCount: inNumberFrames)
        let status = AudioUnitRender(
            context.audioUnit,
            ioActionFlags,
            inTimeStamp,
            1,
            inNumberFrames,
            bufferListPtr
        )
        guard status == noErr else { return status }
        context.service?.processRenderedAudio(context: context, frameCount: Int(inNumberFrames))
        return noErr
    }

    private func processRenderedAudio(context: RenderContext, frameCount: Int) {
        guard frameCount > 0 else { return }
        let channelCount = context.channelCount
        let effectiveGain = context.gainBoost
        let shouldRetain = context.retainSamples

        let needsLevel = onLevel != nil
        let level: Float
        if needsLevel, let ch0 = context.floatChannelPointer(at: 0) {
            var meanMagnitude: Float = 0
            vDSP_meamgv(ch0, 1, &meanMagnitude, vDSP_Length(frameCount))
            level = min(1.0, meanMagnitude * effectiveGain)
        } else {
            level = 0
        }

        let needsChunk = onPCMChunk != nil
        let needsPCM16Chunk = onPCM16Chunk != nil
        let chunk = needsChunk ? Self.float32MonoData(context: context, frameCount: frameCount, channelCount: channelCount, gainBoost: effectiveGain) : nil

        var pcm16: [Int16] = []
        if shouldRetain || needsPCM16Chunk {
            Self.appendMonoPCM16Samples(context: context, frameCount: frameCount, channelCount: channelCount, gainBoost: effectiveGain, to: &pcm16)
        }
        let capturedPCM16 = pcm16
        let pcm16Chunk: Data? = needsPCM16Chunk
            ? capturedPCM16.withUnsafeBufferPointer { Data(buffer: $0) }
            : nil

        queue.async {
            if self.retainCapturedSamples && !capturedPCM16.isEmpty {
                self.samples.append(contentsOf: capturedPCM16)
            }
            if needsLevel {
                let now = Date.timeIntervalSinceReferenceDate
                if now - self.lastLevelEmitTime >= 0.065 {
                    self.lastLevelEmitTime = now
                    self.onLevel?(level)
                }
            }
            if let chunk {
                self.onPCMChunk?(chunk)
            }
            if let pcm16Chunk {
                self.onPCM16Chunk?(pcm16Chunk)
            }
        }
    }

    private func teardownEngine() {
        lifecycleLock.lock()
        lifecycleGeneration &+= 1
        let unit = activeUnit
        let contextPtr = activeRenderContextPtr
        activeUnit = nil
        activeRenderContextPtr = nil
        activeSampleRate = 0
        lifecycleLock.unlock()

        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        contextPtr?.release()
    }

    private func teardownUnitOnly() {
        lifecycleLock.lock()
        let unit = activeUnit
        let contextPtr = activeRenderContextPtr
        activeUnit = nil
        activeRenderContextPtr = nil
        activeSampleRate = 0
        lifecycleLock.unlock()

        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        contextPtr?.release()
    }

    func snapshotWAVData() -> (wavData: Data, sampleCount: Int) {
        let (captured, rate) = queue.sync { (samples, captureSampleRate) }
        guard !captured.isEmpty else {
            return (Data(), 0)
        }
        return (PCM16WAVEncoder.encode(samples: captured, sampleRate: Int(rate.rounded())), captured.count)
    }

    /// Zero-disk in-memory 16 kHz mono Float32 snapshot for fast CoreML ANE live partials.
    func snapshotFloat16kHz() -> (samples: [Float], rawSampleCount: Int) {
        let (captured, rate) = queue.sync { (samples, captureSampleRate) }
        guard !captured.isEmpty else {
            return ([], 0)
        }
        return (Self.resamplePCM16To16kHzFloat(captured, sourceSampleRate: rate), captured.count)
    }

    /// Async variant that copies buffered PCM16 quickly on `queue`, then runs resampling off `queue`
    /// so incoming audio capture callbacks are never stalled by live partial snapshots.
    func snapshotFloat16kHzAsync() async -> (samples: [Float], rawSampleCount: Int) {
        let (captured, rate): ([Int16], Double) = await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: (self.samples, self.captureSampleRate))
            }
        }
        guard !captured.isEmpty else { return ([], 0) }
        return await Task.detached(priority: .userInitiated) {
            (Self.resamplePCM16To16kHzFloat(captured, sourceSampleRate: rate), captured.count)
        }.value
    }

    func stop() {
        teardownEngine()
        queue.sync {
            samples.removeAll(keepingCapacity: false)
        }
    }

    /// Keeps only the most recent `seconds` of buffered PCM16 audio so hands-free
    /// open-mic VAD maintains a crisp pre-roll without accumulating minutes of silence.
    func trimToTrailingSeconds(_ seconds: Double) {
        queue.async {
            let maxSamples = max(1, Int((self.captureSampleRate * max(0.1, seconds)).rounded()))
            if self.samples.count > maxSamples {
                self.samples.removeFirst(self.samples.count - maxSamples)
            }
        }
    }

    func stopWAVData() throws -> Data {
        try stopCapturingAudio().wavData
    }

    /// Stops active capture and returns both the optional encoded PCM16 WAV payload and
    /// 16 kHz mono Float32 samples (for prosody analysis and local CoreML ASR).
    func stopCapturingAudio(encodeWAV: Bool = true, resample16kHz: Bool = true) throws -> (wavData: Data, samples16kHz: [Float]) {
        teardownEngine()

        let (captured, rate) = queue.sync { () -> ([Int16], Double) in
            let copy = samples
            let currentRate = captureSampleRate
            samples.removeAll(keepingCapacity: false)
            return (copy, currentRate)
        }
        let wavData = encodeWAV ? PCM16WAVEncoder.encode(samples: captured, sampleRate: Int(rate.rounded())) : Data()
        let samples16kHz = resample16kHz ? Self.resamplePCM16To16kHzFloat(captured, sourceSampleRate: rate) : []
        return (wavData, samples16kHz)
    }

    /// Non-blocking async stop that runs CoreAudio teardown, buffer extraction, WAV encoding,
    /// and 16 kHz resampling off `@MainActor`.
    func stopCapturingAudioAsync(
        encodeWAV: Bool = true,
        resample16kHz: Bool = true
    ) async throws -> (wavData: Data, samples16kHz: [Float]) {
        try await withCheckedThrowingContinuation { continuation in
            lifecycleQueue.async {
                do {
                    let result = try self.stopCapturingAudio(encodeWAV: encodeWAV, resample16kHz: resample16kHz)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    static func resamplePCM16To16kHzFloat(_ pcm16: [Int16], sourceSampleRate: Double) -> [Float] {
        guard !pcm16.isEmpty else { return [] }
        var scale: Float = 1.0 / 32768.0
        let rate = sourceSampleRate > 0 ? sourceSampleRate : 16_000.0
        var sourceFloat = [Float](repeating: 0, count: pcm16.count)
        pcm16.withUnsafeBufferPointer { src in
            sourceFloat.withUnsafeMutableBufferPointer { dst in
                guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                vDSP_vflt16(s, 1, d, 1, vDSP_Length(pcm16.count))
                vDSP_vsmul(d, 1, &scale, d, 1, vDSP_Length(pcm16.count))
            }
        }
        if abs(rate - 16_000.0) < 1.0 {
            return sourceFloat
        }

        let ratio = rate / 16_000.0
        let outputCount = max(1, Int((Double(pcm16.count) / ratio).rounded(.down)))
        var out = [Float](repeating: 0, count: outputCount)

        if ratio > 1.0 {
            // Anti-aliased downsampling: box-average each input window (uses vDSP_desamp for
            // exact integer ratios like 48 kHz -> 16 kHz so high-frequency consonants don't alias).
            let roundedIntRatio = Int(ratio.rounded())
            if roundedIntRatio >= 2 && abs(ratio - Double(roundedIntRatio)) < 0.01 {
                let taps = [Float](repeating: 1.0 / Float(roundedIntRatio), count: roundedIntRatio)
                let validOut = min(outputCount, (sourceFloat.count - roundedIntRatio) / roundedIntRatio + 1)
                if validOut > 0 {
                    sourceFloat.withUnsafeBufferPointer { src in
                        taps.withUnsafeBufferPointer { filter in
                            out.withUnsafeMutableBufferPointer { dst in
                                guard let s = src.baseAddress, let f = filter.baseAddress, let d = dst.baseAddress else { return }
                                vDSP_desamp(s, vDSP_Stride(roundedIntRatio), f, d, vDSP_Length(validOut), vDSP_Length(roundedIntRatio))
                            }
                        }
                    }
                    if validOut < outputCount {
                        out.removeSubrange(validOut..<outputCount)
                    }
                    return out
                }
            }
            let total = sourceFloat.count
            sourceFloat.withUnsafeBufferPointer { src in
                for i in 0..<outputCount {
                    let start = Int(Double(i) * ratio)
                    let end = min(total, max(start + 1, Int(Double(i + 1) * ratio)))
                    var sum: Float = 0
                    for j in start..<end { sum += src[j] }
                    out[i] = sum / Float(max(1, end - start))
                }
            }
            return out
        }

        var control = [Float](repeating: 0, count: outputCount)
        var start: Float = 0
        var step = Float(ratio)
        let maxIdx = Float(max(0, pcm16.count - 1))
        control.withUnsafeMutableBufferPointer { ctrl in
            sourceFloat.withUnsafeBufferPointer { src in
                out.withUnsafeMutableBufferPointer { dst in
                    guard let c = ctrl.baseAddress, let s = src.baseAddress, let d = dst.baseAddress else { return }
                    vDSP_vramp(&start, &step, c, 1, vDSP_Length(outputCount))
                    var lo: Float = 0
                    var hi: Float = maxIdx
                    vDSP_vclip(c, 1, &lo, &hi, c, 1, vDSP_Length(outputCount))
                    vDSP_vlint(s, c, 1, d, 1, vDSP_Length(outputCount), vDSP_Length(pcm16.count))
                }
            }
        }
        return out
    }

    /// Mixes channels into `context.scratchBuffer` and applies vectorized gain + soft-knee limiter only when peak > 0.80.
    private static func fillMonoFloatScratch(
        context: RenderContext,
        frameCount: Int,
        channelCount: Int,
        gainBoost: Float
    ) -> UnsafePointer<Float>? {
        guard frameCount > 0, channelCount > 0 else { return nil }
        guard let ch0 = context.floatChannelPointer(at: 0) else { return nil }
        let applyBoost = gainBoost > 1.01
        if channelCount == 1 && !applyBoost {
            return ch0
        }

        let dst = context.scratchBuffer
        let count = vDSP_Length(frameCount)

        if channelCount == 1 {
            var gain = gainBoost
            vDSP_vsmul(ch0, 1, &gain, dst, 1, count)
        } else {
            memcpy(dst, ch0, frameCount * MemoryLayout<Float>.size)
            var activeChannels = 1
            for ch in 1..<channelCount {
                if let ptr = context.floatChannelPointer(at: ch) {
                    vDSP_vadd(dst, 1, ptr, 1, dst, 1, count)
                    activeChannels += 1
                }
            }
            var scale = (applyBoost ? gainBoost : 1.0) / Float(activeChannels)
            vDSP_vsmul(dst, 1, &scale, dst, 1, count)
        }

        if applyBoost {
            var peak: Float = 0
            vDSP_maxmgv(dst, 1, &peak, count)
            if peak > 0.80 {
                for frame in 0..<frameCount {
                    let val = dst[frame]
                    let absVal = abs(val)
                    if absVal > 0.80 {
                        let sign: Float = val < 0 ? -1.0 : 1.0
                        dst[frame] = sign * (0.80 + 0.195 * tanhf((absVal - 0.80) / 0.195))
                    }
                }
            }
        }
        return UnsafePointer(dst)
    }

    private static func float32MonoData(
        context: RenderContext,
        frameCount: Int,
        channelCount: Int,
        gainBoost: Float
    ) -> Data? {
        guard let monoPtr = fillMonoFloatScratch(
            context: context,
            frameCount: frameCount,
            channelCount: channelCount,
            gainBoost: gainBoost
        ) else {
            return nil
        }
        return Data(bytes: monoPtr, count: frameCount * MemoryLayout<Float>.size)
    }

    private static func appendMonoPCM16Samples(
        context: RenderContext,
        frameCount: Int,
        channelCount: Int,
        gainBoost: Float,
        to samples: inout [Int16]
    ) {
        guard let monoPtr = fillMonoFloatScratch(
            context: context,
            frameCount: frameCount,
            channelCount: channelCount,
            gainBoost: gainBoost
        ) else {
            return
        }

        let tmp = context.scratchBuffer
        let count = vDSP_Length(frameCount)
        var lo: Float = -1.0
        var hi: Float = 1.0
        var scale: Float = Float(Int16.max)
        vDSP_vclip(monoPtr, 1, &lo, &hi, tmp, 1, count)
        vDSP_vsmul(tmp, 1, &scale, tmp, 1, count)

        let chunk = [Int16](unsafeUninitializedCapacity: frameCount) { buffer, initializedCount in
            if let dst = buffer.baseAddress {
                vDSP_vfix16(tmp, 1, dst, 1, count)
                initializedCount = frameCount
            }
        }
        if samples.isEmpty {
            samples = chunk
        } else {
            samples.append(contentsOf: chunk)
        }
    }
}
