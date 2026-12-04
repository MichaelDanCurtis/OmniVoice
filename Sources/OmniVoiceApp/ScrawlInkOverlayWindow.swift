import AppKit
import OmniVoiceCore
import SwiftUI

/// Transparent borderless overlay covering the active Scrawl capture region for red-ink drawing
/// and click-ripple feedback, paired with a compact floating recording toolbar pill.
@MainActor
final class ScrawlInkOverlayController {
    private var canvasPanel: NSPanel?
    private var canvasView: ScrawlInkCanvasView?
    private var toolbarPanel: NSPanel?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?

    var onStrokeCompleted: ((ScrawlInkStroke) -> Void)?
    var onToggleDrawMode: ((Bool) -> Void)?
    var onModifierDrawChanged: ((Bool) -> Void)?
    var onFlagKeyframe: (() -> Void)?
    var onClearInk: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private var manualDrawMode = false
    private var modifierHeldDrawMode = false
    private var activeMarkupModifier: ScrawlMarkupModifier = .shift
    private var sessionStartTime: Date = Date()

    func show(
        for selection: ScrawlCaptureSelection,
        service: ScrawlCaptureService,
        markupModifier: ScrawlMarkupModifier = .shift
    ) {
        close()
        sessionStartTime = Date()
        manualDrawMode = false
        modifierHeldDrawMode = false
        activeMarkupModifier = markupModifier

        // 1. Transparent red-ink canvas covering the capture frame
        let panel = NSPanel(
            contentRect: selection.appKitFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let canvas = ScrawlInkCanvasView(frame: CGRect(origin: .zero, size: selection.appKitFrame.size))
        canvas.sessionStartProvider = { [weak self] in self?.sessionStartTime ?? Date() }
        canvas.onStrokeFinished = { [weak self] stroke in
            self?.onStrokeCompleted?(stroke)
        }
        panel.contentView = canvas
        panel.orderFrontRegardless()
        self.canvasPanel = panel
        self.canvasView = canvas

        // 2. Compact floating Liquid Glass recording pill positioned neatly at top-center of capture frame
        let pillWidth: CGFloat = 430
        let pillHeight: CGFloat = 46
        let screenVisible = NSScreen.screens.first(where: { $0.frame.intersects(selection.appKitFrame) })?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? selection.appKitFrame
        let desiredX = selection.appKitFrame.midX - pillWidth / 2
        let clampedX = min(max(screenVisible.minX + 12, desiredX), screenVisible.maxX - pillWidth - 12)
        let aboveY = selection.appKitFrame.maxY + 10
        let insideTopY = selection.appKitFrame.maxY - pillHeight - 12
        let desiredY = (aboveY + pillHeight <= screenVisible.maxY) ? aboveY : max(screenVisible.minY + 12, insideTopY)

        let pillPanel = NSPanel(
            contentRect: CGRect(x: clampedX, y: desiredY, width: pillWidth, height: pillHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        pillPanel.level = .statusBar
        pillPanel.backgroundColor = .clear
        pillPanel.isOpaque = false
        pillPanel.hasShadow = true
        pillPanel.isMovableByWindowBackground = true
        pillPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let rootView = ScrawlRecordingPillView(
            service: service,
            onToggleDraw: { [weak self] enabled in
                self?.setDrawMode(enabled)
                self?.onToggleDrawMode?(enabled)
            },
            onFlag: { [weak self] in self?.onFlagKeyframe?() },
            onClear: { [weak self] in
                self?.clearInk()
                self?.onClearInk?()
            },
            onCancel: { [weak self] in self?.onCancel?() },
            onDone: { [weak self] in self?.onStop?() }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = CGRect(x: 0, y: 0, width: pillWidth, height: pillHeight)
        pillPanel.contentView = hosting
        pillPanel.orderFrontRegardless()
        self.toolbarPanel = pillPanel

        // Hold configured markup modifier (Shift ⇧ by default) at any time while recording to draw red ink!
        if let targetFlag = Self.modifierFlag(for: markupModifier) {
            let handleFlags: @MainActor (NSEvent.ModifierFlags) -> Void = { [weak self] flags in
                guard let self else { return }
                let held = flags.contains(targetFlag)
                if self.modifierHeldDrawMode != held {
                    self.modifierHeldDrawMode = held
                    self.onModifierDrawChanged?(held)
                    self.applyMouseInterception()
                }
            }
            globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
                let flags = event.modifierFlags
                Task { @MainActor in
                    handleFlags(flags)
                }
            }
            localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                let flags = event.modifierFlags
                MainActor.assumeIsolated {
                    handleFlags(flags)
                }
                return event
            }
        }
    }

    private static func modifierFlag(for modifier: ScrawlMarkupModifier) -> NSEvent.ModifierFlags? {
        switch modifier {
        case .shift: .shift
        case .option: .option
        case .control: .control
        case .command: .command
        case .none: nil
        }
    }

    func setDrawMode(_ enabled: Bool) {
        manualDrawMode = enabled
        applyMouseInterception()
    }

    func flashClickRipple(normalizedPoint: ScrawlNormalizedPoint) {
        canvasView?.addRipple(at: normalizedPoint)
    }

    func clearInk() {
        canvasView?.clearStrokes()
    }

    func currentStrokes() -> [ScrawlInkStroke] {
        canvasView?.strokes ?? []
    }

    func close() {
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        modifierHeldDrawMode = false
        onModifierDrawChanged?(false)
        canvasPanel?.orderOut(nil)
        canvasPanel = nil
        canvasView = nil
        toolbarPanel?.orderOut(nil)
        toolbarPanel = nil
    }

    private func applyMouseInterception() {
        let shouldIntercept = manualDrawMode || modifierHeldDrawMode
        canvasPanel?.ignoresMouseEvents = !shouldIntercept
        canvasView?.isDrawingActive = shouldIntercept
    }
}

private final class ScrawlInkCanvasView: NSView {
    var sessionStartProvider: (() -> Date)?
    var onStrokeFinished: ((ScrawlInkStroke) -> Void)?
    var strokes: [ScrawlInkStroke] = []
    var isDrawingActive = false {
        didSet { needsDisplay = true }
    }

    private var activePoints: [ScrawlNormalizedPoint] = []
    private var activeStrokeStartMs: Int = 0
    private var ripples: [(point: ScrawlNormalizedPoint, createdAt: Date)] = []
    private var rippleTimer: Timer?

    func addRipple(at point: ScrawlNormalizedPoint) {
        ripples.append((point, Date()))
        needsDisplay = true
        if rippleTimer == nil {
            rippleTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.tickRipples()
                }
            }
        }
    }

