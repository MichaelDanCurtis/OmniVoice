import AppKit
import Carbon.HIToolbox
import OmniVoiceCore
import OSLog

@MainActor
enum ScrawlPasteService {
    private static let logger = Logger(subsystem: "com.omnicadence.app", category: "ScrawlPaste")

    /// Copies the Scrawl summary (and contact-sheet file URL if available) to the clipboard without pasting.
    static func copyToClipboard(item: ScrawlMemoryItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.summaryText, forType: .string)
    }

    /// Pastes the Scrawl capture directly into the target app/field that was active before the Quick HUD opened.
    /// When `includeContactSheet` is true and `contact-sheet.png` exists, pastes the image first and then
    /// pastes `summary.md` text so rich chat apps (Antigravity, Slack, VS Code, browsers) attach the image
    /// AND keep the full timestamped summary text.
    static func pasteHere(
        item: ScrawlMemoryItem,
        targetApplication: NSRunningApplication?,
        focusedElement: AXUIElement?,
        includeContactSheet: Bool
    ) async {
        // Restore focus to the exact target app and text element
        if let app = targetApplication,
           app.bundleIdentifier != Bundle.main.bundleIdentifier {
            app.activate()
            try? await Task.sleep(nanoseconds: 90_000_000)
        }
        if let focusedElement {
            _ = AXUIElementSetAttributeValue(focusedElement, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        let pasteboard = NSPasteboard.general
        let previousString = pasteboard.string(forType: .string)
        let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

        // Step 1: If enabled & contact-sheet.png exists, paste the PNG image so rich composers attach it
        if includeContactSheet,
           let contactURL = item.contactSheetURL,
           let pngData = try? Data(contentsOf: contactURL),
           !pngData.isEmpty {
            pasteboard.clearContents()
            let pbItem = NSPasteboardItem()
            pbItem.setData(pngData, forType: .png)
            pbItem.setData(Data(), forType: transientType)
            pasteboard.writeObjects([pbItem])
            postCommandV()
            logger.info("Posted contact-sheet.png paste for \(item.id, privacy: .public)")
            try? await Task.sleep(nanoseconds: 220_000_000)
        }

        // Step 2: Paste the exact Scrawl summary.md text
        pasteboard.clearContents()
        let textItem = NSPasteboardItem()
        textItem.setString(item.summaryText, forType: .string)
        textItem.setData(Data(), forType: transientType)
        pasteboard.writeObjects([textItem])
        let changeCountAfterWrite = pasteboard.changeCount
        postCommandV()
        logger.info("Posted summary.md paste for \(item.id, privacy: .public)")

        // Restore the user's previous text clipboard after the target app consumes Cmd+V.
        if let previousString {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if pasteboard.changeCount == changeCountAfterWrite {
                pasteboard.clearContents()
                pasteboard.setString(previousString, forType: .string)
            }
        }
    }

    private static func postCommandV() {
        guard let source = CGEventSource(stateID: .privateState) else { return }
        let vKey = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) else {
            return
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cgAnnotatedSessionEventTap)
        keyUp.post(tap: .cgAnnotatedSessionEventTap)
    }
}
