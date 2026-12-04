import Foundation

/// Overall acoustic health rating produced by OmniCadence's guided Mic & Voice Profiler.
public enum MicQualityGrade: String, CaseIterable, Codable, Equatable, Sendable {
    case studio = "studio"
    case good = "good"
    case noisy = "noisy"
    case tooQuiet = "too_quiet"
    case clipping = "clipping"

    public var displayName: String {
        switch self {
        case .studio: return "Studio Clean"
        case .good: return "Good"
        case .noisy: return "Noisy Room"
        case .tooQuiet: return "Quiet Input"
        case .clipping: return "Input Clipping"
        }
    }
}

/// Guided calibration steps spoken by the user to build a per-microphone acoustic & voice profile.
public enum MicCalibrationStep: Int, CaseIterable, Identifiable, Sendable {
    case roomSilence = 0
    case naturalSpeech = 1
    case questionIntonation = 2

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .roomSilence: return "Room Silence"
        case .naturalSpeech: return "Natural Voice"
        case .questionIntonation: return "Question Cadence"
        }
    }

    public var instruction: String {
        switch self {
        case .roomSilence:
            return "Stay quiet for 2.5 seconds so OmniCadence can measure your room's baseline noise floor."
        case .naturalSpeech:
            return "Read this sentence aloud at your normal speaking volume:"
        case .questionIntonation:
            return "Ask this question aloud naturally so OmniCadence learns your rising intonation:"
        }
    }

    public var promptScript: String? {
        switch self {
        case .roomSilence:
            return nil
        case .naturalSpeech:
            return "Hey OmniCadence, let's calibrate my microphone and voice profile so dictation stays fast and accurate."
        case .questionIntonation:
            return "Are we ready to ship this update right now?"
        }
    }

    public var recommendedDurationSeconds: Double {
        switch self {
        case .roomSilence: return 2.5
        case .naturalSpeech: return 5.5
        case .questionIntonation: return 4.0
        }
    }
}

