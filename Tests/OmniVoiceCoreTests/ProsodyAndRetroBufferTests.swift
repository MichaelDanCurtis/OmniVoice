import Foundation
import XCTest
@testable import OmniVoiceCore

final class ProsodyAndRetroBufferTests: XCTestCase {
    // MARK: - ProsodyAnalyzer Tests

    func testRisingPitchClassifiesAsQuestionAndUpgradesText() {
        let samples = synthesizeSignal(duration: 1.0, sampleRate: 16_000) { t in
            // Steady 150 Hz through the body, rising smoothly to 220 Hz in the terminal segment.
            let freq: Double
            if t < 0.70 {
                freq = 150.0
            } else {
                let progress = (t - 0.70) / 0.30
                freq = 150.0 + (220.0 - 150.0) * progress
            }
            return (frequency: freq, amplitude: 0.25)
        }

        let analysis = ProsodyAnalyzer.analyze(samples16kHz: samples, sampleRate: 16_000)

        XCTAssertEqual(analysis.hint, .question)
        XCTAssertGreaterThanOrEqual(analysis.terminalPitchRiseRatio, 1.18)
        XCTAssertGreaterThanOrEqual(analysis.confidence, 0.55)
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "You're coming."), "You're coming?")
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "You're coming"), "You're coming?")
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "Are you coming?"), "Are you coming?")
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "Watch out!"), "Watch out!")
    }

    func testEmphaticPeakClassifiesAsExclamationAndUpgradesText() {
        let samples = synthesizeSignal(duration: 1.0, sampleRate: 16_000) { t in
            // Emphatic energy + pitch burst in the middle of the utterance without trailing off.
            if t >= 0.30 && t <= 0.48 {
                return (frequency: 220.0, amplitude: 0.42)
            }
            return (frequency: 150.0, amplitude: 0.12)
        }

        let analysis = ProsodyAnalyzer.analyze(samples16kHz: samples, sampleRate: 16_000)

        XCTAssertEqual(analysis.hint, .exclamation)
        XCTAssertGreaterThanOrEqual(analysis.peakToMedianEnergyRatio, 2.1)
        XCTAssertGreaterThanOrEqual(analysis.confidence, 0.55)
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "That worked."), "That worked!")
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "Did that work?"), "Did that work?")

        let longSentence = "One two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen."
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: longSentence), longSentence)
    }

    func testTrailingDecayClassifiesAsEllipsisAndUpgradesText() {
        let samples = synthesizeSignal(duration: 1.0, sampleRate: 16_000) { t in
            // Steady body for 70%, then smooth energy decay + gentle falling pitch across final 30%.
            if t < 0.70 {
                return (frequency: 160.0, amplitude: 0.30)
            }
            let progress = (t - 0.70) / 0.30
            let amp = 0.30 - (0.27 * progress) // decays smoothly to 0.03 (still above 0.012 RMS gate)
            let freq = 160.0 - (30.0 * progress) // falls smoothly to 130 Hz
            return (frequency: freq, amplitude: amp)
        }

        let analysis = ProsodyAnalyzer.analyze(samples16kHz: samples, sampleRate: 16_000)

        XCTAssertEqual(analysis.hint, .ellipsis)
        XCTAssertLessThanOrEqual(analysis.trailingDecayRatio, 0.35)
        XCTAssertLessThanOrEqual(analysis.terminalPitchRiseRatio, 0.92)
        XCTAssertGreaterThanOrEqual(analysis.confidence, 0.55)
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "I guess so."), "I guess so…")
    }

    func testFlatPitchAndEnergyClassifiesAsNeutralAndLeavesTextUnchanged() {
        let samples = synthesizeSignal(duration: 1.0, sampleRate: 16_000) { _ in
            (frequency: 160.0, amplitude: 0.25)
        }

        let analysis = ProsodyAnalyzer.analyze(samples16kHz: samples, sampleRate: 16_000)

        XCTAssertEqual(analysis.hint, .neutral)
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: analysis, to: "This is steady."), "This is steady.")
    }

    func testApplyPreservesMultiLineNumberedListsAndRespectsConfidenceThreshold() {
        let list = """
        Here is the plan.
        1. Check the logs.
        2. Restart the service.
        """
        let highConfidenceQuestion = ProsodyAnalysis(
            hint: .question,
            terminalPitchRiseRatio: 1.35,
            peakToMedianEnergyRatio: 1.1,
            trailingDecayRatio: 0.95,
            confidence: 0.90
        )
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: highConfidenceQuestion, to: list), list)

        let lowConfidenceQuestion = ProsodyAnalysis(
            hint: .question,
            terminalPitchRiseRatio: 1.18,
            peakToMedianEnergyRatio: 1.0,
            trailingDecayRatio: 1.0,
            confidence: 0.40
        )
        XCTAssertEqual(ProsodyAnalyzer.apply(hint: lowConfidenceQuestion, to: "You're coming."), "You're coming.")

        let shortClip = synthesizeSignal(duration: 0.15, sampleRate: 16_000) { _ in
            (frequency: 180.0, amplitude: 0.25)
        }
        XCTAssertEqual(ProsodyAnalyzer.analyze(samples16kHz: shortClip).hint, .neutral)
    }

    // MARK: - RetroAudioRingBuffer Tests

    func testRingBufferWrapAroundOrderingAndLastSecondsSnapshot() {
        let sampleRate = 16_000
        let buffer = RetroAudioRingBuffer(capacitySeconds: 15.0, sampleRate: sampleRate)

        // Write 20 seconds (320,000 samples) in 0.5s chunks so the ring wraps past 15s capacity.
        let totalSamples = 20 * sampleRate
        let chunkSize = sampleRate / 2
        for start in stride(from: 0, to: totalSamples, by: chunkSize) {
            let end = min(totalSamples, start + chunkSize)
            let chunk = (start..<end).map { Float($0) }
            buffer.append(samples16kHz: chunk)
        }

        XCTAssertEqual(buffer.bufferedDurationSeconds, 15.0, accuracy: 0.0001)

        let all = buffer.snapshotSamples()
        XCTAssertEqual(all.count, 15 * sampleRate)
        XCTAssertEqual(all.first, Float(5 * sampleRate))
        XCTAssertEqual(all.last, Float(totalSamples - 1))
        // Spot-check chronological ordering across the wrap boundary.
        XCTAssertEqual(all[10 * sampleRate], Float(15 * sampleRate))
        XCTAssertEqual(all[10 * sampleRate - 1], Float(15 * sampleRate - 1))

        let lastFive = buffer.snapshotSamples(lastSeconds: 5.0)
        XCTAssertEqual(lastFive.count, 5 * sampleRate)
        XCTAssertEqual(lastFive.first, Float(15 * sampleRate))
        XCTAssertEqual(lastFive.last, Float(totalSamples - 1))
    }

    func testRingBufferPauseClearAndWAVExport() {
        let buffer = RetroAudioRingBuffer(capacitySeconds: 15.0, sampleRate: 16_000)

        let initialChunk = [Float](repeating: 0.5, count: 16_000)
        buffer.append(samples16kHz: initialChunk)
        XCTAssertEqual(buffer.bufferedDurationSeconds, 1.0, accuracy: 0.0001)

        // While paused, append is a no-op.
        buffer.isPaused = true
        XCTAssertTrue(buffer.isPaused)
        buffer.append(samples16kHz: [Float](repeating: -0.5, count: 16_000))
        XCTAssertEqual(buffer.bufferedDurationSeconds, 1.0, accuracy: 0.0001)
        XCTAssertEqual(buffer.snapshotSamples(), initialChunk)

        // Resuming allows new samples.
        buffer.isPaused = false
        buffer.append(samples16kHz: [Float](repeating: 0.25, count: 8_000))
        XCTAssertEqual(buffer.bufferedDurationSeconds, 1.5, accuracy: 0.0001)

        // WAV snapshot has valid RIFF/WAVE header and matching payload size.
        let wav = buffer.snapshotWAVData(lastSeconds: 1.0)
        XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(String(decoding: wav[8..<12], as: UTF8.self), "WAVE")
        XCTAssertEqual(String(decoding: wav[12..<16], as: UTF8.self), "fmt ")
        XCTAssertEqual(readUInt16(wav, offset: 20), 1) // PCM
        XCTAssertEqual(readUInt16(wav, offset: 22), 1) // Mono
        XCTAssertEqual(readUInt32(wav, offset: 24), 16_000) // 16 kHz
        XCTAssertEqual(readUInt16(wav, offset: 34), 16) // 16-bit
        XCTAssertEqual(String(decoding: wav[36..<40], as: UTF8.self), "data")
        XCTAssertEqual(readUInt32(wav, offset: 40), UInt32(16_000 * 2))
        XCTAssertEqual(wav.count, 44 + 16_000 * 2)

        // Clear immediately empties the buffer.
        buffer.clear()
        XCTAssertEqual(buffer.bufferedDurationSeconds, 0.0, accuracy: 0.0001)
        XCTAssertTrue(buffer.snapshotSamples().isEmpty)
    }

    // MARK: - Helpers

    private func synthesizeSignal(
        duration: Double,
        sampleRate: Double,
        envelope: (_ timeSeconds: Double) -> (frequency: Double, amplitude: Double)
    ) -> [Float] {
        let count = Int((duration * sampleRate).rounded())
        var samples = [Float](repeating: 0, count: count)
        var phase = 0.0
        for i in 0..<count {
            let t = Double(i) / sampleRate
            let params = envelope(t)
            phase += (2.0 * .pi * params.frequency) / sampleRate
            samples[i] = Float(sin(phase) * params.amplitude)
        }
        return samples
    }

    private func readUInt16(_ data: Data, offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private func readUInt32(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
