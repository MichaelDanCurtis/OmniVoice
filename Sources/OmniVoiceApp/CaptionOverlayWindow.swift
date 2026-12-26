import AppKit
import Observation
import OmniVoiceCore
import SwiftUI

@MainActor
@Observable
final class CaptionOverlayState {
    var text = ""
    var styleName = ""
    var translationStatus: String?
    var level: Float = 0
    var theme: OmniVoiceTheme = .defaultTheme
    var appearanceMode: AppAppearanceMode = .system
    var glassOpacity: Double = 0.05
    var showCaptionWords: Bool = true
    var sessionMinTextWidth: CGFloat = CaptionOverlayLayout.captionMinWidth
    var phase: CaptionOverlayPhase = .live
    var appearanceToken = 0
    var isVisible = false
}

@MainActor
final class CaptionOverlayWindow: NSObject, NSWindowDelegate {
    private enum DefaultsKey {
        static let originX = "CaptionOverlayWindow.originX"
        static let originY = "CaptionOverlayWindow.originY"
        static let centerX = "CaptionOverlayWindow.centerX"
        static let centerY = "CaptionOverlayWindow.centerY"
    }

    private struct Presentation {
        let text: String
        let styleName: String
        let translationStatus: String?
        let level: Float
        let theme: OmniVoiceTheme
        let appearanceMode: AppAppearanceMode
        let anchorFrame: CGRect?
    }

    private var window: NSPanel?
    private var hostingView: DraggableCaptionHostingView?
    private let state = CaptionOverlayState()
    private let cometTailOverlay = CometTailOverlayWindow()
    private var presentation: Presentation?
    private var commitHideTask: Task<Void, Never>?
    /// Fixed growth edge for the current dictation session (cleared on hide/commit).
    private var sessionAnchor: CaptionOverlayPlacement.SessionAnchor?
    /// High-water mark for window width during a live session so the HUD never shrinks back horizontally.
    private var sessionMaxWindowWidth: CGFloat = 0

