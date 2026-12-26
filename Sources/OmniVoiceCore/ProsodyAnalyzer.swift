import Accelerate
import Foundation

public enum ProsodyTerminalHint: String, Equatable, Sendable {
    case neutral
    case question
    case exclamation
    case ellipsis
}

public struct ProsodyAnalysis: Equatable, Sendable {
    public let hint: ProsodyTerminalHint
    public let terminalPitchRiseRatio: Double
    public let peakToMedianEnergyRatio: Double
    public let trailingDecayRatio: Double
    public let confidence: Double

    public static let neutral = ProsodyAnalysis(
        hint: .neutral,
        terminalPitchRiseRatio: 1.0,
        peakToMedianEnergyRatio: 1.0,
        trailingDecayRatio: 1.0,
        confidence: 0.0
    )

    public init(
        hint: ProsodyTerminalHint,
        terminalPitchRiseRatio: Double,
        peakToMedianEnergyRatio: Double,
        trailingDecayRatio: Double,
        confidence: Double
    ) {
        self.hint = hint
        self.terminalPitchRiseRatio = terminalPitchRiseRatio
        self.peakToMedianEnergyRatio = peakToMedianEnergyRatio
        self.trailingDecayRatio = trailingDecayRatio
        self.confidence = confidence
    }
}

public enum ProsodyAnalyzer {
    private static let silenceRMSThreshold: Double = 0.012
    private static let minimumVoicedDurationSeconds: Double = 0.25
    private static let minimumEllipsisDurationSeconds: Double = 0.70
    private static let frameDurationSeconds: Double = 0.020
    private static let hopDurationSeconds: Double = 0.010
    private static let pitchWindowDurationSeconds: Double = 0.030
    private static let minPitchHz: Double = 70.0
    private static let maxPitchHz: Double = 420.0
    private static let minimumAutocorrelationVoicing: Double = 0.45
    private static let minimumApplicationConfidence: Double = 0.55
    private static let maxExclamationWordCount: Int = 14

    private struct FrameMetrics {
        let rms: Double
        let f0: Double?
        let voicingCorrelation: Double
    }

    public static func analyze(
        samples16kHz: [Float],
        sampleRate: Double = 16_000,
        profile: MicVoiceProfile?
    ) -> ProsodyAnalysis {
        let base = analyze(samples16kHz: samples16kHz, sampleRate: sampleRate)
        guard let profile, base.hint == .neutral else { return base }

        // If the user has a calibrated gentler question pitch rise (e.g. 1.12x–1.17x),
        // honor their personalized threshold conservatively.
        let personalQuestionThreshold = max(1.11, min(1.18, profile.questionPitchRiseRatio * 0.90))
        if base.terminalPitchRiseRatio >= personalQuestionThreshold && base.terminalPitchRiseRatio < 1.18 {
            let riseStrength = min(1.0, max(0.0, (base.terminalPitchRiseRatio - personalQuestionThreshold) / 0.20))
            let confidence = min(0.88, 0.58 + 0.28 * riseStrength)
            return ProsodyAnalysis(
                hint: .question,
                terminalPitchRiseRatio: base.terminalPitchRiseRatio,
                peakToMedianEnergyRatio: base.peakToMedianEnergyRatio,
                trailingDecayRatio: base.trailingDecayRatio,
                confidence: confidence
            )
        }
        return base
    }

