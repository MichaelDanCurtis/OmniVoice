import Foundation

public enum ScrawlCaptureMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case area
    case window
    case screen

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .area: "Area"
        case .window: "Window"
        case .screen: "Screen"
        }
    }

    public var symbolName: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .screen: "display"
        }
    }
}

public struct ScrawlRect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var scale: Double?

    public init(x: Double, y: Double, width: Double, height: Double, scale: Double? = nil) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.scale = scale
    }
}

public struct ScrawlTarget: Codable, Equatable, Sendable {
    public var mode: String
    public var app: String?
    public var bundleId: String?
    public var windowTitle: String?
    public var windowId: Int?
    public var displayId: Int?
    public var frame: ScrawlRect?

    public init(
        mode: String,
        app: String? = nil,
        bundleId: String? = nil,
        windowTitle: String? = nil,
        windowId: Int? = nil,
        displayId: Int? = nil,
        frame: ScrawlRect? = nil
    ) {
        self.mode = mode
        self.app = app
        self.bundleId = bundleId
        self.windowTitle = windowTitle
        self.windowId = windowId
        self.displayId = displayId
        self.frame = frame
    }
}

public struct ScrawlTranscriptSegment: Codable, Equatable, Sendable {
    public var t0: Int
    public var t1: Int
    public var text: String

    public init(t0: Int, t1: Int, text: String) {
        self.t0 = t0
        self.t1 = t1
        self.text = text
    }
}

public struct ScrawlTranscript: Codable, Equatable, Sendable {
    public var source: String?
    public var model: String?
    public var text: String
    public var segments: [ScrawlTranscriptSegment]?

    public init(
        source: String? = nil,
        model: String? = nil,
        text: String,
        segments: [ScrawlTranscriptSegment]? = nil
    ) {
        self.source = source
        self.model = model
        self.text = text
        self.segments = segments
    }
}

/// Normalized `(x, y)` point in `0...1` coordinates measured from the top-left of the capture frame.
public struct ScrawlNormalizedPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
    }
}

public struct ScrawlInkStroke: Codable, Equatable, Sendable {
    public var t0: Int
    public var t1: Int
    public var points: [ScrawlNormalizedPoint]
    public var isLaser: Bool

    public init(t0: Int, t1: Int, points: [ScrawlNormalizedPoint], isLaser: Bool = false) {
        self.t0 = t0
        self.t1 = t1
        self.points = points
        self.isLaser = isLaser
    }
}

public struct ScrawlEvent: Codable, Equatable, Sendable {
    public var kind: String
    public var t: Int
    public var x: Double?
    public var y: Double?
    public var button: String?

    public init(kind: String, t: Int, x: Double? = nil, y: Double? = nil, button: String? = nil) {
        self.kind = kind
        self.t = t
        self.x = x
        self.y = y
        self.button = button
    }
}

public struct ScrawlKeyframe: Codable, Equatable, Sendable {
    public var index: Int
    public var t: Int
    public var reason: String
    public var file: String
    public var event: String?
    public var said: String?
    public var cursor: [Double]?
    public var flagged: Bool?

    public init(
        index: Int,
        t: Int,
        reason: String,
        file: String,
        event: String? = nil,
        said: String? = nil,
        cursor: [Double]? = nil,
        flagged: Bool? = nil
    ) {
        self.index = index
        self.t = t
        self.reason = reason
        self.file = file
        self.event = event
        self.said = said
        self.cursor = cursor
        self.flagged = flagged
    }
}

public struct ScrawlManifest: Codable, Equatable, Sendable {
    public var version: Int
    public var id: String
    public var createdAtMs: Int64
    public var durationMs: Int
    public var target: ScrawlTarget
    public var transcript: ScrawlTranscript?
    public var events: [ScrawlEvent]?
    public var keyframes: [ScrawlKeyframe]
    public var contactSheet: String?
    public var audio: String?

    public init(
        version: Int = 1,
        id: String,
        createdAtMs: Int64,
        durationMs: Int,
        target: ScrawlTarget,
        transcript: ScrawlTranscript? = nil,
        events: [ScrawlEvent]? = nil,
        keyframes: [ScrawlKeyframe] = [],
        contactSheet: String? = "contact-sheet.png",
        audio: String? = "audio.wav"
    ) {
        self.version = version
        self.id = id
        self.createdAtMs = createdAtMs
        self.durationMs = durationMs
        self.target = target
        self.transcript = transcript
        self.events = events
        self.keyframes = keyframes
        self.contactSheet = contactSheet
        self.audio = audio
    }
}