    func clearStrokes() {
        strokes.removeAll()
        activePoints.removeAll()
        needsDisplay = true
    }

    private func tickRipples() {
        let now = Date()
        ripples.removeAll { now.timeIntervalSince($0.createdAt) > 0.45 }
        needsDisplay = true
        if ripples.isEmpty {
            rippleTimer?.invalidate()
            rippleTimer = nil
        }
    }

    override func mouseDown(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let norm = normalizedPoint(from: local)
        activeStrokeStartMs = elapsedMs()
        activePoints = [norm]
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let local = convert(event.locationInWindow, from: nil)
        let norm = normalizedPoint(from: local)
        if let last = activePoints.last {
            let dx = norm.x - last.x
            let dy = norm.y - last.y
            if dx * dx + dy * dy < 0.000004 { return }
        }
        activePoints.append(norm)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard activePoints.count >= 2 else {
            activePoints.removeAll()
            needsDisplay = true
            return
        }
        let stroke = ScrawlInkStroke(
            t0: activeStrokeStartMs,
            t1: elapsedMs(),
            points: activePoints,
            isLaser: false
        )
        strokes.append(stroke)
        activePoints.removeAll()
        needsDisplay = true
        onStrokeFinished?(stroke)
    }

    override func draw(_ dirtyRect: NSRect) {
        // Subtle dashed capture frame border
        let border = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        border.lineWidth = isDrawingActive ? 2.5 : 1.5
        let pattern: [CGFloat] = isDrawingActive ? [] : [6, 4]
        border.setLineDash(pattern, count: pattern.count, phase: 0)
        NSColor.systemRed.withAlphaComponent(isDrawingActive ? 0.9 : 0.65).setStroke()
        border.stroke()

        // Existing strokes
        for stroke in strokes {
            drawStroke(points: stroke.points)
        }
        if activePoints.count >= 2 {
            drawStroke(points: activePoints)
        }

        // Animated click ripples
        let now = Date()
        for ripple in ripples {
            let progress = CGFloat(min(1.0, max(0.0, now.timeIntervalSince(ripple.createdAt) / 0.45)))
            let cx = CGFloat(ripple.point.x) * bounds.width
            let cy = (1.0 - CGFloat(ripple.point.y)) * bounds.height
            let radius = 8 + progress * 24
            let alpha = (1.0 - progress) * 0.9
            let oval = NSBezierPath(
                ovalIn: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2)
            )
            oval.lineWidth = 2.5
            NSColor.systemRed.withAlphaComponent(alpha).setStroke()
            oval.stroke()
        }
    }

    private func drawStroke(points: [ScrawlNormalizedPoint]) {
        guard points.count >= 2 else { return }
        let path = NSBezierPath()
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let first = points[0]
        path.move(to: CGPoint(x: CGFloat(first.x) * bounds.width, y: (1.0 - CGFloat(first.y)) * bounds.height))
        for pt in points.dropFirst() {
            path.line(to: CGPoint(x: CGFloat(pt.x) * bounds.width, y: (1.0 - CGFloat(pt.y)) * bounds.height))
        }
        path.lineWidth = 5.5
        NSColor.black.withAlphaComponent(0.32).setStroke()
        path.stroke()

        path.lineWidth = 3.5
        NSColor.systemRed.withAlphaComponent(0.95).setStroke()
        path.stroke()
    }

    private func normalizedPoint(from local: CGPoint) -> ScrawlNormalizedPoint {
        let w = max(bounds.width, 1)
        let h = max(bounds.height, 1)
        return ScrawlNormalizedPoint(
            x: Double(local.x / w),
            y: Double(1.0 - (local.y / h))
        )
    }

    private func elapsedMs() -> Int {
        let start = sessionStartProvider?() ?? Date()
        return max(0, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))
    }
}