    public static func analyze(samples16kHz: [Float], sampleRate: Double = 16_000) -> ProsodyAnalysis {
        guard sampleRate > 0, !samples16kHz.isEmpty else {
            return .neutral
        }

        let frameSize = max(1, Int((sampleRate * frameDurationSeconds).rounded()))
        let hopSize = max(1, Int((sampleRate * hopDurationSeconds).rounded()))
        guard samples16kHz.count >= frameSize else {
            return .neutral
        }

        // Compute short-time RMS energy (20 ms frames, 10 ms hop).
        var frameStarts: [Int] = []
        var frameRMSValues: [Double] = []
        let estimatedFrameCount = ((samples16kHz.count - frameSize) / hopSize) + 1
        frameStarts.reserveCapacity(estimatedFrameCount)
        frameRMSValues.reserveCapacity(estimatedFrameCount)

        var start = 0
        while start + frameSize <= samples16kHz.count {
            frameStarts.append(start)
            frameRMSValues.append(computeRMS(samples: samples16kHz, start: start, count: frameSize))
            start += hopSize
        }

        // Trim leading and trailing silence (frame RMS < 0.012).
        guard
            let firstActiveIndex = frameRMSValues.firstIndex(where: { $0 >= silenceRMSThreshold }),
            let lastActiveIndex = frameRMSValues.lastIndex(where: { $0 >= silenceRMSThreshold }),
            lastActiveIndex >= firstActiveIndex
        else {
            return .neutral
        }

        // Only analyze the trailing ~6 seconds of active speech for terminal punctuation
        // (avoids 100M+ scalar ops on long 30-60s utterances while keeping terminal intonation exact).
        let maxAnalyzedFrames = 600
        let startIndex = max(firstActiveIndex, lastActiveIndex - maxAnalyzedFrames + 1)
        let activeFrameRange = startIndex...lastActiveIndex
        let activeSpanSamples = (lastActiveIndex - startIndex) * hopSize + frameSize
        let activeDurationSeconds = Double(activeSpanSamples) / sampleRate
        guard activeDurationSeconds >= minimumVoicedDurationSeconds else {
            return .neutral
        }

        let pitchWindowSize = max(frameSize, Int((sampleRate * pitchWindowDurationSeconds).rounded()))
        let minLag = max(1, Int(floor(sampleRate / maxPitchHz)))
        let maxLag = max(minLag + 1, Int(ceil(sampleRate / minPitchHz)))

        var activeFrames: [FrameMetrics] = []
        activeFrames.reserveCapacity(activeFrameRange.count)

        for idx in activeFrameRange {
            let rms = frameRMSValues[idx]
            let frameStart = frameStarts[idx]
            if rms >= silenceRMSThreshold {
                let pitch = estimateF0Autocorrelation(
                    samples: samples16kHz,
                    frameCenter: frameStart + frameSize / 2,
                    windowSize: pitchWindowSize,
                    sampleRate: sampleRate,
                    minLag: minLag,
                    maxLag: maxLag
                )
                activeFrames.append(FrameMetrics(rms: rms, f0: pitch?.f0, voicingCorrelation: pitch?.correlation ?? 0.0))
            } else {
                activeFrames.append(FrameMetrics(rms: rms, f0: nil, voicingCorrelation: 0.0))
            }
        }

        let voicedFrames = activeFrames.filter { $0.f0 != nil }
        guard !voicedFrames.isEmpty else {
            return .neutral
        }

        let voicedDurationSeconds = Double((voicedFrames.count - 1) * hopSize + frameSize) / sampleRate
        guard voicedDurationSeconds >= minimumVoicedDurationSeconds, voicedFrames.count >= 8 else {
            return .neutral
        }

        let rawVoicedF0 = voicedFrames.compactMap(\.f0)
        let smoothedVoicedF0 = medianFilter3(rawVoicedF0)
        let voicedRMS = voicedFrames.map(\.rms)
        let activeRMS = activeFrames.map(\.rms)

        guard
            let medianVoicedRMS = median(voicedRMS),
            medianVoicedRMS > 0,
            let peakVoicedRMS = voicedRMS.max(),
            let medianVoicedF0 = median(smoothedVoicedF0),
            medianVoicedF0 > 0,
            let peakVoicedF0 = smoothedVoicedF0.max()
        else {
            return .neutral
        }

        let peakToMedianEnergyRatio = peakVoicedRMS / medianVoicedRMS
        let peakToMedianPitchRatio = peakVoicedF0 / medianVoicedF0

        // Compare median F0 in final 25% of voiced frames vs middle 50% of voiced frames.
        let n = smoothedVoicedF0.count
        let midStart = n / 4
        let midEnd = max(midStart + 1, (3 * n) / 4)
        let tailStart = min(n - 1, (3 * n) / 4)

        let middleF0 = median(Array(smoothedVoicedF0[midStart..<midEnd])) ?? medianVoicedF0
        let terminalF0 = median(Array(smoothedVoicedF0[tailStart..<n])) ?? medianVoicedF0
        let terminalPitchRiseRatio = middleF0 > 0 ? (terminalF0 / middleF0) : 1.0

        // Evaluate trailing energy decay across the final 30% of active frames.
        let referenceRMS = median(activeRMS) ?? medianVoicedRMS
        let decayAssessment = assessTrailingDecay(activeRMS: activeRMS, medianRMS: referenceRMS)
        let trailingDecayRatio = decayAssessment.ratio

        // Voicing quality factor for confidence calibration.
        let voicedCoverage = Double(voicedFrames.count) / Double(max(1, activeFrames.count))
        let meanCorrelation = voicedFrames.reduce(0.0) { $0 + $1.voicingCorrelation } / Double(voicedFrames.count)
        let voicingQuality = clamp01(meanCorrelation * 0.7 + voicedCoverage * 0.3)

        let isTrailingOff = decayAssessment.isSmoothDecay && trailingDecayRatio <= 0.35

        // 1. Exclamation: strong emphatic energy + pitch peak without trailing off.
        if peakToMedianEnergyRatio >= 2.1,
           peakToMedianPitchRatio >= 1.25,
           !isTrailingOff
        {
            let energyStrength = clamp01((peakToMedianEnergyRatio - 2.1) / 1.5)
            let pitchStrength = clamp01((peakToMedianPitchRatio - 1.25) / 0.35)
            let confidence = clamp01((0.62 + 0.33 * (0.6 * energyStrength + 0.4 * pitchStrength)) * (0.75 + 0.25 * voicingQuality))
            return ProsodyAnalysis(
                hint: .exclamation,
                terminalPitchRiseRatio: terminalPitchRiseRatio,
                peakToMedianEnergyRatio: peakToMedianEnergyRatio,
                trailingDecayRatio: trailingDecayRatio,
                confidence: confidence
            )
        }

        // 2. Question: clear rising intonation in the final 25% of voiced frames.
        if terminalPitchRiseRatio >= 1.18,
           voicedCoverage >= 0.35,
           meanCorrelation >= 0.50
        {
            let riseStrength = clamp01((terminalPitchRiseRatio - 1.18) / 0.25)
            let confidence = clamp01((0.60 + 0.35 * riseStrength) * (0.75 + 0.25 * voicingQuality))
            return ProsodyAnalysis(
                hint: .question,
                terminalPitchRiseRatio: terminalPitchRiseRatio,
                peakToMedianEnergyRatio: peakToMedianEnergyRatio,
                trailingDecayRatio: trailingDecayRatio,
                confidence: confidence
            )
        }

        // 3. Ellipsis: smooth trailing RMS decay with slow falling/flat F0 on >= 0.7s voiced speech.
        if isTrailingOff,
           terminalPitchRiseRatio <= 0.92,
           voicedDurationSeconds >= minimumEllipsisDurationSeconds
        {
            let decayStrength = clamp01((0.35 - trailingDecayRatio) / 0.25)
            let fallStrength = clamp01((0.92 - terminalPitchRiseRatio) / 0.15)
            let confidence = clamp01((0.60 + 0.35 * (0.6 * decayStrength + 0.4 * fallStrength)) * (0.75 + 0.25 * voicingQuality))
            return ProsodyAnalysis(
                hint: .ellipsis,
                terminalPitchRiseRatio: terminalPitchRiseRatio,
                peakToMedianEnergyRatio: peakToMedianEnergyRatio,
                trailingDecayRatio: trailingDecayRatio,
                confidence: confidence
            )
        }

        return ProsodyAnalysis(
            hint: .neutral,
            terminalPitchRiseRatio: terminalPitchRiseRatio,
            peakToMedianEnergyRatio: peakToMedianEnergyRatio,
            trailingDecayRatio: trailingDecayRatio,
            confidence: 0.0
        )
    }