/// Persistent per-microphone acoustic & vocal calibration profile stored locally in preferences.
public struct MicVoiceProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var microphoneName: String
    public var ambientNoiseRMS: Float
    public var normalSpeechRMS: Float
    public var peakAmplitude: Float
    public var snrDecibels: Double
    public var baselineF0Hz: Double
    public var questionPitchRiseRatio: Double
    public var recommendedVADTrigger: Float
    public var recommendedGainBoost: Float
    public var grade: MicQualityGrade
    public var guidanceSummary: String
    public var voiceprintEmbedding: [Float]?
    public var calibratedAt: Date

    public init(
        id: String,
        microphoneName: String,
        ambientNoiseRMS: Float,
        normalSpeechRMS: Float,
        peakAmplitude: Float,
        snrDecibels: Double,
        baselineF0Hz: Double,
        questionPitchRiseRatio: Double,
        recommendedVADTrigger: Float,
        recommendedGainBoost: Float,
        grade: MicQualityGrade,
        guidanceSummary: String,
        voiceprintEmbedding: [Float]? = nil,
        calibratedAt: Date = Date()
    ) {
        self.id = id
        self.microphoneName = microphoneName
        self.ambientNoiseRMS = ambientNoiseRMS
        self.normalSpeechRMS = normalSpeechRMS
        self.peakAmplitude = peakAmplitude
        self.snrDecibels = snrDecibels
        self.baselineF0Hz = baselineF0Hz
        self.questionPitchRiseRatio = questionPitchRiseRatio
        self.recommendedVADTrigger = recommendedVADTrigger
        self.recommendedGainBoost = recommendedGainBoost
        self.grade = grade
        self.guidanceSummary = guidanceSummary
        self.voiceprintEmbedding = voiceprintEmbedding
        self.calibratedAt = calibratedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case microphoneName = "microphone_name"
        case ambientNoiseRMS = "ambient_noise_rms"
        case normalSpeechRMS = "normal_speech_rms"
        case peakAmplitude = "peak_amplitude"
        case snrDecibels = "snr_decibels"
        case baselineF0Hz = "baseline_f0_hz"
        case questionPitchRiseRatio = "question_pitch_rise_ratio"
        case recommendedVADTrigger = "recommended_vad_trigger"
        case recommendedGainBoost = "recommended_gain_boost"
        case grade
        case guidanceSummary = "guidance_summary"
        case voiceprintEmbedding = "voiceprint_embedding"
        case calibratedAt = "calibrated_at"
    }

    private enum CamelCodingKeys: String, CodingKey {
        case id
        case microphoneName
        case ambientNoiseRMS = "ambientNoiseRms"
        case normalSpeechRMS = "normalSpeechRms"
        case peakAmplitude
        case snrDecibels
        case baselineF0Hz = "baselineF0Hz"
        case questionPitchRiseRatio
        case recommendedVADTrigger = "recommendedVadTrigger"
        case recommendedGainBoost
        case grade
        case guidanceSummary
        case voiceprintEmbedding
        case calibratedAt
    }

    public init(from decoder: Decoder) throws {
        let snake = try? decoder.container(keyedBy: CodingKeys.self)
        let camel = try? decoder.container(keyedBy: CamelCodingKeys.self)

        let id = (try? snake?.decode(String.self, forKey: .id))
            ?? (try? camel?.decode(String.self, forKey: .id))
            ?? "default"
        let name = (try? snake?.decodeIfPresent(String.self, forKey: .microphoneName))
            ?? (try? camel?.decodeIfPresent(String.self, forKey: .microphoneName))
            ?? "Default Microphone"
        let noise = (try? snake?.decodeIfPresent(Float.self, forKey: .ambientNoiseRMS))
            ?? (try? camel?.decodeIfPresent(Float.self, forKey: .ambientNoiseRMS))
            ?? 0.004
        let speech = (try? snake?.decodeIfPresent(Float.self, forKey: .normalSpeechRMS))
            ?? (try? camel?.decodeIfPresent(Float.self, forKey: .normalSpeechRMS))
            ?? 0.08
        let peak = (try? snake?.decodeIfPresent(Float.self, forKey: .peakAmplitude))
            ?? (try? camel?.decodeIfPresent(Float.self, forKey: .peakAmplitude))
            ?? 0.45
        let snr = (try? snake?.decodeIfPresent(Double.self, forKey: .snrDecibels))
            ?? (try? camel?.decodeIfPresent(Double.self, forKey: .snrDecibels))
            ?? 26.0
        let f0 = (try? snake?.decodeIfPresent(Double.self, forKey: .baselineF0Hz))
            ?? (try? camel?.decodeIfPresent(Double.self, forKey: .baselineF0Hz))
            ?? 145.0
        let rise = (try? snake?.decodeIfPresent(Double.self, forKey: .questionPitchRiseRatio))
            ?? (try? camel?.decodeIfPresent(Double.self, forKey: .questionPitchRiseRatio))
            ?? 1.18
        let vad = (try? snake?.decodeIfPresent(Float.self, forKey: .recommendedVADTrigger))
            ?? (try? camel?.decodeIfPresent(Float.self, forKey: .recommendedVADTrigger))
            ?? 0.012
        let boost = (try? snake?.decodeIfPresent(Float.self, forKey: .recommendedGainBoost))
            ?? (try? camel?.decodeIfPresent(Float.self, forKey: .recommendedGainBoost))
            ?? 1.0
        let grade = (try? snake?.decodeIfPresent(MicQualityGrade.self, forKey: .grade))
            ?? (try? camel?.decodeIfPresent(MicQualityGrade.self, forKey: .grade))
            ?? .good
        let guidance = (try? snake?.decodeIfPresent(String.self, forKey: .guidanceSummary))
            ?? (try? camel?.decodeIfPresent(String.self, forKey: .guidanceSummary))
            ?? "Calibrated microphone profile."
        let embedding = (try? snake?.decodeIfPresent([Float].self, forKey: .voiceprintEmbedding))
            ?? (try? camel?.decodeIfPresent([Float].self, forKey: .voiceprintEmbedding))
        let calibratedAt = (try? snake?.decodeIfPresent(Date.self, forKey: .calibratedAt))
            ?? (try? camel?.decodeIfPresent(Date.self, forKey: .calibratedAt))
            ?? Date()

        self.init(
            id: id,
            microphoneName: name,
            ambientNoiseRMS: noise,
            normalSpeechRMS: speech,
            peakAmplitude: peak,
            snrDecibels: snr,
            baselineF0Hz: f0,
            questionPitchRiseRatio: rise,
            recommendedVADTrigger: vad,
            recommendedGainBoost: boost,
            grade: grade,
            guidanceSummary: guidance,
            voiceprintEmbedding: embedding,
            calibratedAt: calibratedAt
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(microphoneName, forKey: .microphoneName)
        try container.encode(ambientNoiseRMS, forKey: .ambientNoiseRMS)
        try container.encode(normalSpeechRMS, forKey: .normalSpeechRMS)
        try container.encode(peakAmplitude, forKey: .peakAmplitude)
        try container.encode(snrDecibels, forKey: .snrDecibels)
        try container.encode(baselineF0Hz, forKey: .baselineF0Hz)
        try container.encode(questionPitchRiseRatio, forKey: .questionPitchRiseRatio)
        try container.encode(recommendedVADTrigger, forKey: .recommendedVADTrigger)
        try container.encode(recommendedGainBoost, forKey: .recommendedGainBoost)
        try container.encode(grade, forKey: .grade)
        try container.encode(guidanceSummary, forKey: .guidanceSummary)
        try container.encodeIfPresent(voiceprintEmbedding, forKey: .voiceprintEmbedding)
        try container.encode(calibratedAt, forKey: .calibratedAt)
    }
}