    func show(
        text: String,
        styleName: String,
        translationStatus: String? = nil,
        level: Float = 0,
        theme: OmniVoiceTheme,
        appearanceMode: AppAppearanceMode,
        glassOpacity: Double = 0.05,
        showCaptionWords: Bool = true,
        anchorFrame: CGRect? = nil
    ) {
        commitHideTask?.cancel()
        commitHideTask = nil

        let wasLiveAndVisible = window?.isVisible == true && state.phase == .live
        presentation = Presentation(
            text: text,
            styleName: styleName,
            translationStatus: translationStatus,
            level: level,
            theme: theme,
            appearanceMode: appearanceMode,
            anchorFrame: anchorFrame
        )

        state.text = text
        state.styleName = styleName
        state.translationStatus = translationStatus
        state.level = level
        state.theme = theme
        state.appearanceMode = appearanceMode
        state.glassOpacity = glassOpacity
        state.showCaptionWords = showCaptionWords
        if !wasLiveAndVisible {
            state.sessionMinTextWidth = CaptionOverlayLayout.captionMinWidth
            sessionMaxWindowWidth = 0
            state.appearanceToken &+= 1
        }
        if showCaptionWords {
            let measured = Self.measuredSingleLineWidth(for: text.isEmpty ? "Listening..." : text)
            let clamped = min(max(measured, CaptionOverlayLayout.captionMinWidth), CaptionOverlayLayout.captionWidth)
            state.sessionMinTextWidth = max(state.sessionMinTextWidth, clamped)
        }
        state.phase = .live
        state.isVisible = true

        let hosting: DraggableCaptionHostingView
        if let existing = hostingView {
            hosting = existing
        } else {
            let created = DraggableCaptionHostingView(rootView: CaptionOverlayLiveHost(state: state))
            hostingView = created
            hosting = created
        }

        hosting.layoutSubtreeIfNeeded()
        var targetSize = hosting.fittingSize
        if wasLiveAndVisible, sessionMaxWindowWidth > 0 {
            targetSize.width = max(targetSize.width, sessionMaxWindowWidth)
        }
        sessionMaxWindowWidth = max(sessionMaxWindowWidth, targetSize.width)
        let screenFrame = NSScreen.main?.visibleFrame ?? .zero
        let origin: CGPoint
        if wasLiveAndVisible, let sessionAnchor {
            // Mid-session: grow/shrink from the pinned edge. Never re-center (which made the
            // caption walk down the screen as lines arrived) and never chase the moving caret.
            origin = sessionAnchor.origin(for: targetSize, screenFrame: screenFrame)
        } else {
            let currentCenter = savedCenter
            if let anchorFrame {
                origin = CaptionOverlayPlacement.caretAnchoredOrigin(
                    caretFrame: anchorFrame,
                    screenFrame: screenFrame,
                    overlaySize: targetSize
                )
            } else {
                origin = CaptionOverlayPlacement.resolvedOrigin(
                    savedCenter: currentCenter,
                    savedOrigin: savedOrigin,
                    screenFrame: screenFrame,
                    overlaySize: targetSize
                )
            }
            sessionAnchor = CaptionOverlayPlacement.SessionAnchor(
                frame: CGRect(origin: origin, size: targetSize),
                screenFrame: screenFrame,
                caretFrame: anchorFrame
            )
        }

        if window == nil {
            let created = NSPanel(
                contentRect: CGRect(origin: origin, size: targetSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.becomesKeyOnlyIfNeeded = true
            created.hidesOnDeactivate = false
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.level = .floating
            created.ignoresMouseEvents = false
            created.isMovableByWindowBackground = true
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            created.delegate = self
            created.contentView = hosting
            window = created
        }

        // Pin the floating panel's appearance so the glass material AND the SwiftUI
        // colorScheme environment match the resolved mode. Without this the borderless
        // panel's colorScheme resolved to dark under a light system -> white caption text
        // on the light background.
        window?.appearance = Self.resolvedAppearance(for: appearanceMode)
        window?.alphaValue = 1
        let targetFrame = CGRect(origin: origin, size: targetSize)
        if let currentFrame = window?.frame,
           abs(currentFrame.origin.x - targetFrame.origin.x) > 0.5
            || abs(currentFrame.origin.y - targetFrame.origin.y) > 0.5
            || abs(currentFrame.width - targetFrame.width) > 0.5
            || abs(currentFrame.height - targetFrame.height) > 0.5 {
            window?.setFrame(targetFrame, display: true)
        }
        window?.orderFrontRegardless()
    }

    private static func measuredSingleLineWidth(for text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 14, weight: .medium)
        let size = (text as NSString).size(withAttributes: [.font: font])
        return ceil(size.width) + 6
    }

    private static func resolvedAppearance(for mode: AppAppearanceMode) -> NSAppearance? {
        switch mode {
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        case .system: NSApp.effectiveAppearance
        }
    }

    func windowDidMove(_ notification: Notification) {
        guard let movedWindow = notification.object as? NSWindow else { return }
        // Only save real user drags; ignore programmatic resizes/animations so the resting
        // position never drifts session to session.
        guard NSEvent.pressedMouseButtons & 0x1 != 0 else { return }
        let screenFrame = movedWindow.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        sessionAnchor = CaptionOverlayPlacement.SessionAnchor(frame: movedWindow.frame, screenFrame: screenFrame)
        guard presentation?.anchorFrame == nil else { return }
        saveCenter(movedWindow.frame.center)
    }

    func updateGlassOpacity(_ opacity: Double) {
        state.glassOpacity = opacity
    }

    func updateShowCaptionWords(_ enabled: Bool) {
        state.showCaptionWords = enabled
    }

    /// Lightweight level-only update during active dictation (zero AppKit layout or WindowServer churn).
    func updateLevel(_ level: Float) {
        guard state.isVisible else { return }
        state.level = level
    }

    func hide() {
        commitHideTask?.cancel()
        commitHideTask = nil
        cometTailOverlay.hide()
        state.isVisible = false
        state.phase = .live
        state.sessionMinTextWidth = CaptionOverlayLayout.captionMinWidth
        sessionAnchor = nil
        sessionMaxWindowWidth = 0
        window?.orderOut(nil)
    }

    func commitAndHide(
        mode: CommitAnimationMode,
        targetPoint: CGPoint? = nil,
        sizeScale: Double = 0.85,
        speedMultiplier: Double = 1.4,
        committedText: String = ""
    ) {
        guard let window else { return }
        guard mode != .none else {
            hide()
            return
        }
        guard let presentation else {
            hide()
            return
        }

        commitHideTask?.cancel()
        commitHideTask = nil
        sessionAnchor = nil
        sessionMaxWindowWidth = 0
        state.sessionMinTextWidth = CaptionOverlayLayout.captionMinWidth

        let originalFrame = window.frame
        let destination = targetPoint ?? presentation.anchorFrame?.center ?? NSEvent.mouseLocation
        let clampedSpeed = min(max(speedMultiplier, 0.5), 2.5)
        let effectiveText = committedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? presentation.text
            : committedText

        // Launch the unclipped full-screen GPU Commit Trail (Comet Tail, Beam Snap, Glyph Stream,
        // or Magic Poof) directly to the text cursor, while the HUD swiftly fades/collapses out.
        cometTailOverlay.launch(
            mode: mode,
            from: originalFrame.center,
            to: destination,
            theme: presentation.theme,
            appearanceMode: presentation.appearanceMode,
            sizeScale: sizeScale,
            speedMultiplier: clampedSpeed,
            committedText: effectiveText
        )

        state.phase = .committing(mode)
        window.orderFrontRegardless()

        let hudExitFrame: CGRect
        if mode == .magicPoof {
            hudExitFrame = originalFrame
        } else {
            hudExitFrame = CGRect(
                x: originalFrame.midX - 18,
                y: originalFrame.midY - 18,
                width: 36,
                height: 36
            )
        }
        let hudDuration = max(0.08, 0.14 / clampedSpeed)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = hudDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0.0
            window.animator().setFrame(hudExitFrame, display: true)
        } completionHandler: { [weak self, weak window] in
            Task { @MainActor in
                guard let self, let window else { return }
                guard self.state.phase == .committing(mode) else { return }
                window.orderOut(nil)
                window.alphaValue = 1
                window.setFrame(originalFrame, display: false)
                self.state.isVisible = false
                self.state.phase = .live
                self.presentation = nil
            }
        }
    }

