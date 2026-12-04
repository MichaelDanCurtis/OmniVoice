import AppKit
import CoreGraphics
import Foundation
import OmniVoiceCore
import ScreenCaptureKit

/// Captures a compact JPEG snapshot of the main display for Screen-Aware Meeting
/// Co-Pilot answers. Automatically excludes OmniCadence's own stealth panels.
enum MeetingScreenCaptureHelper {
    struct CapturedDisplaySnapshot: Sendable {
        let attachment: AIChatAttachment
        let screenFrame: CGRect
        let pixelWidth: Int
        let pixelHeight: Int
    }

    static func captureMainDisplayAttachment() async -> AIChatAttachment? {
        await captureActiveDisplaySnapshot(title: "Active Screen", description: "Live screen snapshot during meeting")?.attachment
    }

    /// Captures the display containing the current mouse/active window (excluding OmniCadence's
    /// own overlays) along with its Quartz screen coordinate frame so vision-assisted Command Mode
    /// can map normalized `(nx, ny)` coordinates directly to real macOS screen points.
    static func captureActiveDisplaySnapshot(
        title: String = "Active Screen",
        description: String = "Live macOS desktop screenshot for Command Mode visual verification"
    ) async -> CapturedDisplaySnapshot? {
        guard #available(macOS 14.0, *) else { return nil }
        guard CGPreflightScreenCaptureAccess() else { return nil }
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let targetDisplay: SCDisplay?
            if let mouseLoc = CGEvent(source: nil)?.location,
               let matching = content.displays.first(where: { $0.frame.contains(mouseLoc) }) {
                targetDisplay = matching
            } else {
                targetDisplay = content.displays.first
            }
            guard let display = targetDisplay else { return nil }

            let ownBundleID = Bundle.main.bundleIdentifier
            let excludedApps = content.applications.filter { app in
                guard let ownBundleID else { return false }
                return app.bundleIdentifier == ownBundleID
            }
            let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

            let config = SCStreamConfiguration()
            let maxWidth = 1280
            let scale = min(1.0, Double(maxWidth) / Double(max(display.width, 1)))
            let outWidth = max(320, Int((Double(display.width) * scale).rounded()))
            let outHeight = max(200, Int((Double(display.height) * scale).rounded()))
            config.width = outWidth
            config.height = outHeight
            config.showsCursor = false

            let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            let rep = NSBitmapImageRep(cgImage: cgImage)
            guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.72]) else {
                return nil
            }
            let dataURL = "data:image/jpeg;base64,\(jpegData.base64EncodedString())"
            let attachment = AIChatAttachment(
                kind: .image,
                title: title,
                text: description,
                mimeType: "image/jpeg",
                dataURL: dataURL
            )
            return CapturedDisplaySnapshot(
                attachment: attachment,
                screenFrame: display.frame,
                pixelWidth: outWidth,
                pixelHeight: outHeight
            )
        } catch {
            return nil
        }
    }
}
