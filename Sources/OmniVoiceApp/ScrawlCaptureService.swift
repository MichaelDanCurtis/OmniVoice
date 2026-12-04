import Accelerate
import AppKit
import CoreGraphics
import Foundation
import OmniVoiceCore
import OSLog
@preconcurrency import ScreenCaptureKit

@MainActor
final class ScrawlCaptureService: ObservableObject {
    @Published private(set) var isCapturing = false
    @Published private(set) var isPacking = false
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var keyframeCount: Int = 0
    @Published private(set) var micLevel: Float = 0
    @Published var isDrawMode = false
    @Published var isModifierDrawActive = false
    @Published private(set) var markupModifier: ScrawlMarkupModifier = .shift
    @Published private(set) var lastErrorMessage: String?

    private let logger = Logger(subsystem: "com.omnicadence.app", category: "ScrawlCapture")
    private let audioCapture = AudioCaptureService()
    private let overlayController = ScrawlInkOverlayController()

    private var activeSelection: ScrawlCaptureSelection?
    private var startDate: Date?
    private var rawKeyframes: [ScrawlRawKeyframe] = []
    private var events: [ScrawlEvent] = []
    private var pendingMarkStrokes: [ScrawlInkStroke] = []

    private var clockTimer: Timer?
    private var markDebounceTask: Task<Void, Never>?
    private var globalClickMonitor: Any?
    private var escapeMonitor: Any?
    private var cachedContentFilter: SCContentFilter?
    private var cachedStreamConfig: SCStreamConfiguration?
    private var audioStartTask: Task<Void, Never>?

    var onFinishAndPresentHUD: ((ScrawlMemoryItem) -> Void)?
    var onCancelCapture: (() -> Void)?

    /// Returns true if macOS Screen Recording permission is currently granted.
    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Prompts macOS Screen Recording permission if not yet granted.
    @discardableResult
    static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    func startCapture(
        selection: ScrawlCaptureSelection,
        microphoneUID: String?,
        transcriber: @escaping @Sendable ([Float]) async -> String,
        capturesDirectory: URL,
        markupModifier: ScrawlMarkupModifier = .shift
    ) {
        guard !isCapturing, !isPacking else { return }
        lastErrorMessage = nil

        if !Self.hasScreenRecordingPermission() {
            _ = Self.requestScreenRecordingPermission()
            lastErrorMessage = "Enable Screen Recording for OmniCadence in System Settings → Privacy & Security → Screen Recording."
            return
        }

        activeSelection = selection
        cachedContentFilter = nil
        cachedStreamConfig = nil
        startDate = Date()
        rawKeyframes = []
        events = []
        pendingMarkStrokes = []
        elapsedSeconds = 0
        keyframeCount = 0
        isDrawMode = false
        isModifierDrawActive = false
        self.markupModifier = markupModifier
        isCapturing = true

        // Start mic recording off MainActor using the user's selected microphone
        audioCapture.onLevel = { [weak self] level in
            Task { @MainActor [weak self] in
                self?.micLevel = level
            }
        }
        audioStartTask?.cancel()
        let capture = audioCapture
        audioStartTask = Task { [weak self] in
            do {
                _ = try await capture.startAsync(deviceUID: microphoneUID, retainSamples: true)
            } catch {
                await MainActor.run { [weak self] in
                    self?.logger.error("Scrawl mic capture failed to start: \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        // Show red-ink overlay + compact recording pill
        overlayController.onToggleDrawMode = { [weak self] enabled in
            self?.isDrawMode = enabled
        }
        overlayController.onModifierDrawChanged = { [weak self] active in
            self?.isModifierDrawActive = active
        }
        overlayController.onStrokeCompleted = { [weak self] stroke in
            self?.handleCompletedStroke(stroke)
        }
        overlayController.onFlagKeyframe = { [weak self] in
            self?.captureKeyframe(reason: "flag", eventDescription: "flagged moment", cursorNorm: nil, flagged: true)
        }
        overlayController.onClearInk = { [weak self] in
            self?.pendingMarkStrokes.removeAll()
        }
        overlayController.onCancel = { [weak self] in
            self?.cancelCapture()
        }
        overlayController.onStop = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.stopAndPack(transcriber: transcriber, capturesDirectory: capturesDirectory)
            }
        }
        overlayController.show(for: selection, service: self, markupModifier: markupModifier)

        // Elapsed timer
        clockTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.startDate else { return }
                self.elapsedSeconds = Date().timeIntervalSince(start)
            }
        }

        // Global click monitor (records normalized clicks inside capture frame + flashes red ripple)
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            let screenLoc = NSEvent.mouseLocation
            let isRight = event.type == .rightMouseDown
            Task { @MainActor [weak self] in
                self?.handleGlobalClick(atAppKitLocation: screenLoc, isRightClick: isRight)
            }
        }

