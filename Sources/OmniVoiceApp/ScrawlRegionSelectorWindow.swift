import AppKit
import CoreGraphics
import OmniVoiceCore
@preconcurrency import ScreenCaptureKit
import SwiftUI

struct ScrawlCaptureSelection: @unchecked Sendable {
    let mode: ScrawlCaptureMode
    let displayID: CGDirectDisplayID
    /// Capture frame in AppKit global screen coordinates (origin bottom-left of primary screen).
    let appKitFrame: CGRect
    /// Capture frame in CGDisplay/Quartz global coordinates (origin top-left of primary screen).
    let quartzFrame: CGRect
    let scale: CGFloat
    let windowID: CGWindowID?
    let appName: String?
    let bundleID: String?
    let windowTitle: String?
}

@MainActor
final class ScrawlRegionSelectorController {
    private var windows: [NSWindow] = []
    private var keyMonitor: Any?
    private var onComplete: ((ScrawlCaptureSelection?) -> Void)?

    func beginSelection(
        mode: ScrawlCaptureMode,
        completion: @escaping @MainActor (ScrawlCaptureSelection?) -> Void
    ) {
        cancel()
        self.onComplete = completion

        switch mode {
        case .screen:
            let selection = Self.selectionForScreenUnderCursor()
            self.onComplete = nil
            completion(selection)
        case .area:
            presentAreaSelector()
        case .window:
            Task { @MainActor in
                await self.presentWindowSelector()
            }
        }
    }