    public static func apply(hint: ProsodyAnalysis, to text: String) -> String {
        guard hint.hint != .neutral, hint.confidence >= minimumApplicationConfidence else {
            return text
        }

        guard !isMultiLineNumberedList(text) else {
            return text
        }

        // Separate any trailing whitespace so edits target the true terminal character.
        var trailingWhitespaceStart = text.endIndex
        while trailingWhitespaceStart > text.startIndex {
            let prev = text.index(before: trailingWhitespaceStart)
            if text[prev].isWhitespace {
                trailingWhitespaceStart = prev
            } else {
                break
            }
        }

        let body = text[..<trailingWhitespaceStart]
        let trailingWhitespace = text[trailingWhitespaceStart...]

        guard !body.isEmpty, let lastChar = body.last else {
            return text
        }

        // Never corrupt existing ?, !, or ellipsis endings.
        if lastChar == "?" || lastChar == "!" || lastChar == "…" || body.hasSuffix("..") {
            return text
        }

        let wordCount = body.split(whereSeparator: \.isWhitespace).count

        switch hint.hint {
        case .neutral:
            return text

        case .question:
            if lastChar == "." {
                let prefix = body[..<body.index(before: body.endIndex)]
                return String(prefix) + "?" + String(trailingWhitespace)
            }
            if wordCount >= 2 && !isTerminalOrClausePunctuation(lastChar) {
                return String(body) + "?" + String(trailingWhitespace)
            }
            return text

        case .exclamation:
            guard lastChar == ".", wordCount <= maxExclamationWordCount else {
                return text
            }
            let prefix = body[..<body.index(before: body.endIndex)]
            return String(prefix) + "!" + String(trailingWhitespace)

        case .ellipsis:
            guard lastChar == "." else {
                return text
            }
            let prefix = body[..<body.index(before: body.endIndex)]
            return String(prefix) + "…" + String(trailingWhitespace)
        }
    }

