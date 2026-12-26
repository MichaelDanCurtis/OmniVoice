import XCTest
@testable import OmniVoiceCore

final class CaptionOverlayLayoutTests: XCTestCase {
    func testLiveOverlayUsesCompactTeleprompterLayoutWithExpandedHeightCap() {
        XCTAssertEqual(CaptionOverlayLayout.captionMinWidth, 210)
        XCTAssertEqual(CaptionOverlayLayout.captionWidth, 500)
        XCTAssertEqual(CaptionOverlayLayout.captionMaxLineRatio, 3.6, accuracy: 0.001)
        XCTAssertEqual(CaptionOverlayLayout.captionMaxTextHeight, 68)
        XCTAssertLessThan(CaptionOverlayLayout.captionWidth, CaptionOverlayLayout.windowMaxWidth)
        XCTAssertGreaterThanOrEqual(CaptionOverlayLayout.haloBleedPaddingHorizontal, 40)
        XCTAssertGreaterThanOrEqual(CaptionOverlayLayout.haloBleedPaddingVertical, 24)
    }

    func testTranslationStatusIsRenderedAboveCaptionWhenPresent() {
        XCTAssertEqual(
            CaptionOverlayLayout.liveStackOrder,
            [.translationStatus, .captionText, .waveformMeter, .styleLabel]
        )
    }
}