    func cancel() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
        if let callback = onComplete {
            onComplete = nil
            callback(nil)
        }
    }

    private func finish(with selection: ScrawlCaptureSelection?) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        for window in windows {
            window.orderOut(nil)
        }
        windows.removeAll()
        let callback = onComplete
        onComplete = nil
        callback?(selection)
    }

    static func selectionForScreenUnderCursor() -> ScrawlCaptureSelection? {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return nil }
        let displayID = screen.displayID
        let quartz = quartzRect(fromAppKitRect: screen.frame)
        let frontApp = NSWorkspace.shared.frontmostApplication
        return ScrawlCaptureSelection(
            mode: .screen,
            displayID: displayID,
            appKitFrame: screen.frame,
            quartzFrame: quartz,
            scale: screen.backingScaleFactor,
            windowID: nil,
            appName: frontApp?.localizedName,
            bundleID: frontApp?.bundleIdentifier,
            windowTitle: nil
        )
    }

    private func presentAreaSelector() {
        installEscapeMonitor()
        for screen in NSScreen.screens {
            let panel = SelectorOverlayPanel(contentRect: screen.frame)
            let canvas = AreaSelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            canvas.onCancel = { [weak self] in
                self?.finish(with: nil)
            }
            canvas.onSelectLocalRect = { [weak self] localRect in
                guard let self else { return }
                let globalAppKit = CGRect(
                    x: screen.frame.origin.x + localRect.origin.x,
                    y: screen.frame.origin.y + localRect.origin.y,
                    width: localRect.width,
                    height: localRect.height
                )
                guard globalAppKit.width >= 24, globalAppKit.height >= 24 else {
                    self.finish(with: nil)
                    return
                }
                let quartz = Self.quartzRect(fromAppKitRect: globalAppKit)
                let frontApp = NSWorkspace.shared.frontmostApplication
                let selection = ScrawlCaptureSelection(
                    mode: .area,
                    displayID: screen.displayID,
                    appKitFrame: globalAppKit,
                    quartzFrame: quartz,
                    scale: screen.backingScaleFactor,
                    windowID: nil,
                    appName: frontApp?.localizedName,
                    bundleID: frontApp?.bundleIdentifier,
                    windowTitle: "Selected Area"
                )
                self.finish(with: selection)
            }
            panel.contentView = canvas
            panel.makeKeyAndOrderFront(nil)
            windows.append(panel)
        }
        NSCursor.crosshair.push()
    }

    private func presentWindowSelector() async {
        let ownBundleID = Bundle.main.bundleIdentifier
        let candidates: [WindowCandidate]
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            candidates = content.windows.compactMap { win -> WindowCandidate? in
                guard win.isOnScreen,
                      win.frame.width >= 80,
                      win.frame.height >= 60,
                      win.owningApplication?.bundleIdentifier != ownBundleID else {
                    return nil
                }
                let appKit = Self.appKitRect(fromQuartzRect: win.frame)
                let center = CGPoint(x: appKit.midX, y: appKit.midY)
                let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main
                return WindowCandidate(
                    windowID: win.windowID,
                    appKitFrame: appKit,
                    quartzFrame: win.frame,
                    displayID: screen?.displayID ?? CGMainDisplayID(),
                    scale: screen?.backingScaleFactor ?? 2.0,
                    appName: win.owningApplication?.applicationName ?? "Window",
                    bundleID: win.owningApplication?.bundleIdentifier,
                    windowTitle: win.title
                )
            }
        } catch {
            finish(with: nil)
            return
        }

        guard !candidates.isEmpty else {
            finish(with: Self.selectionForScreenUnderCursor())
            return
        }

        installEscapeMonitor()
        for screen in NSScreen.screens {
            let panel = SelectorOverlayPanel(contentRect: screen.frame)
            let pickerView = WindowPickerOverlayView(
                frame: CGRect(origin: .zero, size: screen.frame.size),
                screenFrame: screen.frame,
                candidates: candidates
            )
            pickerView.onCancel = { [weak self] in
                self?.finish(with: nil)
            }
            pickerView.onSelect = { [weak self] candidate in
                let selection = ScrawlCaptureSelection(
                    mode: .window,
                    displayID: candidate.displayID,
                    appKitFrame: candidate.appKitFrame,
                    quartzFrame: candidate.quartzFrame,
                    scale: candidate.scale,
                    windowID: candidate.windowID,
                    appName: candidate.appName,
                    bundleID: candidate.bundleID,
                    windowTitle: candidate.windowTitle
                )
                self?.finish(with: selection)
            }
            panel.contentView = pickerView
            panel.makeKeyAndOrderFront(nil)
            windows.append(panel)
        }
    }

    private func installEscapeMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor in
                    self?.finish(with: nil)
                }
                return nil
            }
            return event
        }
    }

    static func quartzRect(fromAppKitRect rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        return CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }

    static func appKitRect(fromQuartzRect rect: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        return CGRect(
            x: rect.origin.x,
            y: primaryHeight - rect.origin.y - rect.height,
            width: rect.width,
            height: rect.height
        )
    }
}

private struct WindowCandidate {
    let windowID: CGWindowID
    let appKitFrame: CGRect
    let quartzFrame: CGRect
    let displayID: CGDirectDisplayID
    let scale: CGFloat
    let appName: String
    let bundleID: String?
    let windowTitle: String?
}

private final class SelectorOverlayPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
}

private final class AreaSelectionView: NSView {
    var onSelectLocalRect: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private var dragStart: CGPoint?
    private var dragCurrent: CGPoint?

    deinit {
        NSCursor.pop()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStart = pt
        dragCurrent = pt
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        dragCurrent = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let end = convert(event.locationInWindow, from: nil)
        defer { NSCursor.pop() }
        guard let start = dragStart else {
            onCancel?()
            return
        }
        let rect = CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
        onSelectLocalRect?(rect)
    }

    override func rightMouseDown(with event: NSEvent) {
        NSCursor.pop()
        onCancel?()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.28).setFill()
        bounds.fill()

        guard let start = dragStart, let current = dragCurrent else {
            drawHintBanner("Drag to select capture area · Esc to cancel")
            return
        }

