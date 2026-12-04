import Foundation
import XCTest
@testable import OmniVoiceCore

final class SpeakerVoiceprintStoreTests: XCTestCase {
    private var tempDirectoryURL: URL!
    private var storeFileURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDirectoryURL = FileManager.default.temporaryDirectory
            .appending(path: "OmniVoiceSpeakerVoiceprintTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDirectoryURL, withIntermediateDirectories: true)
        storeFileURL = tempDirectoryURL.appending(path: "speaker-voiceprints.json", directoryHint: .notDirectory)
    }

    override func tearDownWithError() throws {
        if let tempDirectoryURL {
            try? FileManager.default.removeItem(at: tempDirectoryURL)
        }
        try super.tearDownWithError()
    }

    // MARK: - Synthetic Speech Signal Helpers

    private func synthesizeVoice(
        fundamentalHz: Double,
        harmonicWeights: [Double],
        durationSeconds: Double,
        sampleRate: Double = 16_000,
        amplitude: Double = 0.25,
        phaseOffset: Double = 0.0,
        leadingSilenceSeconds: Double = 0.0
    ) -> [Float] {
        let leadingCount = Int(round(leadingSilenceSeconds * sampleRate))
        let voicedCount = Int(round(durationSeconds * sampleRate))
        var samples = [Float](repeating: 0, count: leadingCount + voicedCount)

        let weightNorm = harmonicWeights.reduce(0) { $0 + abs($1) }
        let scale = weightNorm > 0 ? amplitude / weightNorm : amplitude

        var phase = 0.0
        for i in 0..<voicedCount {
            let t = Double(i) / sampleRate
            // Mild natural prosody pitch modulation (±2%) with proper phase accumulation
            let instFreq = fundamentalHz * (1.0 + 0.02 * sin(2.0 * Double.pi * 3.0 * t))
            phase += 2.0 * Double.pi * instFreq / sampleRate
            var sample = 0.0
            for (index, weight) in harmonicWeights.enumerated() {
                let harmonic = Double(index + 1)
                if instFreq * harmonic < sampleRate * 0.48 {
                    sample += weight * sin(phase * harmonic + phaseOffset * harmonic)
                }
            }
            samples[leadingCount + i] = Float(sample * scale)
        }
        return samples
    }

    // MARK: - Extractor Tests

