import Foundation
import XCTest
@testable import OmniVoiceCore

final class MicVoiceProfileTests: XCTestCase {
    private let sampleRate: Double = 16_000

    private func sineWave(frequencyHz: Double, amplitude: Float, durationSeconds: Double) -> [Float] {
        let count = Int((durationSeconds * sampleRate).rounded())
        return (0..<count).map { i in
            let t = Double(i) / sampleRate
            let value = sin(2.0 * .pi * frequencyHz * t) + 0.35 * sin(2.0 * .pi * (frequencyHz * 2.0) * t)
            return amplitude * Float(value / 1.35)
        }
    }

    private func risingQuestionWave(startHz: Double, endHz: Double, amplitude: Float, durationSeconds: Double) -> [Float] {
        let count = Int((durationSeconds * sampleRate).rounded())
        var phase = 0.0
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let progress = Double(i) / Double(max(1, count - 1))
            let freq = progress < 0.65 ? startHz : startHz + (endHz - startHz) * ((progress - 0.65) / 0.35)
            phase += 2.0 * .pi * freq / sampleRate
            out[i] = amplitude * Float(sin(phase))
        }
        return out
    }

    func testStudioCleanMicProducesStudioGradeAndAccurateMetrics() {
        let silence = sineWave(frequencyHz: 60, amplitude: 0.002, durationSeconds: 2.0)
        let normal = sineWave(frequencyHz: 150, amplitude: 0.16, durationSeconds: 2.0)
        let question = risingQuestionWave(startHz: 150, endHz: 215, amplitude: 0.16, durationSeconds: 1.5)

        let profile = MicProfileAnalyzer.buildProfile(
            microphoneID: "usb-studio-1",
            microphoneName: "Shure MV7",
            silenceSamples16kHz: silence,
            normalSpeechSamples16kHz: normal,
            questionSamples16kHz: question
        )

        XCTAssertEqual(profile.id, "usb-studio-1")
        XCTAssertEqual(profile.microphoneName, "Shure MV7")
        XCTAssertEqual(profile.grade, .studio)
        XCTAssertGreaterThan(profile.snrDecibels, 24.0)
        XCTAssertEqual(profile.baselineF0Hz, 150.0, accuracy: 12.0)
        XCTAssertGreaterThan(profile.questionPitchRiseRatio, 1.15)
        XCTAssertEqual(profile.voiceprintEmbedding?.count, SpeakerVoiceprintExtractor.embeddingDimension)
        XCTAssertEqual(profile.recommendedGainBoost, 1.0, accuracy: 0.01)
    }

    func testClippingMicIsFlaggedWithGainWarning() {
        let silence = sineWave(frequencyHz: 60, amplitude: 0.003, durationSeconds: 1.5)
        let clipped = (0..<Int(1.5 * sampleRate)).map { i -> Float in
            let t = Double(i) / sampleRate
            return max(-1.0, min(1.0, Float(1.4 * sin(2.0 * .pi * 140.0 * t))))
        }

        let profile = MicProfileAnalyzer.buildProfile(
            microphoneID: "hot-mic",
            microphoneName: "Hot Gain Mic",
            silenceSamples16kHz: silence,
            normalSpeechSamples16kHz: clipped
        )

        XCTAssertEqual(profile.grade, .clipping)
        XCTAssertTrue(profile.guidanceSummary.lowercased().contains("clipping"))
    }

    func testQuietMicRecommendsPositiveGainBoost() {
        let silence = sineWave(frequencyHz: 60, amplitude: 0.001, durationSeconds: 1.5)
        let quiet = sineWave(frequencyHz: 165, amplitude: 0.018, durationSeconds: 1.5)

        let profile = MicProfileAnalyzer.buildProfile(
            microphoneID: "quiet-mic",
            microphoneName: "Far Mic",
            silenceSamples16kHz: silence,
            normalSpeechSamples16kHz: quiet
        )

        XCTAssertEqual(profile.grade, .tooQuiet)
        XCTAssertGreaterThan(profile.recommendedGainBoost, 1.2)
    }

    func testNoisyRoomRaisesVADThreshold() {
        let loudNoise = sineWave(frequencyHz: 120, amplitude: 0.045, durationSeconds: 1.5)
        let speech = sineWave(frequencyHz: 160, amplitude: 0.10, durationSeconds: 1.5)

        let profile = MicProfileAnalyzer.buildProfile(
            microphoneID: "cafe-mic",
            microphoneName: "Built-in Mic",
            silenceSamples16kHz: loudNoise,
            normalSpeechSamples16kHz: speech
        )

        XCTAssertEqual(profile.grade, .noisy)
        XCTAssertGreaterThanOrEqual(profile.recommendedVADTrigger, 0.025)
    }

    func testMicVoiceProfileRoundTripsThroughPreferencesStore() throws {
        let suiteName = "MicVoiceProfileTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let profile = MicVoiceProfile(
            id: "usb-mic-42",
            microphoneName: "Rode PodMic",
            ambientNoiseRMS: 0.003,
            normalSpeechRMS: 0.14,
            peakAmplitude: 0.52,
            snrDecibels: 33.4,
            baselineF0Hz: 132.0,
            questionPitchRiseRatio: 1.24,
            recommendedVADTrigger: 0.009,
            recommendedGainBoost: 1.0,
            grade: .studio,
            guidanceSummary: "Studio-clean signal",
            voiceprintEmbedding: [Float](repeating: 0.2, count: 24)
        )

        let store = PreferencesStore(userDefaults: defaults)
        var prefs = OmniVoicePreferences.defaults
        prefs.nextGenVoice.micVoiceProfiles = [profile]
        try store.save(prefs)

        let loaded = try store.load()
        XCTAssertEqual(loaded.nextGenVoice.profile(forMicrophoneID: "usb-mic-42"), profile)
    }
}
