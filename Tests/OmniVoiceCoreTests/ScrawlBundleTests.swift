import CoreGraphics
import Foundation
import XCTest
@testable import OmniVoiceCore

final class ScrawlBundleTests: XCTestCase {
    func testSummaryFormattingMatchesScrawlSpec() {
        let manifest = ScrawlManifest(
            version: 1,
            id: "scrawl-1795856731075-test",
            createdAtMs: 1_795_856_992_355,
            durationMs: 33_000,
            target: ScrawlTarget(mode: "window", app: "OmniCadence", windowTitle: "Settings"),
            transcript: ScrawlTranscript(source: "omnicadence-ane", model: "Parakeet TDT v3", text: "Fix this button."),
            events: [ScrawlEvent(kind: "click", t: 4_000, x: 0.51, y: 0.24, button: "left")],
            keyframes: [
                ScrawlKeyframe(
                    index: 1,
                    t: 4_000,
                    reason: "click",
                    file: "frames/frame-01.png",
                    event: "clicked (x 0.51, y 0.24)",
                    said: "Fix this button.",
                    cursor: [0.51, 0.24],
                    flagged: nil
                ),
                ScrawlKeyframe(
                    index: 2,
                    t: 10_000,
                    reason: "flag",
                    file: "frames/frame-02.png",
                    event: "flagged moment",
                    said: "Right here.",
                    cursor: nil,
                    flagged: true
                )
            ]
        )

        let summary = ScrawlSummaryFormatter.formatSummary(
            manifest: manifest,
            bundlePath: "/Volumes/Main External/captures/scrawl-1795856731075-test.scrawl"
        )

        XCTAssertTrue(summary.contains("[scrawl 0:33 · OmniCadence “Settings” · /Volumes/Main External/captures/scrawl-1795856731075-test.scrawl]"))
        XCTAssertTrue(summary.contains("Open contact-sheet.png and frames/ in that folder before changing anything"))
        XCTAssertTrue(summary.contains("- #1 (0:04) [clicked (x 0.51, y 0.24)] “Fix this button.”"))
        XCTAssertTrue(summary.contains("- #2 (0:10) ⚑ “Right here.”"))
    }

    func testTranscriptAlignmentAssignsSegmentsToNearestKeyframe() {
        let frames = [
            ScrawlKeyframe(index: 1, t: 2_000, reason: "start", file: "frames/frame-01.png"),
            ScrawlKeyframe(index: 2, t: 12_000, reason: "mark", file: "frames/frame-02.png")
        ]
        let segments = [
            ScrawlTranscriptSegment(t0: 500, t1: 3_500, text: "First screen issue."),
            ScrawlTranscriptSegment(t0: 10_500, t1: 14_000, text: "Second circled area.")
        ]

        let aligned = ScrawlSummaryFormatter.assignTranscript(
            segments: segments,
            fullText: "First screen issue. Second circled area.",
            to: frames
        )

        XCTAssertEqual(aligned[0].said, "First screen issue.")
        XCTAssertEqual(aligned[1].said, "Second circled area.")
    }

    func testWriteBundleAndListMemoriesRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("omnicadence-scrawl-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let baseImage = try makeTestImage(width: 320, height: 200)
        let stroke = ScrawlInkStroke(
            t0: 1000,
            t1: 1500,
            points: [
                ScrawlNormalizedPoint(x: 0.2, y: 0.3),
                ScrawlNormalizedPoint(x: 0.7, y: 0.6)
            ]
        )
        let rawFrames = [
            ScrawlRawKeyframe(
                index: 1,
                timestampMs: 1200,
                reason: "mark",
                eventDescription: "marked region x 0.20–0.70, y 0.30–0.60",
                cursorNorm: ScrawlNormalizedPoint(x: 0.5, y: 0.5),
                flagged: true,
                strokes: [stroke],
                baseImage: baseImage
            )
        ]

        let memory = try ScrawlBundleWriter.writeBundle(
            capturesDirectory: tempDir,
            bundleID: "scrawl-test-001",
            createdAt: Date(timeIntervalSince1970: 1_795_856_992),
            durationMs: 4_500,
            target: ScrawlTarget(mode: "area", app: "Safari", windowTitle: "Docs"),
            rawKeyframes: rawFrames,
            events: [ScrawlEvent(kind: "click", t: 1200, x: 0.5, y: 0.5, button: "left")],
            transcript: ScrawlTranscript(
                source: "omnicadence-ane",
                model: "Parakeet TDT v3",
                text: "Look at this red line.",
                segments: [ScrawlTranscriptSegment(t0: 800, t1: 2400, text: "Look at this red line.")]
            ),
            wavAudioData: PCM16WAVEncoder.encode(samples: Array(repeating: 0, count: 1600), sampleRate: 16_000)
        )

        XCTAssertEqual(memory.id, "scrawl-test-001")
        XCTAssertNotNil(memory.contactSheetURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: memory.bundleURL.appendingPathComponent("contact-sheet.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memory.bundleURL.appendingPathComponent("frames/frame-01.png").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memory.bundleURL.appendingPathComponent("scrawl.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memory.bundleURL.appendingPathComponent("summary.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: memory.bundleURL.appendingPathComponent("audio.wav").path))

        let listed = ScrawlBundleStore.listMemories(in: tempDir)
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].id, "scrawl-test-001")
        XCTAssertEqual(listed[0].appName, "Safari")
        XCTAssertEqual(listed[0].keyframeCount, 1)
        XCTAssertTrue(listed[0].summaryText.contains("Look at this red line."))
    }

    func testNextGenVoiceConfigurationDecodesAndEncodesScrawlFields() throws {
        var config = NextGenVoiceConfiguration(
            scrawlHotkey: HotkeyBinding(keyCode: 1, modifiers: 6_144),
            scrawlMouseEnabled: true,
            scrawlMouseButton: MouseButtonBinding(buttonNumber: 8),
            scrawlCapturesDirectory: "/tmp/my-scrawls",
            scrawlPasteAttachesContactSheet: false
        )

        config.scrawlMarkupModifier = .option
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(NextGenVoiceConfiguration.self, from: data)
        XCTAssertEqual(decoded.scrawlHotkey, HotkeyBinding(keyCode: 1, modifiers: 6_144))
        XCTAssertTrue(decoded.scrawlMouseEnabled)
        XCTAssertEqual(decoded.scrawlMouseButton.buttonNumber, 8)
        XCTAssertEqual(decoded.scrawlCapturesDirectory, "/tmp/my-scrawls")
        XCTAssertFalse(decoded.scrawlPasteAttachesContactSheet)
        XCTAssertEqual(decoded.scrawlMarkupModifier, .option)
        XCTAssertEqual(NextGenVoiceConfiguration.defaults.scrawlMarkupModifier, .shift)
    }

    private func makeTestImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(
            CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.setFillColor(CGColor(red: 0.15, green: 0.2, blue: 0.3, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(ctx.makeImage())
    }
}