        // Escape cancels active capture
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                Task { @MainActor [weak self] in
                    self?.cancelCapture()
                }
            }
        }

        // Capture opening keyframe immediately
        captureKeyframe(reason: "start", eventDescription: "capture started", cursorNorm: nil, flagged: false)
    }

    func cancelCapture() {
        audioStartTask?.cancel()
        audioStartTask = nil
        teardownMonitorsAndOverlay()
        let capture = audioCapture
        Task.detached(priority: .utility) {
            capture.stop()
        }
        isCapturing = false
        isPacking = false
        rawKeyframes.removeAll()
        events.removeAll()
        pendingMarkStrokes.removeAll()
        cachedContentFilter = nil
        cachedStreamConfig = nil
        activeSelection = nil
        startDate = nil
        onCancelCapture?()
    }

    func stopAndPack(
        transcriber: @escaping @Sendable ([Float]) async -> String,
        capturesDirectory: URL
    ) async {
        guard isCapturing, !isPacking else { return }
        isCapturing = false
        isPacking = true

        // Flush any pending drawn strokes as a final marked keyframe before stopping
        if !pendingMarkStrokes.isEmpty {
            await captureKeyframeNow(
                reason: "mark",
                eventDescription: describeMarks(pendingMarkStrokes),
                cursorNorm: nil,
                flagged: false,
                strokes: pendingMarkStrokes
            )
            pendingMarkStrokes.removeAll()
        }

        let selection = activeSelection
        let start = startDate ?? Date()
        let durationMs = max(250, Int((Date().timeIntervalSince(start) * 1000.0).rounded()))

        audioStartTask?.cancel()
        audioStartTask = nil
        teardownMonitorsAndOverlay()

        let capture = audioCapture
        let (wavData, samples16kHz): (Data, [Float]) = await Task.detached(priority: .userInitiated) {
            do {
                let captured = try capture.stopCapturingAudio(encodeWAV: true)
                return (captured.wavData, captured.samples16kHz)
            } catch {
                return (Data(), [])
            }
        }.value

        guard let selection else {
            isPacking = false
            return
        }

        // Ensure at least one frame exists
        if rawKeyframes.isEmpty, let fallback = await grabCurrentFrameImage(for: selection) {
            rawKeyframes.append(
                ScrawlRawKeyframe(
                    index: 1,
                    timestampMs: 0,
                    reason: "start",
                    eventDescription: "captured screen",
                    baseImage: fallback
                )
            )
        }

        let capturedFrames = rawKeyframes
        let capturedEvents = events

        // Transcribe audio using OmniCadence's warm Parakeet CoreML ANE (sliced by keyframe windows when multiple frames exist)
        let transcript = await transcribeCapturedAudio(
            samples16kHz: samples16kHz,
            durationMs: durationMs,
            keyframes: capturedFrames,
            transcriber: transcriber
        )

        let target = ScrawlTarget(
            mode: selection.mode.rawValue,
            app: selection.appName,
            bundleId: selection.bundleID,
            windowTitle: selection.windowTitle,
            windowId: selection.windowID.map { Int($0) },
            displayId: Int(selection.displayID),
            frame: ScrawlRect(
                x: Double(selection.quartzFrame.origin.x),
                y: Double(selection.quartzFrame.origin.y),
                width: Double(selection.quartzFrame.width),
                height: Double(selection.quartzFrame.height),
                scale: Double(selection.scale)
            )
        )

        let memory: ScrawlMemoryItem? = await Task.detached(priority: .userInitiated) {
            do {
                return try ScrawlBundleWriter.writeBundle(
                    capturesDirectory: capturesDirectory,
                    createdAt: Date(),
                    durationMs: durationMs,
                    target: target,
                    rawKeyframes: capturedFrames,
                    events: capturedEvents,
                    transcript: transcript,
                    wavAudioData: wavData.isEmpty ? nil : wavData
                )
            } catch {
                return nil
            }
        }.value

        rawKeyframes.removeAll()
        events.removeAll()
        cachedContentFilter = nil
        cachedStreamConfig = nil
        activeSelection = nil
        startDate = nil
        isPacking = false

        if let memory {
            onFinishAndPresentHUD?(memory)
        } else {
            lastErrorMessage = "Failed to save .scrawl bundle to \(capturesDirectory.path)."
        }
    }

    private func teardownMonitorsAndOverlay() {
        markDebounceTask?.cancel()
        markDebounceTask = nil
        clockTimer?.invalidate()
        clockTimer = nil
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
        overlayController.close()
    }

    private func handleGlobalClick(atAppKitLocation point: CGPoint, isRightClick: Bool) {
        guard isCapturing, !isDrawMode, let selection = activeSelection else { return }
        guard selection.appKitFrame.contains(point) else { return }

        let normX = Double((point.x - selection.appKitFrame.minX) / max(selection.appKitFrame.width, 1))
        let normY = Double(1.0 - ((point.y - selection.appKitFrame.minY) / max(selection.appKitFrame.height, 1)))
        let norm = ScrawlNormalizedPoint(x: normX, y: normY)

        let ts = currentElapsedMs()
        events.append(ScrawlEvent(kind: "click", t: ts, x: norm.x, y: norm.y, button: isRightClick ? "right" : "left"))
        overlayController.flashClickRipple(normalizedPoint: norm)

        // Flush any existing marks onto this click or clear old ink on click
        let desc = String(format: "clicked (x %.2f, y %.2f)", norm.x, norm.y)
        captureKeyframe(reason: "click", eventDescription: desc, cursorNorm: norm, flagged: false)
    }

    private func handleCompletedStroke(_ stroke: ScrawlInkStroke) {
        pendingMarkStrokes.append(stroke)
        markDebounceTask?.cancel()
        markDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 650_000_000)
            guard let self, !Task.isCancelled, self.isCapturing, !self.pendingMarkStrokes.isEmpty else { return }
            let strokesToCommit = self.pendingMarkStrokes
            self.pendingMarkStrokes.removeAll()
            let desc = self.describeMarks(strokesToCommit)
            await self.captureKeyframeNow(
                reason: "mark",
                eventDescription: desc,
                cursorNorm: nil,
                flagged: false,
                strokes: strokesToCommit
            )
            // Keep ink visible briefly on live overlay, then clear for next mark
            self.overlayController.clearInk()
        }
    }

    private func captureKeyframe(
        reason: String,
        eventDescription: String?,
        cursorNorm: ScrawlNormalizedPoint?,
        flagged: Bool
    ) {
        let currentStrokes = overlayController.currentStrokes()
        Task { @MainActor [weak self] in
            await self?.captureKeyframeNow(
                reason: reason,
                eventDescription: eventDescription,
                cursorNorm: cursorNorm,
                flagged: flagged,
                strokes: currentStrokes
            )
        }
    }

    private func captureKeyframeNow(
        reason: String,
        eventDescription: String?,
        cursorNorm: ScrawlNormalizedPoint?,
        flagged: Bool,
        strokes: [ScrawlInkStroke]
    ) async {
        guard let selection = activeSelection else { return }
        guard let image = await grabCurrentFrameImage(for: selection) else { return }
        let ts = currentElapsedMs()
        let nextIndex = rawKeyframes.count + 1
        rawKeyframes.append(
            ScrawlRawKeyframe(
                index: nextIndex,
                timestampMs: ts,
                reason: reason,
                eventDescription: eventDescription,
                cursorNorm: cursorNorm,
                flagged: flagged,
                strokes: strokes,
                baseImage: image
            )
        )
        keyframeCount = rawKeyframes.count
    }

    private func grabCurrentFrameImage(for selection: ScrawlCaptureSelection) async -> CGImage? {
        if let filter = cachedContentFilter, let config = cachedStreamConfig {
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                return image
            }
            cachedContentFilter = nil
            cachedStreamConfig = nil
        }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ownBundleID = Bundle.main.bundleIdentifier
            let excludedApps = content.applications.filter { $0.bundleIdentifier == ownBundleID }

            let filter: SCContentFilter
            let config = SCStreamConfiguration()
            config.showsCursor = false
            config.capturesAudio = false

            if selection.mode == .window,
               let targetWindowID = selection.windowID,
               let scWindow = content.windows.first(where: { $0.windowID == targetWindowID }) {
                filter = SCContentFilter(desktopIndependentWindow: scWindow)
                config.width = max(320, Int((scWindow.frame.width * selection.scale).rounded()))
                config.height = max(200, Int((scWindow.frame.height * selection.scale).rounded()))
                cachedContentFilter = filter
                cachedStreamConfig = config
                return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            }

            guard let display = content.displays.first(where: { $0.displayID == selection.displayID })
                ?? content.displays.first else {
                return nil
            }

            filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])
            let scale = max(1.0, selection.scale)

            if selection.mode == .area {
                // Convert global quartz selection rect into display-local sourceRect
                let displayBounds = CGDisplayBounds(display.displayID)
                let localRect = CGRect(
                    x: selection.quartzFrame.origin.x - displayBounds.origin.x,
                    y: selection.quartzFrame.origin.y - displayBounds.origin.y,
                    width: selection.quartzFrame.width,
                    height: selection.quartzFrame.height
                ).intersection(CGRect(origin: .zero, size: displayBounds.size))
                guard !localRect.isNull, localRect.width >= 16, localRect.height >= 16 else { return nil }
                config.sourceRect = localRect
                config.width = max(160, Int((localRect.width * scale).rounded()))
                config.height = max(120, Int((localRect.height * scale).rounded()))
            } else {
                config.width = max(320, Int((Double(display.width) * Double(scale)).rounded()))
                config.height = max(200, Int((Double(display.height) * Double(scale)).rounded()))
            }

            cachedContentFilter = filter
            cachedStreamConfig = config
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            logger.error("ScreenCaptureKit frame grab failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func transcribeCapturedAudio(
        samples16kHz: [Float],
        durationMs: Int,
        keyframes: [ScrawlRawKeyframe],
        transcriber: @escaping @Sendable ([Float]) async -> String
    ) async -> ScrawlTranscript? {
        guard samples16kHz.count >= 2_400 else { return nil }

        // If 1 keyframe, transcribe the entire clip in one ANE call.
        if keyframes.count <= 1 {
            let text = await transcriber(samples16kHz).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            return ScrawlTranscript(
                source: "omnicadence-ane",
                model: "Parakeet TDT v3",
                text: text,
                segments: [ScrawlTranscriptSegment(t0: 0, t1: durationMs, text: text)]
            )
        }

        // Partition audio into windows centered around each keyframe so each #N frame gets its exact spoken words.
        var segments: [ScrawlTranscriptSegment] = []
        var fullParts: [String] = []
        let totalSamples = samples16kHz.count

        for i in keyframes.indices {
            let tStartMs: Int
            if i == 0 {
                tStartMs = 0
            } else {
                tStartMs = (keyframes[i - 1].timestampMs + keyframes[i].timestampMs) / 2
            }
            let tEndMs: Int
            if i == keyframes.count - 1 {
                tEndMs = durationMs
            } else {
                tEndMs = (keyframes[i].timestampMs + keyframes[i + 1].timestampMs) / 2
            }

            let startIdx = min(totalSamples, max(0, Int((Double(tStartMs) / 1000.0) * 16_000.0)))
            let endIdx = min(totalSamples, max(startIdx, Int((Double(tEndMs) / 1000.0) * 16_000.0)))
            let sliceCount = endIdx - startIdx
            guard sliceCount >= 2_400 else { continue }

            var slicePeak: Float = 0
            samples16kHz.withUnsafeBufferPointer { buf in
                if let base = buf.baseAddress {
                    vDSP_maxmgv(base.advanced(by: startIdx), 1, &slicePeak, vDSP_Length(sliceCount))
                }
            }
            guard slicePeak >= 0.012 else { continue }

            let slice = Array(samples16kHz[startIdx..<endIdx])
            let text = await transcriber(slice).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                segments.append(ScrawlTranscriptSegment(t0: tStartMs, t1: tEndMs, text: text))
                fullParts.append(text)
            }
        }

        let fullText = fullParts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return nil }
        return ScrawlTranscript(
            source: "omnicadence-ane",
            model: "Parakeet TDT v3",
            text: fullText,
            segments: segments
        )
    }

    private func currentElapsedMs() -> Int {
        guard let startDate else { return 0 }
        return max(0, Int((Date().timeIntervalSince(startDate) * 1000.0).rounded()))
    }

    private func describeMarks(_ strokes: [ScrawlInkStroke]) -> String {
        let allPoints = strokes.flatMap(\.points)
        guard let minX = allPoints.map(\.x).min(),
              let maxX = allPoints.map(\.x).max(),
              let minY = allPoints.map(\.y).min(),
              let maxY = allPoints.map(\.y).max() else {
            return "marked screen"
        }
        let strokeSuffix = strokes.count > 1 ? " (\(strokes.count) strokes)" : ""
        return String(format: "marked region x %.2f–%.2f, y %.2f–%.2f%@", minX, maxX, minY, maxY, strokeSuffix)
    }
}
