import AppKit
import OmniVoiceCore
import SwiftUI

/// Full-screen transparent, click-through GPU overlay that renders all 4 Commit Trail effects
/// (`cometCollapse` / Comet Tail, `beamSnap` / Beam Snap, `glyphStream` / Glyph Stream, and
/// `magicPoof` / Magic Poof) directly between the Caption Overlay HUD and the user's text
/// cursor — scaled dynamically by the user's **Trail Size** (`0.4×–1.8×`) and **Trail Speed**
/// (`0.5×–2.5×`) sliders.
///
/// Performance & safety guarantees:
/// - `ignoresMouseEvents = true`, `.nonactivatingPanel`, `.statusBar` level — never steals
///   focus or blocks clicks/typing across normal or full-screen spaces.
/// - Mounts its `TimelineView` ONLY during the brief flight (~0.15–0.45 s) and clears its
///   content view immediately afterward (0% idle CPU/GPU).
@MainActor
final class CometTailOverlayWindow {
    private var panel: NSPanel?
    private var cleanupTask: Task<Void, Never>?

    func launch(
        mode: CommitAnimationMode,
        from startPoint: CGPoint,
        to endPoint: CGPoint,
        theme: OmniVoiceTheme,
        appearanceMode: AppAppearanceMode,
        sizeScale: Double = 0.85,
        speedMultiplier: Double = 1.4,
        committedText: String = ""
    ) {
        guard mode != .none else { return }
        cleanupTask?.cancel()
        cleanupTask = nil

        let desktopFrame = NSScreen.screens.reduce(CGRect.null) { $0.union($1.frame) }
        guard !desktopFrame.isNull else { return }

        let clampedSize = CGFloat(min(max(sizeScale, 0.4), 1.8))
        let clampedSpeed = min(max(speedMultiplier, 0.5), 2.5)

        // Magic Poof blooms directly where the dictated words land (endPoint / text cursor);
        // the 3 flight trails streak from the HUD (startPoint) straight into the cursor (endPoint).
        let originForBounds = (mode == .magicPoof) ? endPoint : startPoint
        let margin: CGFloat = (mode == .magicPoof ? 185 : 115) * max(1.0, clampedSize)
        let rawMinX = min(originForBounds.x, endPoint.x) - margin
        let rawMinY = min(originForBounds.y, endPoint.y) - margin
        let rawMaxX = max(originForBounds.x, endPoint.x) + margin
        let rawMaxY = max(originForBounds.y, endPoint.y) + margin
        let rawRect = CGRect(
            x: rawMinX,
            y: rawMinY,
            width: max(220, rawMaxX - rawMinX),
            height: max(220, rawMaxY - rawMinY)
        )
        let panelFrame = rawRect.intersection(desktopFrame)
        guard panelFrame.width >= 40, panelFrame.height >= 40 else { return }

        // Convert AppKit screen points (bottom-left origin) → SwiftUI Canvas points (top-left origin).
        let localStart = CGPoint(
            x: startPoint.x - panelFrame.minX,
            y: panelFrame.maxY - startPoint.y
        )
        let localEnd = CGPoint(
            x: endPoint.x - panelFrame.minX,
            y: panelFrame.maxY - endPoint.y
        )

        let effectiveDark: Bool = {
            switch appearanceMode {
            case .dark: return true
            case .light: return false
            case .system:
                return NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            }
        }()
        let resolvedAppearance: ThemeResolvedAppearance = effectiveDark ? .dark : .light
        let palette = theme.resolvedPalette(for: resolvedAppearance)
        let accent = Color(themeColor: palette.accentGraphic)
        let secondary = Color(themeColor: palette.secondaryAccentGraphic)

        let baseDuration: TimeInterval
        switch mode {
        case .cometCollapse: baseDuration = 0.30
        case .beamSnap: baseDuration = 0.24
        case .glyphStream: baseDuration = 0.36
        case .magicPoof: baseDuration = 0.42
        case .none: return
        }
        let totalDuration = max(0.12, baseDuration / clampedSpeed)

        let flight = CommitTrailFlightSpec(
            mode: mode,
            start: localStart,
            end: localEnd,
            launchedAt: Date.timeIntervalSinceReferenceDate,
            duration: totalDuration,
            sizeScale: clampedSize,
            accent: accent,
            secondary: secondary,
            glyphCharacters: Self.extractGlyphs(from: committedText)
        )

        let window: NSPanel
        if let existing = panel {
            window = existing
        } else {
            let created = NSPanel(
                contentRect: panelFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.level = .statusBar
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.ignoresMouseEvents = true
            created.hidesOnDeactivate = false
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panel = created
            window = created
        }

        window.setFrame(panelFrame, display: false)
        window.contentView = NSHostingView(rootView: CommitTrailCanvasView(flight: flight))
        window.orderFrontRegardless()

        cleanupTask = Task { @MainActor [weak self, weak window] in
            do {
                try await Task.sleep(for: .seconds(totalDuration + 0.05))
            } catch {
                return
            }
            guard !Task.isCancelled, let self, let window else { return }
            window.orderOut(nil)
            window.contentView = nil
            self.cleanupTask = nil
        }
    }

    func hide() {
        cleanupTask?.cancel()
        cleanupTask = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
    }

    private static func extractGlyphs(from text: String) -> [String] {
        let chars = text.filter { !$0.isWhitespace && !$0.isNewline }.map(String.init)
        let fallback = ["O", "m", "n", "i", "S", "p", "e", "a", "k", "✦"]
        guard !chars.isEmpty else { return fallback }
        let targetCount = min(12, max(6, chars.count))
        if chars.count <= targetCount {
            var out = chars
            var padIdx = 0
            while out.count < 6 {
                out.append(chars[padIdx % chars.count])
                padIdx += 1
            }
            return out
        }
        var sampled: [String] = []
        sampled.reserveCapacity(targetCount)
        for i in 0..<targetCount {
            let pos = Int((Double(i) / Double(max(1, targetCount - 1))) * Double(chars.count - 1))
            sampled.append(chars[pos])
        }
        return sampled
    }
}

private struct CommitTrailFlightSpec {
    let mode: CommitAnimationMode
    let start: CGPoint
    let end: CGPoint
    let launchedAt: TimeInterval
    let duration: TimeInterval
    let sizeScale: CGFloat
    let accent: Color
    let secondary: Color
    let glyphCharacters: [String]

