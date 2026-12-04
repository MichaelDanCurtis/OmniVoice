import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct ScrawlRawKeyframe: @unchecked Sendable {
    public var index: Int
    public var timestampMs: Int
    public var reason: String
    public var eventDescription: String?
    public var cursorNorm: ScrawlNormalizedPoint?
    public var flagged: Bool
    public var strokes: [ScrawlInkStroke]
    public var baseImage: CGImage

    public init(
        index: Int,
        timestampMs: Int,
        reason: String,
        eventDescription: String? = nil,
        cursorNorm: ScrawlNormalizedPoint? = nil,
        flagged: Bool = false,
        strokes: [ScrawlInkStroke] = [],
        baseImage: CGImage
    ) {
        self.index = index
        self.timestampMs = timestampMs
        self.reason = reason
        self.eventDescription = eventDescription
        self.cursorNorm = cursorNorm
        self.flagged = flagged
        self.strokes = strokes
        self.baseImage = baseImage
    }
}

public enum ScrawlBundleWriter {
    public enum WriteError: LocalizedError {
        case failedToCreateGraphicsContext
        case failedToEncodePNG(URL)

        public var errorDescription: String? {
            switch self {
            case .failedToCreateGraphicsContext:
                "Failed to allocate graphics context for Scrawl frame rendering."
            case .failedToEncodePNG(let url):
                "Failed to write PNG image to \(url.lastPathComponent)."
            }
        }
    }

    public static func makeBundleID(now: Date = Date()) -> String {
        let ms = Int64((now.timeIntervalSince1970 * 1000.0).rounded())
        let suffix = String(format: "%04x", UInt16.random(in: 0...UInt16.max))
        return "scrawl-\(ms)-\(suffix)"
    }

    /// Writes a complete Scrawl-compatible `.scrawl` bundle to disk and returns the resulting `ScrawlMemoryItem`.
    public static func writeBundle(
        capturesDirectory: URL,
        bundleID: String? = nil,
        createdAt: Date = Date(),
        durationMs: Int,
        target: ScrawlTarget,
        rawKeyframes: [ScrawlRawKeyframe],
        events: [ScrawlEvent],
        transcript: ScrawlTranscript?,
        wavAudioData: Data?,
        fileManager: FileManager = .default
    ) throws -> ScrawlMemoryItem {
        let resolvedID = bundleID ?? makeBundleID(now: createdAt)
        try fileManager.createDirectory(at: capturesDirectory, withIntermediateDirectories: true)

        let bundleURL = capturesDirectory.appendingPathComponent("\(resolvedID).scrawl", isDirectory: true)
        let framesDirURL = bundleURL.appendingPathComponent("frames", isDirectory: true)
        try fileManager.createDirectory(at: framesDirURL, withIntermediateDirectories: true)

        var renderedFrames: [(index: Int, image: CGImage)] = []
        var manifestKeyframes: [ScrawlKeyframe] = []
        renderedFrames.reserveCapacity(rawKeyframes.count)
        manifestKeyframes.reserveCapacity(rawKeyframes.count)

        for (offset, raw) in rawKeyframes.enumerated() {
            let number = offset + 1
            let fileName = String(format: "frame-%02d.png", number)
            let relativePath = "frames/\(fileName)"
            let frameURL = framesDirURL.appendingPathComponent(fileName)

            let annotated = renderAnnotatedFrame(
                baseImage: raw.baseImage,
                strokes: raw.strokes,
                cursorNorm: raw.cursorNorm,
                flagged: raw.flagged
            ) ?? raw.baseImage

            try writePNG(annotated, to: frameURL)
            renderedFrames.append((index: number, image: annotated))

            let cursorPair: [Double]? = raw.cursorNorm.map { [$0.x, $0.y] }
            manifestKeyframes.append(
                ScrawlKeyframe(
                    index: number,
                    t: raw.timestampMs,
                    reason: raw.reason,
                    file: relativePath,
                    event: raw.eventDescription,
                    said: nil,
                    cursor: cursorPair,
                    flagged: raw.flagged ? true : nil
                )
            )
        }

        // Align spoken segments to keyframes
        if let transcript {
            manifestKeyframes = ScrawlSummaryFormatter.assignTranscript(
                segments: transcript.segments ?? [],
                fullText: transcript.text,
                to: manifestKeyframes
            )
        }

        // Render tiled contact sheet with #N chips
        var contactSheetRelative: String?
        if !renderedFrames.isEmpty,
           let sheetImage = renderContactSheet(frames: renderedFrames) {
            let sheetURL = bundleURL.appendingPathComponent("contact-sheet.png")
            try writePNG(sheetImage, to: sheetURL)
            contactSheetRelative = "contact-sheet.png"
        }

        // Write WAV audio if captured
        var audioRelative: String?
        if let wavAudioData, !wavAudioData.isEmpty {
            let audioURL = bundleURL.appendingPathComponent("audio.wav")
            try wavAudioData.write(to: audioURL, options: .atomic)
            audioRelative = "audio.wav"
        }

        let createdAtMs = Int64((createdAt.timeIntervalSince1970 * 1000.0).rounded())
        let manifest = ScrawlManifest(
            version: 1,
            id: resolvedID,
            createdAtMs: createdAtMs,
            durationMs: max(0, durationMs),
            target: target,
            transcript: transcript,
            events: events.isEmpty ? nil : events,
            keyframes: manifestKeyframes,
            contactSheet: contactSheetRelative,
            audio: audioRelative
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: bundleURL.appendingPathComponent("scrawl.json"), options: .atomic)

        let summaryText = ScrawlSummaryFormatter.formatSummary(manifest: manifest, bundlePath: bundleURL.path)
        try summaryText.write(to: bundleURL.appendingPathComponent("summary.md"), atomically: true, encoding: .utf8)

        let mode = ScrawlCaptureMode(rawValue: target.mode.lowercased()) ?? .screen
        let appName = target.app?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAppName = (appName?.isEmpty == false) ? appName! : mode.title
        let excerpt = transcript?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        return ScrawlMemoryItem(
            id: resolvedID,
            bundleURL: bundleURL,
            contactSheetURL: contactSheetRelative.map { bundleURL.appendingPathComponent($0) },
            summaryText: summaryText.trimmingCharacters(in: .whitespacesAndNewlines),
            appName: resolvedAppName,
            windowTitle: target.windowTitle,
            mode: mode,
            createdAt: createdAt,
            durationMs: max(0, durationMs),
            keyframeCount: manifestKeyframes.count,
            excerpt: String(excerpt.prefix(180))
        )
    }