    private var savedOrigin: CGPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: DefaultsKey.originX) != nil,
              defaults.object(forKey: DefaultsKey.originY) != nil else {
            return nil
        }

        return CGPoint(
            x: defaults.double(forKey: DefaultsKey.originX),
            y: defaults.double(forKey: DefaultsKey.originY)
        )
    }

    private var savedCenter: CGPoint? {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: DefaultsKey.centerX) != nil,
              defaults.object(forKey: DefaultsKey.centerY) != nil else {
            return nil
        }

        return CGPoint(
            x: defaults.double(forKey: DefaultsKey.centerX),
            y: defaults.double(forKey: DefaultsKey.centerY)
        )
    }

    private func saveCenter(_ center: CGPoint) {
        let defaults = UserDefaults.standard
        defaults.set(center.x, forKey: DefaultsKey.centerX)
        defaults.set(center.y, forKey: DefaultsKey.centerY)
    }

    private func duration(for mode: CommitAnimationMode) -> TimeInterval {
        switch mode {
        case .magicPoof:
            0.58
        case .glyphStream:
            0.52
        case .beamSnap:
            0.42
        case .cometCollapse:
            0.58
        case .none:
            0
        }
    }
}

private extension CGRect {
    var center: CGPoint {
        CGPoint(x: midX, y: midY)
    }
}

private final class DraggableCaptionHostingView: NSHostingView<CaptionOverlayLiveHost> {
    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}