    var controlPoint: CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let distance = hypot(dx, dy)
        guard distance > 8 else {
            return CGPoint(x: (start.x + end.x) * 0.5, y: min(start.y, end.y) - 24 * sizeScale)
        }
        let midX = (start.x + end.x) * 0.5
        let midY = (start.y + end.y) * 0.5
        var nx = -dy / distance
        var ny = dx / distance
        if ny > 0.25 {
            nx = -nx
            ny = -ny
        }
        let liftFactor: CGFloat = (mode == .glyphStream) ? 0.13 : 0.09
        let lift = min(56, max(14, distance * liftFactor))
        return CGPoint(x: midX + nx * lift, y: midY + ny * lift)
    }

    func point(at t: CGFloat) -> CGPoint {
        let u = 1 - t
        let c = controlPoint
        return CGPoint(
            x: u * u * start.x + 2 * u * t * c.x + t * t * end.x,
            y: u * u * start.y + 2 * u * t * c.y + t * t * end.y
        )
    }

    func tangent(at t: CGFloat) -> CGPoint {
        let c = controlPoint
        let dx = 2 * (1 - t) * (c.x - start.x) + 2 * t * (end.x - c.x)
        let dy = 2 * (1 - t) * (c.y - start.y) + 2 * t * (end.y - c.y)
        let len = max(0.001, hypot(dx, dy))
        return CGPoint(x: dx / len, y: dy / len)
    }
}