/// Pure-Foundation DSP analyzer that turns guided calibration audio captures into a
/// calibrated `MicVoiceProfile` (noise floor, SNR, VAD threshold, prosody baseline,
/// quality grade + advice, and optional 24-dim local voiceprint).
public enum MicProfileAnalyzer {
    public static func buildProfile(
        microphoneID: String?,
        microphoneName: String,
        silenceSamples16kHz: [Float],
        normalSpeechSamples16kHz: [Float],
        questionSamples16kHz: [Float] = [],
        sampleRate: Double = 16_000,
        now: Date = Date()
    ) -> MicVoiceProfile {
        let profileID = microphoneID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedID = (profileID?.isEmpty == false) ? profileID! : "default"
        let resolvedName = microphoneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "System Default Microphone"
            : microphoneName.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Measure ambient room noise floor (median 20 ms frame RMS so a stray desk bump doesn't skew it)
        let silenceFrameRMS = frameRMSValues(samples: silenceSamples16kHz, sampleRate: sampleRate)
        let rawNoiseFloor = median(silenceFrameRMS) ?? 0.004
        let ambientNoiseRMS = Float(max(0.0005, min(0.25, rawNoiseFloor)))

        // 2. Measure voiced speech RMS & peak amplitude across normal speech (+ question if available)
        let combinedSpeech = normalSpeechSamples16kHz + questionSamples16kHz
        let speechFrameRMS = frameRMSValues(samples: normalSpeechSamples16kHz, sampleRate: sampleRate)
        let activeThreshold = max(Double(ambientNoiseRMS) * 1.8, 0.008)
        let voicedFrameRMS = speechFrameRMS.filter { $0 >= activeThreshold }
        let speechRMSDouble = median(voicedFrameRMS.isEmpty ? speechFrameRMS : voicedFrameRMS) ?? 0.06
        let normalSpeechRMS = Float(max(0.001, min(1.0, speechRMSDouble)))

        var peakAbs: Float = 0
        for s in combinedSpeech {
            let a = abs(s)
            if a.isFinite && a > peakAbs { peakAbs = a }
        }

        // 3. Signal-to-noise ratio (dB)
        let snrRatio = Double(normalSpeechRMS) / max(Double(ambientNoiseRMS), 0.0005)
        let snrDecibels = max(0.0, min(60.0, 20.0 * log10(max(snrRatio, 1.0))))

        // 4. Calibrate VAD trigger threshold cleanly between noise floor and voiced speech
        let noiseMargin = ambientNoiseRMS * 2.5
        let speechFraction = normalSpeechRMS * 0.28
        let rawVAD = max(noiseMargin, min(speechFraction, max(noiseMargin, 0.012)))
        let recommendedVADTrigger = max(Float(0.0055), min(Float(0.045), rawVAD))

        // 5. Gain boost recommendation for quiet mics
        let recommendedGainBoost: Float
        if normalSpeechRMS < 0.025 {
            recommendedGainBoost = min(2.2, max(1.2, 0.06 / max(normalSpeechRMS, 0.01)))
        } else {
            recommendedGainBoost = 1.0
        }

        // 6. Baseline F0 pitch & personalized question pitch-rise calibration
        let baselineF0Hz = estimateMedianPitchHz(samples: normalSpeechSamples16kHz, sampleRate: sampleRate) ?? 145.0
        let questionProsody = ProsodyAnalyzer.analyze(samples16kHz: questionSamples16kHz, sampleRate: sampleRate)
        let questionRise: Double
        if questionProsody.terminalPitchRiseRatio >= 1.08 && questionProsody.terminalPitchRiseRatio <= 1.85 {
            questionRise = questionProsody.terminalPitchRiseRatio
        } else {
            questionRise = 1.18
        }

        // 7. Extract optional 24-dim local voiceprint from combined calibrated speech
        let voiceprintEmbedding = SpeakerVoiceprintExtractor.extractEmbedding(
            from16kHzPCM: combinedSpeech,
            sampleRate: sampleRate
        )

        // 8. Grade & actionable human-readable guidance
        let (grade, guidance): (MicQualityGrade, String) = {
            if peakAbs >= 0.97 {
                return (
                    .clipping,
                    "Input peaks are clipping (\(Int((peakAbs * 100).rounded()))%). Lower your mic input gain by ~15% for cleaner transcription."
                )
            }
            if normalSpeechRMS < 0.020 {
                return (
                    .tooQuiet,
                    "Voice input is quite soft (SNR \(Int(snrDecibels.rounded())) dB). Move closer or bump input gain — OmniCadence lowered your VAD threshold automatically."
                )
            }
            if snrDecibels < 14.0 || ambientNoiseRMS >= 0.025 {
                return (
                    .noisy,
                    "Noticeable background noise detected (SNR \(Int(snrDecibels.rounded())) dB). OmniCadence raised your hands-free VAD threshold to reject room noise."
                )
            }
            if snrDecibels >= 24.0 && ambientNoiseRMS < 0.010 {
                return (
                    .studio,
                    "Studio-clean signal (\(Int(snrDecibels.rounded())) dB SNR, \(Int(baselineF0Hz.rounded())) Hz voice baseline). Calibrated for fast VAD and accurate prosody punctuation."
                )
            }
            return (
                .good,
                "Clean mic profile (\(Int(snrDecibels.rounded())) dB SNR, \(Int(baselineF0Hz.rounded())) Hz baseline). VAD and prosody thresholds tuned to your voice."
            )
        }()

        return MicVoiceProfile(
            id: resolvedID,
            microphoneName: resolvedName,
            ambientNoiseRMS: ambientNoiseRMS,
            normalSpeechRMS: normalSpeechRMS,
            peakAmplitude: peakAbs,
            snrDecibels: snrDecibels,
            baselineF0Hz: baselineF0Hz,
            questionPitchRiseRatio: questionRise,
            recommendedVADTrigger: recommendedVADTrigger,
            recommendedGainBoost: recommendedGainBoost,
            grade: grade,
            guidanceSummary: guidance,
            voiceprintEmbedding: voiceprintEmbedding,
            calibratedAt: now
        )
    }

    // MARK: - Private DSP Helpers

    private static func frameRMSValues(samples: [Float], sampleRate: Double) -> [Double] {
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        let frameSize = max(1, Int((sampleRate * 0.020).rounded()))
        let hopSize = max(1, Int((sampleRate * 0.010).rounded()))
        guard samples.count >= frameSize else { return [] }

        var values: [Double] = []
        values.reserveCapacity(((samples.count - frameSize) / hopSize) + 1)
        var offset = 0
        while offset + frameSize <= samples.count {
            var sumSq: Double = 0
            for i in offset..<(offset + frameSize) {
                let s = Double(samples[i])
                if s.isFinite { sumSq += s * s }
            }
            values.append(sqrt(sumSq / Double(frameSize)))
            offset += hopSize
        }
        return values
    }

    private static func estimateMedianPitchHz(samples: [Float], sampleRate: Double) -> Double? {
        guard sampleRate > 0 else { return nil }
        let frameSize = max(64, Int((sampleRate * 0.030).rounded()))
        let hopSize = max(32, Int((sampleRate * 0.015).rounded()))
        guard samples.count >= frameSize else { return nil }

        let minLag = max(1, Int(floor(sampleRate / 420.0)))
        let maxLag = min(frameSize - 8, Int(ceil(sampleRate / 70.0)))
        guard minLag < maxLag else { return nil }

        var pitches: [Double] = []
        var offset = 0
        while offset + frameSize <= samples.count {
            var mean: Double = 0
            for i in offset..<(offset + frameSize) {
                mean += Double(samples[i])
            }
            mean /= Double(frameSize)

            var energy: Double = 0
            var frame = [Double](repeating: 0, count: frameSize)
            for i in 0..<frameSize {
                let v = Double(samples[offset + i]) - mean
                frame[i] = v
                energy += v * v
            }
            let rms = sqrt(energy / Double(frameSize))
            if rms >= 0.012 {
                var bestLag = -1
                var bestCorr = 0.0
                for lag in minLag...maxLag {
                    let count = frameSize - lag
                    var num = 0.0
                    var e1 = 0.0
                    var e2 = 0.0
                    for i in 0..<count {
                        let a = frame[i]
                        let b = frame[i + lag]
                        num += a * b
                        e1 += a * a
                        e2 += b * b
                    }
                    let denom = sqrt(e1 * e2)
                    guard denom > 1e-12 else { continue }
                    let corr = num / denom
                    if corr > bestCorr {
                        bestCorr = corr
                        bestLag = lag
                    }
                }
                if bestLag > 0 && bestCorr >= 0.48 {
                    pitches.append(sampleRate / Double(bestLag))
                }
            }
            offset += hopSize
        }

        return median(pitches)
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }
}