    func testExtractorSeparatesDistinctSyntheticSpeakersAndMatchesSameSpeaker() throws {
        // Speaker A: lower-pitched voice (120 Hz fundamental + strong lower harmonics)
        let speakerAHarmonics: [Double] = [1.0, 0.9, 0.75, 0.55, 0.35, 0.20, 0.08]
        let speakerA1 = synthesizeVoice(
            fundamentalHz: 120.0,
            harmonicWeights: speakerAHarmonics,
            durationSeconds: 1.2,
            amplitude: 0.22,
            phaseOffset: 0.0
        )
        let speakerA2 = synthesizeVoice(
            fundamentalHz: 123.0,
            harmonicWeights: speakerAHarmonics,
            durationSeconds: 1.1,
            amplitude: 0.45,
            phaseOffset: 0.7,
            leadingSilenceSeconds: 0.15
        )

        // Speaker B: higher-pitched voice (230 Hz fundamental + bright higher harmonics)
        let speakerBHarmonics: [Double] = [0.45, 0.65, 0.85, 1.0, 0.95, 0.90, 0.80, 0.75, 0.65, 0.55, 0.45, 0.35, 0.25]
        let speakerB1 = synthesizeVoice(
            fundamentalHz: 230.0,
            harmonicWeights: speakerBHarmonics,
            durationSeconds: 1.2,
            amplitude: 0.28,
            phaseOffset: 0.2
        )

        let embA1 = try XCTUnwrap(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: speakerA1))
        let embA2 = try XCTUnwrap(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: speakerA2))
        let embB1 = try XCTUnwrap(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: speakerB1))

        XCTAssertEqual(embA1.count, SpeakerVoiceprintExtractor.embeddingDimension)
        XCTAssertEqual(embA2.count, SpeakerVoiceprintExtractor.embeddingDimension)
        XCTAssertEqual(embB1.count, SpeakerVoiceprintExtractor.embeddingDimension)

        // Verify L2 normalization
        let normA1 = sqrt(embA1.reduce(Float(0)) { $0 + $1 * $1 })
        let normB1 = sqrt(embB1.reduce(Float(0)) { $0 + $1 * $1 })
        XCTAssertEqual(normA1, 1.0, accuracy: 1e-4)
        XCTAssertEqual(normB1, 1.0, accuracy: 1e-4)

        let sameSpeakerSim = SpeakerVoiceprintExtractor.cosineSimilarity(embA1, embA2)
        let crossSpeakerSim = SpeakerVoiceprintExtractor.cosineSimilarity(embA1, embB1)

        XCTAssertGreaterThan(sameSpeakerSim, 0.90, "Same speaker similarity should exceed 0.90")
        XCTAssertLessThan(crossSpeakerSim, sameSpeakerSim - 0.15, "Cross-speaker similarity should be clearly lower")
        XCTAssertLessThan(crossSpeakerSim, 0.86, "Distinct speakers should fall below default match threshold")
    }

    func testExtractorReturnsNilForSilentAndTooShortAudio() {
        // Empty input
        XCTAssertNil(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: []))

        // Pure silence (1.5s)
        let silence = [Float](repeating: 0, count: 24_000)
        XCTAssertNil(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: silence))

        // Sub-threshold quiet tone (RMS well below 0.012)
        let quiet = synthesizeVoice(
            fundamentalHz: 140.0,
            harmonicWeights: [1.0, 0.5],
            durationSeconds: 1.5,
            amplitude: 0.005
        )
        XCTAssertNil(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: quiet))

        // Too-short voiced audio (< 0.6s)
        let tooShort = synthesizeVoice(
            fundamentalHz: 140.0,
            harmonicWeights: [1.0, 0.7, 0.4],
            durationSeconds: 0.35,
            amplitude: 0.3
        )
        XCTAssertNil(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: tooShort))

        // Long silence + too-short voiced audio (still < 0.6s of voiced frames)
        let mostlySilence = synthesizeVoice(
            fundamentalHz: 140.0,
            harmonicWeights: [1.0, 0.7, 0.4],
            durationSeconds: 0.35,
            amplitude: 0.3,
            leadingSilenceSeconds: 1.0
        )
        XCTAssertNil(SpeakerVoiceprintExtractor.extractEmbedding(from16kHzPCM: mostlySilence))
    }

    // MARK: - Store Tests

    func testStoreEnrollRunningAverageReEnrollAndPermissions() throws {
        let store = SpeakerVoiceprintStore(fileURL: storeFileURL)
        XCTAssertTrue(store.allVoiceprints().isEmpty)

        var vec1 = [Float](repeating: 0, count: 24)
        vec1[0] = 1.0
        let first = store.enroll(displayName: "Alice", embedding: vec1)
        XCTAssertEqual(first.displayName, "Alice")
        XCTAssertEqual(first.sampleCount, 1)
        XCTAssertEqual(store.allVoiceprints().count, 1)

        // Verify local file exists with strict 0600 POSIX permissions
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeFileURL.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: storeFileURL.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(permissions, 0o600)

        // Re-enroll case-insensitively with a second vector -> running average & L2 re-normalize
        var vec2 = [Float](repeating: 0, count: 24)
        vec2[1] = 1.0
        let updated = store.enroll(displayName: "alice", embedding: vec2)

        XCTAssertEqual(updated.id, first.id)
        XCTAssertEqual(updated.sampleCount, 2)
        XCTAssertEqual(store.allVoiceprints().count, 1)
        // Average of (1, 0, ...) and (0, 1, ...) is (0.5, 0.5, ...), L2-normalized -> (1/sqrt(2), 1/sqrt(2), ...)
        let expectedComponent = Float(1.0 / sqrt(2.0))
        XCTAssertEqual(updated.embedding[0], expectedComponent, accuracy: 1e-4)
        XCTAssertEqual(updated.embedding[1], expectedComponent, accuracy: 1e-4)
        let norm = sqrt(updated.embedding.reduce(Float(0)) { $0 + $1 * $1 })
        XCTAssertEqual(norm, 1.0, accuracy: 1e-4)
    }

    func testStoreMatchThresholdAndTopTwoAmbiguityGuard() throws {
        let store = SpeakerVoiceprintStore(fileURL: storeFileURL)

        let speakerA = try XCTUnwrap(
            SpeakerVoiceprintExtractor.extractEmbedding(
                from16kHzPCM: synthesizeVoice(
                    fundamentalHz: 118.0,
                    harmonicWeights: [1.0, 0.85, 0.7, 0.45, 0.25],
                    durationSeconds: 1.0
                )
            )
        )
        let speakerAQuery = try XCTUnwrap(
            SpeakerVoiceprintExtractor.extractEmbedding(
                from16kHzPCM: synthesizeVoice(
                    fundamentalHz: 121.0,
                    harmonicWeights: [1.0, 0.85, 0.7, 0.45, 0.25],
                    durationSeconds: 1.0,
                    amplitude: 0.35,
                    phaseOffset: 0.5
                )
            )
        )
        let speakerB = try XCTUnwrap(
            SpeakerVoiceprintExtractor.extractEmbedding(
                from16kHzPCM: synthesizeVoice(
                    fundamentalHz: 240.0,
                    harmonicWeights: [0.4, 0.7, 0.9, 1.0, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4],
                    durationSeconds: 1.0
                )
            )
        )

        let enrolledA = store.enroll(displayName: "Alex", embedding: speakerA)
        store.enroll(displayName: "Jordan", embedding: speakerB)

        // Confident match above default 0.86 threshold
        let match = try XCTUnwrap(store.match(embedding: speakerAQuery))
        XCTAssertEqual(match.voiceprintID, enrolledA.id)
        XCTAssertEqual(match.displayName, "Alex")
        XCTAssertGreaterThanOrEqual(match.similarity, 0.86)

        // Threshold enforcement: require unrealistically high similarity
        XCTAssertNil(store.match(embedding: speakerAQuery, minimumSimilarity: 0.99999))

        // Ambiguity guard: top-2 margin < 0.03 returns nil
        let ambiguousStore = SpeakerVoiceprintStore(
            fileURL: tempDirectoryURL.appending(path: "ambiguous.json", directoryHint: .notDirectory)
        )
        var emb1 = [Float](repeating: 0, count: 24)
        emb1[0] = 0.98
        emb1[1] = 0.20
        var emb2 = [Float](repeating: 0, count: 24)
        emb2[0] = 0.98
        emb2[1] = -0.20
        ambiguousStore.enroll(displayName: "TwinOne", embedding: emb1)
        ambiguousStore.enroll(displayName: "TwinTwo", embedding: emb2)

        var midpointQuery = [Float](repeating: 0, count: 24)
        midpointQuery[0] = 1.0
        midpointQuery[1] = 0.01 // Nearly equidistant (both ~0.98 similarity, margin < 0.03)
        XCTAssertNil(ambiguousStore.match(embedding: midpointQuery, minimumSimilarity: 0.86))

        // Clear margin (>= 0.03) still matches the closer speaker
        let clearMatch = try XCTUnwrap(ambiguousStore.match(embedding: emb1, minimumSimilarity: 0.86))
        XCTAssertEqual(clearMatch.displayName, "TwinOne")
    }

    func testStorePersistenceReloadSingleDeleteAndDeleteAll() {
        let store = SpeakerVoiceprintStore(fileURL: storeFileURL)

        var vecA = [Float](repeating: 0, count: 24)
        vecA[0] = 1.0
        var vecB = [Float](repeating: 0, count: 24)
        vecB[5] = 1.0

        let alice = store.enroll(displayName: "Alice", embedding: vecA)
        let bob = store.enroll(displayName: "Bob", embedding: vecB)

        // Reload from disk in a fresh store instance
        let reloaded = SpeakerVoiceprintStore(fileURL: storeFileURL)
        XCTAssertEqual(reloaded.allVoiceprints(), [alice, bob])
        XCTAssertEqual(reloaded.match(embedding: vecB)?.voiceprintID, bob.id)

        // Single speaker deletion persists to disk
        reloaded.delete(id: alice.id)
        XCTAssertEqual(reloaded.allVoiceprints().map(\.id), [bob.id])

        let afterSingleDelete = SpeakerVoiceprintStore(fileURL: storeFileURL)
        XCTAssertEqual(afterSingleDelete.allVoiceprints().map(\.id), [bob.id])

        // 1-click deleteAll wipes memory and deletes the file on disk
        afterSingleDelete.deleteAll()
        XCTAssertTrue(afterSingleDelete.allVoiceprints().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storeFileURL.path))

        let afterDeleteAllReload = SpeakerVoiceprintStore(fileURL: storeFileURL)
        XCTAssertTrue(afterDeleteAllReload.allVoiceprints().isEmpty)
    }
}