private struct CommitTrailCanvasView: View {
    let flight: CommitTrailFlightSpec

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 120.0)) { timeline in
            let elapsed = max(0, timeline.date.timeIntervalSinceReferenceDate - flight.launchedAt)
            let progress = min(1.0, elapsed / max(0.01, flight.duration))

            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: true) { ctx, _ in
                switch flight.mode {
                case .cometCollapse:
                    drawCometTail(in: &ctx, p: CGFloat(progress))
                case .beamSnap:
                    drawBeamSnap(in: &ctx, p: CGFloat(progress))
                case .glyphStream:
                    drawGlyphStream(in: &ctx, p: CGFloat(progress))
                case .magicPoof:
                    drawMagicPoof(in: &ctx, p: CGFloat(progress))
                case .none:
                    break
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    // MARK: - 1. Comet Tail (Curved Plasma Streak + Micro-Embers + Caret Glint)

    private func drawCometTail(in ctx: inout GraphicsContext, p: CGFloat) {
        guard p < 1.0 else { return }
        let s = flight.sizeScale

        let flightFraction: CGFloat = 0.72
        let rawFlightT = min(1.0, p / flightFraction)
        let headT: CGFloat = 1.0 - pow(1.0 - rawFlightT, 3.0)

        let tailLag: CGFloat = 0.24
        let tailRelease = max(0, (p - 0.56) / 0.32)
        let tailStartT = min(headT, max(0, headT - tailLag * (1.0 - tailRelease * 0.90)))
        let flightAlpha = Double(max(0, 1.0 - max(0, (p - 0.70) / 0.20)))

        if flightAlpha > 0.01 && headT > tailStartT + 0.002 {
            let segmentCount = 28
            let span = headT - tailStartT

            for i in 0..<segmentCount {
                let f0 = CGFloat(i) / CGFloat(segmentCount)
                let f1 = CGFloat(i + 1) / CGFloat(segmentCount)
                let pt0 = flight.point(at: tailStartT + span * f0)
                let pt1 = flight.point(at: tailStartT + span * f1)

                var seg = Path()
                seg.move(to: pt0)
                seg.addLine(to: pt1)

                let power = pow(f1, 2.0)
                let segAlpha = Double(power) * flightAlpha

                ctx.stroke(
                    seg,
                    with: .color(flight.accent.opacity(segAlpha * 0.24)),
                    style: StrokeStyle(lineWidth: (0.9 + power * 6.0) * s, lineCap: .round)
                )
                ctx.stroke(
                    seg,
                    with: .color(flight.secondary.opacity(segAlpha * 0.65)),
                    style: StrokeStyle(lineWidth: (0.6 + power * 2.8) * s, lineCap: .round)
                )
                if f1 > 0.45 {
                    let coreFactor = (f1 - 0.45) / 0.55
                    ctx.stroke(
                        seg,
                        with: .color(Color.white.opacity(Double(coreFactor) * flightAlpha * 0.88)),
                        style: StrokeStyle(lineWidth: (0.5 + coreFactor * 1.4) * s, lineCap: .round)
                    )
                }
            }

            // Tight micro-embers along the wake
            for idx in 0..<8 {
                let seed = Double(idx + 1)
                let frac = CGFloat(fract(sin(seed * 12.9898) * 43758.5453))
                let lateralSign: CGFloat = (idx % 2 == 0) ? 1 : -1
                let lateralMag = (1.8 + CGFloat(fract(sin(seed * 78.233) * 19341.123)) * 5.0) * s
                let sampleT = tailStartT + span * (0.18 + frac * 0.78)
                guard sampleT > 0 && sampleT < headT else { continue }

                let basePt = flight.point(at: sampleT)
                let tangent = flight.tangent(at: sampleT)
                let normal = CGPoint(x: -tangent.y, y: tangent.x)
                let age = (headT - sampleT) / max(0.05, span)
                let sparkPt = CGPoint(x: basePt.x + normal.x * age * lateralMag * lateralSign, y: basePt.y + normal.y * age * lateralMag * lateralSign)
                let r = max(0.55, (1.0 - age) * 1.35 * s)
                let col = idx % 2 == 0 ? Color.white : flight.secondary
                ctx.fill(Path(ellipseIn: CGRect(x: sparkPt.x - r, y: sparkPt.y - r, width: r * 2, height: r * 2)),
                         with: .color(col.opacity(Double(1.0 - age) * flightAlpha * 0.72)))
            }

            // Compact head
            let head = flight.point(at: headT)
            let haloR = 9.0 * s
            ctx.fill(
                Path(ellipseIn: CGRect(x: head.x - haloR, y: head.y - haloR, width: haloR * 2, height: haloR * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color.white.opacity(flightAlpha * 0.92),
                        flight.secondary.opacity(flightAlpha * 0.65),
                        flight.accent.opacity(flightAlpha * 0.25),
                        .clear,
                    ]),
                    center: head,
                    startRadius: 0,
                    endRadius: haloR
                )
            )
            let coreR = 2.1 * s
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - coreR, y: head.y - coreR, width: coreR * 2, height: coreR * 2)),
                     with: .color(Color.white.opacity(flightAlpha * 0.95)))
        }

        drawCaretImpactGlint(in: &ctx, p: p, impactStart: 0.68, scale: s)
    }

    // MARK: - 2. Beam Snap (Direct Laser Beam Snapping Straight to Cursor)

    private func drawBeamSnap(in ctx: inout GraphicsContext, p: CGFloat) {
        guard p < 1.0 else { return }
        let s = flight.sizeScale

        // Phase 1 (0.0 -> 0.45): beam fires straight from start -> end at light speed.
        // Phase 2 (0.45 -> 0.85): tail snaps forward into end while beam narrows into razor line.
        let headT = min(1.0, 1.0 - pow(1.0 - min(1.0, p / 0.45), 3.0))
        let tailRaw = max(0, (p - 0.35) / 0.52)
        let tailT = min(headT, tailRaw * tailRaw)
        let alpha = Double(max(0, 1.0 - max(0, (p - 0.65) / 0.30)))

        if alpha > 0.01 && headT > tailT + 0.002 {
            let p0 = CGPoint(
                x: flight.start.x + (flight.end.x - flight.start.x) * tailT,
                y: flight.start.y + (flight.end.y - flight.start.y) * tailT
            )
            let p1 = CGPoint(
                x: flight.start.x + (flight.end.x - flight.start.x) * headT,
                y: flight.start.y + (flight.end.y - flight.start.y) * headT
            )

            var beam = Path()
            beam.move(to: p0)
            beam.addLine(to: p1)

            let thicknessPulse = max(0.35, 1.0 - p * 0.65)
            // Outer laser aura
            ctx.stroke(
                beam,
                with: .linearGradient(
                    Gradient(colors: [flight.accent.opacity(0.08 * alpha), flight.accent.opacity(0.42 * alpha), flight.secondary.opacity(0.55 * alpha)]),
                    startPoint: p0,
                    endPoint: p1
                ),
                style: StrokeStyle(lineWidth: 7.5 * s * thicknessPulse, lineCap: .round)
            )
            // Crisp colored inner beam
            ctx.stroke(
                beam,
                with: .linearGradient(
                    Gradient(colors: [flight.secondary.opacity(0.2 * alpha), flight.secondary.opacity(0.92 * alpha), Color.white.opacity(alpha)]),
                    startPoint: p0,
                    endPoint: p1
                ),
                style: StrokeStyle(lineWidth: 2.6 * s * thicknessPulse, lineCap: .round)
            )
            // White-hot laser core
            ctx.stroke(
                beam,
                with: .color(Color.white.opacity(0.95 * alpha)),
                style: StrokeStyle(lineWidth: 1.0 * s * thicknessPulse, lineCap: .round)
            )
        }

        // Sharp vertical caret snap flash right at cursor
        drawCaretImpactGlint(in: &ctx, p: p, impactStart: 0.42, scale: s * 1.05)
    }

    // MARK: - 3. Glyph Stream (Real Glowing Characters Streaming Into Cursor)

    private func drawGlyphStream(in ctx: inout GraphicsContext, p: CGFloat) {
        guard p < 1.0 else { return }
        let s = flight.sizeScale
        let glyphs = flight.glyphCharacters
        let glyphCount = glyphs.count
        guard glyphCount > 0 else { return }

        // Soft luminous thread tracing the glyph flight path
        let threadFade = Double(max(0, 1.0 - max(0, (p - 0.65) / 0.30)))
        if threadFade > 0.02 {
            var guide = Path()
            guide.move(to: flight.start)
            guide.addQuadCurve(to: flight.end, control: flight.controlPoint)
            ctx.stroke(
                guide,
                with: .linearGradient(
                    Gradient(colors: [
                        flight.accent.opacity(0.04 * threadFade),
                        flight.secondary.opacity(0.22 * threadFade),
                        flight.accent.opacity(0.32 * threadFade),
                    ]),
                    startPoint: flight.start,
                    endPoint: flight.end
                ),
                style: StrokeStyle(lineWidth: 1.4 * s, lineCap: .round, dash: [4 * s, 6 * s])
            )
        }

        let stagger: CGFloat = 0.40 / CGFloat(max(1, glyphCount))
        let travelDuration: CGFloat = 0.56

        for idx in 0..<glyphCount {
            let startP = CGFloat(idx) * stagger
            let localP = (p - startP) / travelDuration
            guard localP > 0 && localP < 1.0 else { continue }

            let t = 1.0 - pow(1.0 - localP, 2.3)
            let basePt = flight.point(at: t)
            let tan = flight.tangent(at: t)
            let normal = CGPoint(x: -tan.y, y: tan.x)

            // Gentle ribbon wave perpendicular to path that converges cleanly to 0 at cursor
            let waveAmp = (1.0 - t) * 7.5 * s
            let wave = sin(Double(localP) * .pi * 2.0 + Double(idx) * 0.9) * Double(waveAmp)
            let pt = CGPoint(x: basePt.x + normal.x * CGFloat(wave), y: basePt.y + normal.y * CGFloat(wave))

            let fadeIn = min(1.0, localP / 0.14)
            let fadeOut = min(1.0, (1.0 - localP) / 0.16)
            let alpha = Double(fadeIn * fadeOut) * 0.96

            let col: Color = (idx % 3 == 0) ? Color.white : ((idx % 2 == 0) ? flight.secondary : flight.accent)
            let fontSize = max(9.5, (14.5 - t * 3.5) * s)

            // Soft radial glow behind each character glyph
            let glowR = fontSize * 0.95
            ctx.fill(
                Path(ellipseIn: CGRect(x: pt.x - glowR, y: pt.y - glowR, width: glowR * 2, height: glowR * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        flight.accent.opacity(alpha * 0.42),
                        flight.secondary.opacity(alpha * 0.16),
                        .clear,
                    ]),
                    center: pt,
                    startRadius: 0,
                    endRadius: glowR
                )
            )

            // Crisp glowing character glyph
            let resolvedGlyph = ctx.resolve(
                Text(glyphs[idx])
                    .font(.system(size: fontSize, weight: .bold, design: .rounded))
                    .foregroundStyle(col.opacity(alpha))
            )
            var glyphCtx = ctx
            glyphCtx.translateBy(x: pt.x, y: pt.y)
            let tilt = Double(tan.x) * 0.16 * Double(1.0 - t)
            glyphCtx.rotate(by: Angle(radians: tilt))
            glyphCtx.draw(resolvedGlyph, at: .zero, anchor: .center)
        }

        drawCaretImpactGlint(in: &ctx, p: p, impactStart: 0.48, scale: s * 0.95)
    }

    // MARK: - 4. Magic Poof (Stardust Mist & 4-Point Sparkles Right Where Words Appear)

    private func drawMagicPoof(in ctx: inout GraphicsContext, p: CGFloat) {
        guard p < 1.0 else { return }
        let s = flight.sizeScale
        let ease = 1.0 - pow(1.0 - p, 2.8)
        let fade = Double(pow(1.0 - p, 1.45))
        let center = flight.end

        // Soft warm materialization flash right behind where the words appear at the cursor
        let flashFade = Double(max(0, 1.0 - p / 0.55))
        if flashFade > 0.01 {
            let flashR = (16 + ease * 34) * s
            ctx.fill(
                Path(ellipseIn: CGRect(x: center.x - flashR, y: center.y - flashR, width: flashR * 2, height: flashR * 2)),
                with: .radialGradient(
                    Gradient(colors: [
                        Color.white.opacity(flashFade * 0.72),
                        flight.secondary.opacity(flashFade * 0.40),
                        flight.accent.opacity(flashFade * 0.18),
                        .clear,
                    ]),
                    center: center,
                    startRadius: 0,
                    endRadius: flashR
                )
            )
        }

        // Expanding luminous mist cloud ring right around the text insertion point
        let haloW = (28 + ease * 116) * s
        let haloH = (18 + ease * 46) * s
        let haloRect = CGRect(x: center.x - haloW * 0.5, y: center.y - haloH * 0.5, width: haloW, height: haloH)
        ctx.stroke(
            Path(roundedRect: haloRect, cornerRadius: haloH * 0.5),
            with: .linearGradient(
                Gradient(colors: [flight.accent.opacity(fade * 0.78), Color.white.opacity(fade * 0.85), flight.secondary.opacity(fade * 0.72)]),
                startPoint: CGPoint(x: haloRect.minX, y: haloRect.minY),
                endPoint: CGPoint(x: haloRect.maxX, y: haloRect.maxY)
            ),
            style: StrokeStyle(lineWidth: max(0.8, 2.4 * (1.0 - p) * s))
        )

        // 18 unclipped 4-point sparkles & soft stardust puffs bursting outward where words land
        let count = 18
        for i in 0..<count {
            let angle = (CGFloat(i) / CGFloat(count)) * .pi * 2.0 + (i % 2 == 0 ? 0.14 : -0.09)
            let ringBoost: CGFloat = (i % 3 == 0) ? 1.20 : 0.90
            let rx = 76 * ringBoost * s
            let ry = 34 * ringBoost * s
            let lift = (5.0 + CGFloat(i % 4) * 3.5) * s * ease
            let px = center.x + cos(angle) * rx * (0.12 + 0.88 * ease)
            let py = center.y + sin(angle) * ry * (0.12 + 0.88 * ease) - lift
            let col = i % 3 == 0 ? flight.secondary : (i % 4 == 0 ? Color.white : flight.accent)
            let radius = max(0.9, (i % 2 == 0 ? 4.6 : 3.0) * s * (1.0 - p * 0.70))

            if i % 2 == 0 {
                var star = Path()
                star.move(to: CGPoint(x: px, y: py - radius))
                star.addQuadCurve(to: CGPoint(x: px + radius, y: py), control: CGPoint(x: px + radius * 0.22, y: py - radius * 0.22))
                star.addQuadCurve(to: CGPoint(x: px, y: py + radius), control: CGPoint(x: px + radius * 0.22, y: py + radius * 0.22))
                star.addQuadCurve(to: CGPoint(x: px - radius, y: py), control: CGPoint(x: px - radius * 0.22, y: py + radius * 0.22))
                star.addQuadCurve(to: CGPoint(x: px, y: py - radius), control: CGPoint(x: px - radius * 0.22, y: py - radius * 0.22))
                star.closeSubpath()
                ctx.fill(star, with: .color(col.opacity(fade * 0.94)))
            } else {
                let puffR = radius * (1.1 + ease * 0.5)
                ctx.fill(
                    Path(ellipseIn: CGRect(x: px - puffR, y: py - puffR, width: puffR * 2, height: puffR * 2)),
                    with: .radialGradient(
                        Gradient(colors: [col.opacity(fade * 0.72), col.opacity(fade * 0.20), .clear]),
                        center: CGPoint(x: px, y: py),
                        startRadius: 0,
                        endRadius: puffR
                    )
                )
            }
        }
    }

    // MARK: - Shared Caret Landing Glint

    private func drawCaretImpactGlint(in ctx: inout GraphicsContext, p: CGFloat, impactStart: CGFloat, scale s: CGFloat) {
        guard p >= impactStart else { return }
        let ip = min(1.0, (p - impactStart) / (1.0 - impactStart))
        let easeOut = 1.0 - pow(1.0 - ip, 3.0)
        let fade = Double(1.0 - ip)
        let end = flight.end

        let ringRadius = (2.0 + easeOut * 11.5) * s
        ctx.stroke(
            Path(ellipseIn: CGRect(x: end.x - ringRadius, y: end.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2)),
            with: .color(flight.accent.opacity(fade * 0.68)),
            style: StrokeStyle(lineWidth: max(0.6, 1.5 * (1.0 - ip) * s))
        )

        let flashRadius = (5.0 + easeOut * 4.5) * s
        ctx.fill(
            Path(ellipseIn: CGRect(x: end.x - flashRadius, y: end.y - flashRadius, width: flashRadius * 2, height: flashRadius * 2)),
            with: .radialGradient(
                Gradient(colors: [
                    Color.white.opacity(fade * 0.78),
                    flight.secondary.opacity(fade * 0.36),
                    .clear,
                ]),
                center: end,
                startRadius: 0,
                endRadius: flashRadius
            )
        )

        for i in 0..<5 {
            let angle = (CGFloat(i) / 5.0) * .pi * 2.0 + 0.4
            let dist = easeOut * (6.0 + CGFloat(i % 2) * 4.5) * s
            let pt = CGPoint(x: end.x + cos(angle) * dist, y: end.y + sin(angle) * dist)
            let r = max(0.5, (1.0 - ip) * 1.25 * s)
            ctx.fill(
                Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                with: .color(flight.secondary.opacity(fade * 0.78))
            )
        }
    }

    private func fract(_ value: Double) -> Double {
        value - floor(value)
    }
}