public struct ScrawlMemoryItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var bundleURL: URL
    public var contactSheetURL: URL?
    public var summaryText: String
    public var appName: String
    public var windowTitle: String?
    public var mode: ScrawlCaptureMode
    public var createdAt: Date
    public var durationMs: Int
    public var keyframeCount: Int
    public var excerpt: String

    public init(
        id: String,
        bundleURL: URL,
        contactSheetURL: URL?,
        summaryText: String,
        appName: String,
        windowTitle: String?,
        mode: ScrawlCaptureMode,
        createdAt: Date,
        durationMs: Int,
        keyframeCount: Int,
        excerpt: String
    ) {
        self.id = id
        self.bundleURL = bundleURL
        self.contactSheetURL = contactSheetURL
        self.summaryText = summaryText
        self.appName = appName
        self.windowTitle = windowTitle
        self.mode = mode
        self.createdAt = createdAt
        self.durationMs = durationMs
        self.keyframeCount = keyframeCount
        self.excerpt = excerpt
    }

    public var formattedDuration: String {
        ScrawlSummaryFormatter.formatTimestamp(ms: durationMs)
    }
}

public enum ScrawlSummaryFormatter {
    public static func formatTimestamp(ms: Int) -> String {
        let totalSeconds = max(0, ms / 1000)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    public static func formatSummary(manifest: ScrawlManifest, bundlePath: String) -> String {
        let duration = formatTimestamp(ms: manifest.durationMs)
        let appLabel: String = {
            let app = manifest.target.app?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = manifest.target.windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !app.isEmpty && !title.isEmpty && title != app {
                return "\(app) “\(title)”"
            }
            if !app.isEmpty {
                return app
            }
            if !title.isEmpty {
                return title
            }
            return manifest.target.mode.capitalized
        }()

        var lines: [String] = [
            "[scrawl \(duration) · \(appLabel) · \(bundlePath)]",
            "Open contact-sheet.png and frames/ in that folder before changing anything: the marks and words only make sense on the images, which can show more than the text does."
        ]

        for frame in manifest.keyframes {
            let ts = formatTimestamp(ms: frame.t)
            var parts: [String] = ["- #\(frame.index) (\(ts))"]
            if frame.flagged == true {
                parts.append("⚑")
            }
            let said = frame.said?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let event = frame.event?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !said.isEmpty {
                if !event.isEmpty && frame.reason == "click" {
                    parts.append("[\(event)]")
                }
                parts.append("“\(said)”")
            } else if !event.isEmpty {
                parts.append(event)
            } else {
                parts.append(frame.reason)
            }
            lines.append(parts.joined(separator: " "))
        }

        if manifest.keyframes.isEmpty,
           let text = manifest.transcript?.text.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            lines.append("- #1 (0:00) “\(text)”")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    /// Assigns timestamped transcript segments to the nearest preceding or overlapping keyframe.
    public static func assignTranscript(
        segments: [ScrawlTranscriptSegment],
        fullText: String,
        to keyframes: [ScrawlKeyframe]
    ) -> [ScrawlKeyframe] {
        guard !keyframes.isEmpty else { return keyframes }
        var updated = keyframes
        let cleanedFull = fullText.trimmingCharacters(in: .whitespacesAndNewlines)

        if segments.isEmpty {
            if !cleanedFull.isEmpty {
                // Attach to the first marked/flagged frame, or frame 0 if none.
                let targetIdx = updated.firstIndex(where: { $0.reason == "mark" || $0.flagged == true }) ?? 0
                updated[targetIdx].said = cleanedFull
            }
            return updated
        }

        var buckets: [[String]] = Array(repeating: [], count: updated.count)
        for seg in segments {
            let trimmed = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let midpoint = (seg.t0 + seg.t1) / 2
            var bestIndex = 0
            var bestDistance = Int.max
            for (idx, frame) in updated.enumerated() {
                let dist = abs(frame.t - midpoint)
                if dist < bestDistance {
                    bestDistance = dist
                    bestIndex = idx
                }
            }
            buckets[bestIndex].append(trimmed)
        }

        for idx in updated.indices {
            let joined = buckets[idx].joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                updated[idx].said = joined
            }
        }
        return updated
    }
}
