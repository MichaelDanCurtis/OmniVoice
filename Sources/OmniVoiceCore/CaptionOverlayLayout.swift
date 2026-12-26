import CoreGraphics

public enum CaptionOverlayLayout {
    public enum LiveElement: Equatable, Sendable {
        case translationStatus
        case captionText
        case waveformMeter
        case styleLabel
    }

    public static let windowMinWidth: CGFloat = 280
    public static let windowMaxWidth: CGFloat = 640
    public static let captionMinWidth: CGFloat = 210
    public static let captionWidth: CGFloat = 500
    /// Teleprompter cap: starts at 1 clean line and grows smoothly up to ~3.6 lines (68 pt,
    /// ~+135% over the compact 1.5-line cap), then older words roll off the top under a soft
    /// fade while the newest words stay pinned at the bottom.
    public static let captionLineHeight: CGFloat = 19
    public static let captionMaxLineRatio: CGFloat = 3.6
    public static var captionMaxTextHeight: CGFloat {
        (captionLineHeight * captionMaxLineRatio).rounded()
    }
    /// Height of the soft teleprompter fade applied along the top edge once text overflows.
    public static let captionTopFadeHeight: CGFloat = 18
    public static let haloBleedPaddingHorizontal: CGFloat = 44
    public static let haloBleedPaddingVertical: CGFloat = 28

    public static let liveStackOrder: [LiveElement] = [
        .translationStatus,
        .captionText,
        .waveformMeter,
        .styleLabel,
    ]
}