        let rect = CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )

        // Cut out clear hole inside the selected area
        NSGraphicsContext.current?.compositingOperation = .copy
        NSColor.clear.setFill()
        rect.fill()
        NSGraphicsContext.current?.compositingOperation = .sourceOver

        // Crisp red Scrawl border
        let border = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        border.lineWidth = 2.0
        NSColor.systemRed.setStroke()
        border.stroke()

        // Size badge
        let label = "\(Int(rect.width)) × \(Int(rect.height))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let badgeRect = CGRect(
            x: min(bounds.maxX - textSize.width - 20, max(12, rect.minX)),
            y: max(12, rect.minY - textSize.height - 14),
            width: textSize.width + 16,
            height: textSize.height + 8
        )
        let pill = NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.78).setFill()
        pill.fill()
        (label as NSString).draw(
            at: CGPoint(x: badgeRect.minX + 8, y: badgeRect.minY + 4),
            withAttributes: attrs
        )
    }

    private func drawHintBanner(_ text: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let rect = CGRect(
            x: (bounds.width - size.width - 28) / 2,
            y: bounds.height - 76,
            width: size.width + 28,
            height: size.height + 16
        )
        let pill = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSColor.black.withAlphaComponent(0.74).setFill()
        pill.fill()
        (text as NSString).draw(
            at: CGPoint(x: rect.minX + 14, y: rect.minY + 8),
            withAttributes: attrs
        )
    }
}

private final class WindowPickerOverlayView: NSView {
    let screenFrame: CGRect
    let candidates: [WindowCandidate]
    var onSelect: ((WindowCandidate) -> Void)?
    var onCancel: (() -> Void)?

    private var hovered: WindowCandidate?

    init(frame: CGRect, screenFrame: CGRect, candidates: [WindowCandidate]) {
        self.screenFrame = screenFrame
        self.candidates = candidates
        super.init(frame: frame)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [.mouseMoved, .activeAlways, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
        )
    }

    override func mouseMoved(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let global = CGPoint(x: screenFrame.origin.x + local.x, y: screenFrame.origin.y + local.y)
        let match = candidates.first(where: { $0.appKitFrame.contains(global) })
        if match?.windowID != hovered?.windowID {
            hovered = match
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        if let hovered {
            onSelect?(hovered)
        } else {
            onCancel?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.22).setFill()
        bounds.fill()

        if let hovered {
            let localRect = CGRect(
                x: hovered.appKitFrame.origin.x - screenFrame.origin.x,
                y: hovered.appKitFrame.origin.y - screenFrame.origin.y,
                width: hovered.appKitFrame.width,
                height: hovered.appKitFrame.height
            )
            let highlight = NSBezierPath(roundedRect: localRect, xRadius: 10, yRadius: 10)
            NSColor.systemRed.withAlphaComponent(0.12).setFill()
            highlight.fill()
            highlight.lineWidth = 3.0
            NSColor.systemRed.setStroke()
            highlight.stroke()

            let title = [hovered.appName, hovered.windowTitle]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " — ")
            drawLabel(title.isEmpty ? "Click to capture window" : title, in: localRect)
        } else {
            drawLabel("Hover a window and click to Scrawl · Esc to cancel", in: bounds)
        }
    }

    private func drawLabel(_ text: String, in rect: CGRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pillRect = CGRect(
            x: max(16, min(bounds.maxX - size.width - 40, rect.midX - (size.width + 24) / 2)),
            y: max(16, min(bounds.maxY - 56, rect.midY - (size.height + 14) / 2)),
            width: size.width + 24,
            height: size.height + 14
        )
        let pill = NSBezierPath(roundedRect: pillRect, xRadius: 9, yRadius: 9)
        NSColor.black.withAlphaComponent(0.82).setFill()
        pill.fill()
        (text as NSString).draw(
            at: CGPoint(x: pillRect.minX + 12, y: pillRect.minY + 7),
            withAttributes: attrs
        )
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
    }
}