    /// Burns red-ink strokes and click ripple rings onto a captured CGImage.
    public static func renderAnnotatedFrame(
        baseImage: CGImage,
        strokes: [ScrawlInkStroke],
        cursorNorm: ScrawlNormalizedPoint?,
        flagged: Bool
    ) -> CGImage? {
        let width = baseImage.width
        let height = baseImage.height
        guard width > 0, height > 0 else { return nil }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.draw(baseImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let minDim = CGFloat(min(width, height))
        let baseStrokeWidth = max(3.0, minDim * 0.0045)

        // Draw click ripple if present (normalized top-left coords -> CoreGraphics bottom-left coords)
        if let cursor = cursorNorm {
            let cx = CGFloat(cursor.x) * CGFloat(width)
            let cy = (1.0 - CGFloat(cursor.y)) * CGFloat(height)
            let outerRadius = max(18.0, minDim * 0.022)
            let innerRadius = max(7.0, minDim * 0.0085)

            ctx.saveGState()
            ctx.setFillColor(CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 0.20))
            ctx.fillEllipse(in: CGRect(x: cx - outerRadius, y: cy - outerRadius, width: outerRadius * 2, height: outerRadius * 2))

            ctx.setStrokeColor(CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 0.92))
            ctx.setLineWidth(max(2.5, baseStrokeWidth * 0.7))
            ctx.strokeEllipse(in: CGRect(x: cx - outerRadius, y: cy - outerRadius, width: outerRadius * 2, height: outerRadius * 2))

            ctx.setFillColor(CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 0.95))
            ctx.fillEllipse(in: CGRect(x: cx - innerRadius, y: cy - innerRadius, width: innerRadius * 2, height: innerRadius * 2))
            ctx.restoreGState()
        }

        // Draw red-ink strokes with subtle dark halo for legibility on light or dark backgrounds
        for stroke in strokes where stroke.points.count >= 2 {
            let path = CGMutablePath()
            let first = stroke.points[0]
            path.move(to: CGPoint(x: CGFloat(first.x) * CGFloat(width), y: (1.0 - CGFloat(first.y)) * CGFloat(height)))
            for pt in stroke.points.dropFirst() {
                path.addLine(to: CGPoint(x: CGFloat(pt.x) * CGFloat(width), y: (1.0 - CGFloat(pt.y)) * CGFloat(height)))
            }

            ctx.saveGState()
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            // Dark subtle halo
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
            ctx.setLineWidth(baseStrokeWidth + 2.5)
            ctx.strokePath()

            // Crisp Scrawl red ink
            ctx.addPath(path)
            ctx.setStrokeColor(CGColor(red: 1.0, green: 0.22, blue: 0.18, alpha: stroke.isLaser ? 0.65 : 0.96))
            ctx.setLineWidth(baseStrokeWidth)
            ctx.strokePath()
            ctx.restoreGState()
        }

        if flagged {
            let badgeSize = max(24.0, minDim * 0.03)
            let margin = max(12.0, minDim * 0.015)
            let rect = CGRect(
                x: CGFloat(width) - badgeSize - margin,
                y: CGFloat(height) - badgeSize - margin,
                width: badgeSize,
                height: badgeSize
            )
            ctx.saveGState()
            ctx.setFillColor(CGColor(red: 1.0, green: 0.62, blue: 0.04, alpha: 0.92))
            ctx.fillEllipse(in: rect)
            ctx.restoreGState()
        }

        return ctx.makeImage()
    }

    /// Generates a tiled `contact-sheet.png` with numbered white `#N` corner badges matching Scrawl's visual convention.
    public static func renderContactSheet(frames: [(index: Int, image: CGImage)]) -> CGImage? {
        guard !frames.isEmpty else { return nil }

        let count = frames.count
        let columns: Int
        switch count {
        case 1: columns = 1
        case 2: columns = 2
        case 3...4: columns = 2
        case 5...6: columns = 3
        case 7...12: columns = 4
        default: columns = 6
        }
        let rows = Int(ceil(Double(count) / Double(columns)))

        let refWidth = CGFloat(max(1, frames[0].image.width))
        let refHeight = CGFloat(max(1, frames[0].image.height))
        let aspect = refHeight / refWidth

        let targetSheetWidth: CGFloat = count == 1 ? min(1400, refWidth) : 1680
        let padding: CGFloat = 14
        let gap: CGFloat = 10
        let cellWidth = floor((targetSheetWidth - padding * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns))
        let cellHeight = max(120, min(680, floor(cellWidth * aspect)))

        let sheetWidth = Int(padding * 2 + CGFloat(columns) * cellWidth + CGFloat(columns - 1) * gap)
        let sheetHeight = Int(padding * 2 + CGFloat(rows) * cellHeight + CGFloat(rows - 1) * gap)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sheetWidth,
            height: sheetHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        // Dark slate background matching Scrawl contact sheets
        ctx.setFillColor(CGColor(red: 0.11, green: 0.12, blue: 0.14, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: sheetWidth, height: sheetHeight))
        ctx.interpolationQuality = .high

        for (i, item) in frames.enumerated() {
            let col = i % columns
            let row = i / columns
            let x = padding + CGFloat(col) * (cellWidth + gap)
            // CoreGraphics Y=0 is bottom, so row 0 goes at the top
            let y = CGFloat(sheetHeight) - padding - CGFloat(row + 1) * cellHeight - CGFloat(row) * gap
            let cellRect = CGRect(x: x, y: y, width: cellWidth, height: cellHeight)

            // Aspect-fit frame inside cell
            let imgW = CGFloat(max(1, item.image.width))
            let imgH = CGFloat(max(1, item.image.height))
            let fitScale = min(cellWidth / imgW, cellHeight / imgH)
            let drawW = imgW * fitScale
            let drawH = imgH * fitScale
            let drawRect = CGRect(
                x: cellRect.minX + (cellWidth - drawW) / 2,
                y: cellRect.minY + (cellHeight - drawH) / 2,
                width: drawW,
                height: drawH
            )

            ctx.saveGState()
            let clipPath = CGPath(roundedRect: cellRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(clipPath)
            ctx.clip()
            ctx.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1.0))
            ctx.fill(cellRect)
            ctx.draw(item.image, in: drawRect)
            ctx.restoreGState()

            // White numbered chip in top-right corner of the cell
            drawNumberChip(number: item.index, in: cellRect, context: ctx)
        }

        return ctx.makeImage()
    }

    private static func drawNumberChip(number: Int, in cellRect: CGRect, context ctx: CGContext) {
        let label = "\(number)"
        let fontSize: CGFloat = 15
        let font = CTFontCreateWithName("SFProDisplay-Bold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1.0)
        ]
        let attrString = CFAttributedStringCreate(nil, label as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrString)
        let textBounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)

        let chipW = max(26, ceil(textBounds.width) + 14)
        let chipH: CGFloat = 24
        let chipRect = CGRect(
            x: cellRect.maxX - chipW - 8,
            y: cellRect.maxY - chipH - 8,
            width: chipW,
            height: chipH
        )

        ctx.saveGState()
        let chipPath = CGPath(roundedRect: chipRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(chipPath)
        ctx.setFillColor(CGColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 0.95))
        ctx.fillPath()

        ctx.addPath(chipPath)
        ctx.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.18))
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        let textX = chipRect.midX - textBounds.width / 2 - textBounds.origin.x
        let textY = chipRect.midY - textBounds.height / 2 - textBounds.origin.y
        ctx.textPosition = CGPoint(x: textX, y: textY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw WriteError.failedToEncodePNG(url)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw WriteError.failedToEncodePNG(url)
        }
    }
}