private struct ScrawlRecordingPillView: View {
    @ObservedObject var service: ScrawlCaptureService
    let onToggleDraw: (Bool) -> Void
    let onFlag: () -> Void
    let onClear: () -> Void
    let onCancel: () -> Void
    let onDone: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Recording dot + timer
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text(ScrawlSummaryFormatter.formatTimestamp(ms: Int(service.elapsedSeconds * 1000)))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                Text("#\(service.keyframeCount)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.14), in: Capsule())
            }

            Divider().frame(height: 18).overlay(Color.white.opacity(0.2))

            // Click vs Red-Ink Draw toggle (also highlights live when the markup modifier is held)
            let isDrawingNow = service.isDrawMode || service.isModifierDrawActive
            Button {
                onToggleDraw(!service.isDrawMode)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isDrawingNow ? "pencil.tip.crop.circle.fill" : "cursorarrow.click.2")
                        .font(.system(size: 11, weight: .semibold))
                    Text(isDrawingNow ? "Draw" : "Mark")
                        .font(.system(size: 11, weight: .semibold))
                    if let sym = service.markupModifier.symbol {
                        Text(service.isDrawMode ? "Locked" : "Hold \(sym)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(Color.white.opacity(isDrawingNow ? 0.25 : 0.16), in: Capsule())
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    isDrawingNow ? Color.red.opacity(0.88) : Color.white.opacity(0.14),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help(
                service.markupModifier == .none
                    ? "Toggle Red-Ink Markup mode"
                    : "Click to lock Red-Ink Markup mode, or hold \(service.markupModifier.displayName) anytime while recording to draw"
            )

            Button(action: onFlag) {
                Image(systemName: "flag.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Flag current moment as keyframe")

            Button(action: onClear) {
                Image(systemName: "eraser.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Clear red ink")

            Spacer(minLength: 4)

            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 26, height: 26)
                    .background(Color.white.opacity(0.12), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Cancel Scrawl capture")

            Button(action: onDone) {
                Text("Done")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.red, in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Stop capture and open Quick HUD to paste")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: Capsule())
        .background(Color.black.opacity(0.68), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
    }
}