    // MARK: - Signal Processing Helpers

    private static func computeRMS(samples: [Float], start: Int, count: Int) -> Double {
        var sumSquares = 0.0
        let end = start + count
        for idx in start..<end {
            let v = Double(samples[idx])
            sumSquares += v * v
        }
        return sqrt(sumSquares / Double(count))
    }

    private static func estimateF0Autocorrelation(
        samples: [Float],
        frameCenter: Int,
        windowSize: Int,
        sampleRate: Double,
        minLag: Int,
        maxLag: Int
    ) -> (f0: Double, correlation: Double)? {
        let halfWindow = windowSize / 2
        let clampedStart = max(0, min(samples.count - windowSize, frameCenter - halfWindow))
        let actualCount = min(windowSize, samples.count - clampedStart)
        let effectiveMaxLag = min(maxLag, actualCount - 3)
        guard effectiveMaxLag > minLag + 1 else {
            return nil
        }

        // Copy window with DC removal into Float32 for vectorized vDSP_dotpr autocorrelation.
        var window = [Float](repeating: 0.0, count: actualCount)
        samples.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            let slicePtr = base.advanced(by: clampedStart)
            var meanF: Float = 0
            vDSP_meanv(slicePtr, 1, &meanF, vDSP_Length(actualCount))
            var negMean = -meanF
            window.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                vDSP_vsadd(slicePtr, 1, &negMean, dstBase, 1, vDSP_Length(actualCount))
            }
        }

        // Compute normalized autocorrelation for [minLag - 1 ... effectiveMaxLag + 1].
        let lagStart = max(1, minLag - 1)
        let lagEnd = min(actualCount - 2, effectiveMaxLag + 1)
        guard lagEnd >= lagStart + 2 else {
            return nil
        }

        var correlations = [Double](repeating: 0.0, count: lagEnd - lagStart + 1)
        window.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for lag in lagStart...lagEnd {
                let overlap = vDSP_Length(actualCount - lag)
                var dot: Float = 0
                var energyA: Float = 0
                var energyB: Float = 0
                vDSP_dotpr(ptr, 1, ptr.advanced(by: lag), 1, &dot, overlap)
                vDSP_svesq(ptr, 1, &energyA, overlap)
                vDSP_svesq(ptr.advanced(by: lag), 1, &energyB, overlap)
                let denom = sqrt(Double(energyA) * Double(energyB))
                correlations[lag - lagStart] = denom > 1e-12 ? (Double(dot) / denom) : 0.0
            }
        }

        // Collect positive local maxima within [minLag ... effectiveMaxLag].
        var peaks: [(lag: Int, value: Double)] = []
        var globalMax = 0.0
        for lag in minLag...effectiveMaxLag {
            let idx = lag - lagStart
            guard idx > 0, idx + 1 < correlations.count else { continue }
            let val = correlations[idx]
            if val > 0, val >= correlations[idx - 1], val > correlations[idx + 1] {
                peaks.append((lag: lag, value: val))
                if val > globalMax {
                    globalMax = val
                }
            }
        }

        guard globalMax >= minimumAutocorrelationVoicing, !peaks.isEmpty else {
            return nil
        }

        // Choose the first strong peak (smallest lag = highest fundamental frequency)
        // to prevent subharmonic octave-halving errors.
        let threshold = globalMax * 0.90
        guard let selected = peaks.first(where: { $0.value >= threshold }) else {
            return nil
        }

        // Parabolic interpolation around the discrete peak lag.
        let idx = selected.lag - lagStart
        let left = correlations[idx - 1]
        let center = correlations[idx]
        let right = correlations[idx + 1]
        let denom = left - 2.0 * center + right
        let delta: Double
        if abs(denom) > 1e-12 {
            delta = max(-0.5, min(0.5, 0.5 * (left - right) / denom))
        } else {
            delta = 0.0
        }

        let refinedLag = Double(selected.lag) + delta
        guard refinedLag > 0 else { return nil }
        let f0 = sampleRate / refinedLag
        guard f0 >= minPitchHz, f0 <= maxPitchHz else {
            return nil
        }

        return (f0: f0, correlation: min(1.0, max(0.0, center)))
    }

    private static func assessTrailingDecay(activeRMS: [Double], medianRMS: Double) -> (ratio: Double, isSmoothDecay: Bool) {
        guard medianRMS > 0, activeRMS.count >= 10 else {
            return (ratio: 1.0, isSmoothDecay: false)
        }

        let tailCount = max(6, Int((Double(activeRMS.count) * 0.30).rounded()))
        let tailStart = max(0, activeRMS.count - tailCount)
        let tail = Array(activeRMS[tailStart...])

        let third = max(2, tail.count / 3)
        let earlyTail = Array(tail[0..<third])
        let midTail = Array(tail[third..<min(tail.count, third * 2)])
        let lateTail = Array(tail[max(0, tail.count - third)...])

        let earlyMed = median(earlyTail) ?? medianRMS
        let midMed = median(midTail) ?? earlyMed
        let lateMed = median(lateTail) ?? midMed

        let ratio = lateMed / medianRMS

        // Smooth decay: late tail does not rebound above earlier tail segments,
        // and no abrupt energy spike occurs mid-tail.
        let nonIncreasingTrend = lateMed <= earlyMed * 1.05 && lateMed <= midMed * 1.08
        let noMidTailSpike = midMed <= max(earlyMed, medianRMS) * 1.10
        return (ratio: ratio, isSmoothDecay: nonIncreasingTrend && noMidTailSpike)
    }

    private static func medianFilter3(_ values: [Double]) -> [Double] {
        guard values.count >= 3 else { return values }
        var result = values
        for i in 1..<(values.count - 1) {
            let a = values[i - 1]
            let b = values[i]
            let c = values[i + 1]
            result[i] = max(min(a, b), min(max(a, b), c))
        }
        return result
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return 0.5 * (sorted[mid - 1] + sorted[mid])
        }
        return sorted[mid]
    }

    private static func clamp01(_ value: Double) -> Double {
        max(0.0, min(1.0, value))
    }

    // MARK: - Text Safety Helpers

    private static func isTerminalOrClausePunctuation(_ character: Character) -> Bool {
        switch character {
        case ".", "?", "!", "…", ":", ";", ",", "-", "—":
            return true
        default:
            return false
        }
    }

    private static func isMultiLineNumberedList(_ text: String) -> Bool {
        guard text.contains("\n") else { return false }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count >= 2 else { return false }

        var numberedLineCount = 0
        for line in lines {
            let trimmed = line.drop(while: \.isWhitespace)
            var digitCount = 0
            var idx = trimmed.startIndex
            while idx < trimmed.endIndex, trimmed[idx].isASCII, trimmed[idx].isNumber {
                digitCount += 1
                idx = trimmed.index(after: idx)
            }
            if digitCount > 0, idx < trimmed.endIndex, trimmed[idx] == "." {
                let afterDot = trimmed.index(after: idx)
                if afterDot < trimmed.endIndex, trimmed[afterDot].isWhitespace {
                    numberedLineCount += 1
                }
            }
        }
        return numberedLineCount >= 2
    }
}
