import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OmniVoiceCore

/// Native in-process macOS Computer-Use Driver built directly into OmniCadence.
/// Uses macOS Accessibility (`AXUIElement`) for structured UI-element discovery &
/// `AXPress` invocation, `CGEvent` (`.privateState`) for mouse/keyboard/scroll input,
/// and `NSWorkspace` for app & URL launching — zero external MCP subprocesses, zero freezes.
@MainActor
final class NativeComputerUseDriver {
    struct AccessibleNode: Identifiable {
        let id: String              // e.g. "e1", "e2", ...
        let role: String            // e.g. "AXButton", "AXTextField", "AXLink"
        let label: String
        let frame: CGRect?
        let center: CGPoint?
        let element: AXUIElement
    }

    /// Invoked whenever Command Mode clicks a UI element or screen coordinate, passing
    /// the Accessibility-space screen `CGRect` and label so the HUD can flash a Ghost Ring.
    var onVisualTarget: ((CGRect, String) -> Void)?
    /// Optional hook wired by `CommandModeController` so Command Mode can trigger saved Voice Flows by name.
    var onRunVoiceFlow: ((String, String) async -> String)?

    struct ToolDescriptor {
        let name: String
        let description: String
        let schema: String
    }

    static let toolDescriptors: [ToolDescriptor] = [
        ToolDescriptor(name: "open_app", description: "Launch or focus a macOS app by name", schema: #"{"name": "Safari"}"#),
        ToolDescriptor(name: "open_url", description: "Open a URL in the default browser", schema: #"{"url": "https://example.com"}"#),
        ToolDescriptor(name: "click_element", description: "Click an interactive UI element by its element ID (e.g. e1) or visible label", schema: #"{"id": "e1", "label": "Send"}"#),
        ToolDescriptor(name: "click_at", description: "Click exact screen coordinates (x, y) OR normalized screenshot coordinates (nx, ny in 0.0..1.0 where 0,0 is top-left)", schema: #"{"x": 500, "y": 300, "nx": 0.5, "ny": 0.25, "double": false, "right": false}"#),
        ToolDescriptor(name: "type_text", description: "Type text at the current cursor", schema: #"{"text": "hello", "press_enter": false}"#),
        ToolDescriptor(name: "press_key", description: "Press a key or keyboard shortcut", schema: #"{"key": "l", "modifiers": ["cmd"]}"#),
        ToolDescriptor(name: "scroll", description: "Scroll up, down, left, or right", schema: #"{"direction": "down", "amount": 6}"#),
        ToolDescriptor(name: "run_voice_flow", description: "Run a saved OmniCadence Voice Flow by name (optionally with trailing input)", schema: #"{"name": "File a Bug", "input": "login button clipped"}"#),
        ToolDescriptor(name: "wait", description: "Pause briefly (seconds, max 3)", schema: #"{"seconds": 0.6}"#),
    ]

    static var toolsPromptSummary: String {
        toolDescriptors.map { "- \($0.name): \($0.description) | args: \($0.schema)" }.joined(separator: "\n")
    }

    private var lastNodes: [String: AccessibleNode] = [:]
    /// Quartz display frame of the most recent vision screenshot (used to map normalized `nx`/`ny` clicks).
    var lastVisionScreenFrame: CGRect?

    var isAccessibilityReady: Bool {
        AXIsProcessTrusted()
    }

    /// Captures a compact accessibility tree of the frontmost app's focused window
    /// (up to 65 interactive elements) plus the list of visible running apps.
    func captureDesktopState() -> (summary: String, nodes: [AccessibleNode]) {
        lastNodes.removeAll()
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontName = frontApp?.localizedName ?? "Unknown"
        let runningNames = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.localizedName)
            .prefix(16)
            .joined(separator: ", ")

        var lines: [String] = [
            "Frontmost app: \(frontName)",
            "Running apps: \(runningNames)",
        ]

        guard AXIsProcessTrusted(), let pid = frontApp?.processIdentifier else {
            lines.append("Accessibility elements: (grant Accessibility permission to inspect buttons/fields)")
            return (lines.joined(separator: "\n"), [])
        }

        let appElement = AXUIElementCreateApplication(pid)
        var focusedWindowRef: CFTypeRef?
        let rootElement: AXUIElement
        if AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindowRef) == .success,
           let win = AXSafeCast.element(focusedWindowRef) {
            rootElement = win
            if let winTitle = Self.stringAttribute(kAXTitleAttribute, of: rootElement), !winTitle.isEmpty {
                lines.append("Focused window: \(winTitle)")
            }
            if let winFrame = Self.elementBounds(of: rootElement) {
                lines.append("Focused window frame: x=\(Int(winFrame.origin.x)) y=\(Int(winFrame.origin.y)) w=\(Int(winFrame.width)) h=\(Int(winFrame.height))")
            }
        } else {
            rootElement = appElement
        }
        if let mainBounds = CGDisplayBounds(CGMainDisplayID()) as CGRect? {
            lines.append("Primary display bounds: \(Int(mainBounds.width))x\(Int(mainBounds.height))")
        }

        var collected: [AccessibleNode] = []
        Self.collectInteractiveNodes(from: rootElement, depth: 0, maxDepth: 14, maxNodes: 100, into: &collected)
        for node in collected {
            lastNodes[node.id] = node
        }

        if !collected.isEmpty {
            lines.append("Interactive UI elements:")
            for node in collected {
                let coords: String
                if let pt = node.center {
                    coords = " @(\(Int(pt.x)),\(Int(pt.y)))"
                } else {
                    coords = ""
                }
                lines.append("  [\(node.id)] \(node.role) \"\(node.label)\"\(coords)")
            }
        }

        return (lines.joined(separator: "\n"), collected)
    }

    func execute(tool: String, arguments: [String: Any]) async throws -> String {
        switch tool.lowercased() {
        case "open_app", "switch_app", "launch_app":
            let name = (arguments["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return "Missing app name" }
            return try await openApp(named: name)

        case "open_url":
            var raw = (arguments["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return "Missing URL" }
            if !raw.contains("://") {
                raw = "https://\(raw)"
            }
            guard let url = URL(string: raw) else { return "Invalid URL: \(raw)" }
            NSWorkspace.shared.open(url)
            return "Opened \(raw)"

        case "click_element":
            let elementID = (arguments["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (arguments["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return clickElement(id: elementID, label: label)

        case "click_at", "click":
            let isDouble = (arguments["double"] as? Bool) ?? false
            let isRight = (arguments["right"] as? Bool) ?? false
            let point: CGPoint
            if let nx = Self.doubleValue(arguments["nx"]),
               let ny = Self.doubleValue(arguments["ny"]) {
                let frame = lastVisionScreenFrame ?? CGDisplayBounds(CGMainDisplayID())
                let clampedX = min(max(nx, 0.0), 1.0)
                let clampedY = min(max(ny, 0.0), 1.0)
                point = CGPoint(
                    x: frame.origin.x + frame.width * clampedX,
                    y: frame.origin.y + frame.height * clampedY
                )
            } else {
                let x = Self.doubleValue(arguments["x"]) ?? 0
                let y = Self.doubleValue(arguments["y"]) ?? 0
                point = CGPoint(x: x, y: y)
            }
            onVisualTarget?(CGRect(x: point.x - 18, y: point.y - 18, width: 36, height: 36), "Click")
            postMouseClick(at: point, rightButton: isRight, clickCount: isDouble ? 2 : 1)
            return "Clicked (\(Int(point.x)), \(Int(point.y)))"

        case "type_text", "type":
            let text = (arguments["text"] as? String) ?? ""
            let pressEnter = (arguments["press_enter"] as? Bool) ?? false
            guard !text.isEmpty else { return "Nothing to type" }
            postUnicodeString(text)
            if pressEnter {
                try? await Task.sleep(for: .milliseconds(40))
                postKey(keyName: "enter", modifiers: [])
            }
            return "Typed “\(String(text.prefix(40)))”"

        case "press_key", "hotkey":
            let key = (arguments["key"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let modifiers = (arguments["modifiers"] as? [String]) ?? []
            guard !key.isEmpty else { return "Missing key" }
            postKey(keyName: key, modifiers: modifiers)
            let desc = modifiers.isEmpty ? key : "\(modifiers.joined(separator: "+"))+\(key)"
            return "Pressed \(desc)"

        case "scroll":
            let dir = (arguments["direction"] as? String ?? "down").lowercased()
            let amount = Int(Self.doubleValue(arguments["amount"]) ?? 6)
            postScroll(direction: dir, amount: max(1, min(amount, 30)))
            return "Scrolled \(dir)"

        case "run_voice_flow":
            let name = (arguments["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let input = (arguments["input"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return "Missing Voice Flow name" }
            if let handler = onRunVoiceFlow {
                return await handler(name, input)
            }
            return "Voice Flow runner not attached"

        case "wait":
            let seconds = min(max(Self.doubleValue(arguments["seconds"]) ?? 0.5, 0.1), 3.0)
            try? await Task.sleep(for: .seconds(seconds))
            return "Waited \(String(format: "%.1fs", seconds))"

        default:
            return "Unknown tool: \(tool)"
        }
    }

    // MARK: - Actions

    private func openApp(named name: String) async throws -> String {
        let aliases: [String: String] = [
            "chrome": "Google Chrome",
            "google chrome": "Google Chrome",
            "vscode": "Visual Studio Code",
            "vs code": "Visual Studio Code",
            "code": "Visual Studio Code",
            "teams": "Microsoft Teams",
            "settings": "System Settings",
            "system preferences": "System Settings",
            "mail": "Mail",
            "messages": "Messages",
            "calendar": "Calendar",
            "notes": "Notes",
            "music": "Music",
            "terminal": "Terminal",
            "finder": "Finder",
            "slack": "Slack",
            "safari": "Safari",
            "fuego": "Fuego Desktop",
            "ember": "Ember",
        ]
        let resolvedName = aliases[name.lowercased()] ?? name
        let lower = resolvedName.lowercased()

        // 1. Check regular GUI running apps first (never accidentally activate Helper daemons!)
        let regularApps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if let running = regularApps.first(where: { ($0.localizedName ?? "").lowercased() == lower })
            ?? regularApps.first(where: { ($0.localizedName ?? "").lowercased().contains(lower) }) {
            running.activate(options: [.activateAllWindows])
            return "Switched to \(running.localizedName ?? resolvedName)"
        }

        // 1b. Check ~/Applications and /Applications directly (handles user-installed apps like ~/Applications/Ember.app)
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let directCandidates = [
            "\(home)/Applications/\(resolvedName).app",
            "/Applications/\(resolvedName).app",
        ]
        if let bundlePath = directCandidates.first(where: { fm.fileExists(atPath: $0) }) {
            let openConfig = NSWorkspace.OpenConfiguration()
            openConfig.activates = true
            _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: bundlePath), configuration: openConfig)
            return "Opened \(resolvedName)"
        }

        // 2. Fall back to macOS `open -a` off the MainActor so UI never stalls
        let status: Int32 = try await Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            proc.arguments = ["-a", resolvedName]
            proc.standardOutput = FileHandle.nullDevice
            proc.standardError = FileHandle.nullDevice
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        }.value
        if status == 0 {
            return "Opened \(resolvedName)"
        }
        return "Could not find app “\(resolvedName)”"
    }

    private func clickElement(id: String, label: String) -> String {
        var matched: AccessibleNode?
        if !id.isEmpty, let byID = lastNodes[id] {
            matched = byID
        }
        if matched == nil, !label.isEmpty {
            let lower = label.lowercased()
            matched = lastNodes.values.first(where: { $0.label.lowercased() == lower })
                ?? lastNodes.values.first(where: { $0.label.lowercased().contains(lower) })
            if matched == nil {
                let allLabels = lastNodes.values.map(\.label)
                if let fuzzyLabel = NativeDesktopFastPath.matchAccessibleLabel(label, availableLabels: allLabels) {
                    matched = lastNodes.values.first(where: { $0.label == fuzzyLabel })
                }
            }
        }
        guard let node = matched else {
            return "Could not find UI element “\(label.isEmpty ? id : label)”"
        }

        if let rect = node.frame {
            onVisualTarget?(rect, node.label)
        } else if let center = node.center {
            onVisualTarget?(CGRect(x: center.x - 18, y: center.y - 18, width: 36, height: 36), node.label)
        }

        // Action Ladder: prefer AXPress first (works cleanly without moving cursor),
        // then fall back to exact center-point CGEvent click.
        if AXUIElementPerformAction(node.element, kAXPressAction as CFString) == .success {
            return "Clicked “\(node.label)”"
        }
        if let center = node.center {
            postMouseClick(at: center, rightButton: false, clickCount: 1)
            return "Clicked “\(node.label)” at (\(Int(center.x)), \(Int(center.y)))"
        }
        return "Element “\(node.label)” could not be clicked"
    }

    private func postMouseClick(at point: CGPoint, rightButton: Bool, clickCount: Int) {
        let source = CGEventSource(stateID: .privateState)
        let downType: CGEventType = rightButton ? .rightMouseDown : .leftMouseDown
        let upType: CGEventType = rightButton ? .rightMouseUp : .leftMouseUp
        let button: CGMouseButton = rightButton ? .right : .left

        for clickNum in 1...max(1, clickCount) {
            if let down = CGEvent(mouseEventSource: source, mouseType: downType, mouseCursorPosition: point, mouseButton: button),
               let up = CGEvent(mouseEventSource: source, mouseType: upType, mouseCursorPosition: point, mouseButton: button) {
                down.setIntegerValueField(.mouseEventClickState, value: Int64(clickNum))
                up.setIntegerValueField(.mouseEventClickState, value: Int64(clickNum))
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    private func postUnicodeString(_ text: String) {
        let source = CGEventSource(stateID: .privateState)
        for unit in text.utf16 {
            var char = UniChar(unit)
            guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else {
                continue
            }
            down.flags = []
            up.flags = []
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &char)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func postKey(keyName: String, modifiers: [String]) {
        guard let keyCode = Self.virtualKeyCode(for: keyName) else { return }
        var flags: CGEventFlags = []
        for mod in modifiers.map({ $0.lowercased() }) {
            switch mod {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: break
            }
        }
        let source = CGEventSource(stateID: .privateState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func postScroll(direction: String, amount: Int) {
        let source = CGEventSource(stateID: .privateState)
        let vertical: Int32
        let horizontal: Int32
        switch direction {
        case "up": (vertical, horizontal) = (Int32(amount), 0)
        case "down": (vertical, horizontal) = (Int32(-amount), 0)
        case "left": (vertical, horizontal) = (0, Int32(amount))
        case "right": (vertical, horizontal) = (0, Int32(-amount))
        default: (vertical, horizontal) = (Int32(-amount), 0)
        }
        if let event = CGEvent(
            scrollWheelEvent2Source: source,
            units: .line,
            wheelCount: 2,
            wheel1: vertical,
            wheel2: horizontal,
            wheel3: 0
        ) {
            event.post(tap: .cghidEventTap)
        }
    }

    // MARK: - Accessibility Tree Walking

    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXSearchField",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox",
        "AXMenuItem", "AXMenuButton", "AXTab", "AXRow",
    ]

    private static func collectInteractiveNodes(
        from element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        maxNodes: Int,
        into results: inout [AccessibleNode]
    ) {
        guard depth <= maxDepth, results.count < maxNodes else { return }

        let role = stringAttribute(kAXRoleAttribute, of: element) ?? ""
        if interactiveRoles.contains(role) {
            let label = bestLabel(for: element)
            if !label.isEmpty {
                let id = "e\(results.count + 1)"
                let rect = elementBounds(of: element)
                let center = rect.map { CGPoint(x: $0.midX, y: $0.midY) }
                results.append(
                    AccessibleNode(
                        id: id,
                        role: role.replacingOccurrences(of: "AX", with: ""),
                        label: String(label.prefix(64)),
                        frame: rect,
                        center: center,
                        element: element
                    )
                )
            }
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }
        for child in children.prefix(40) {
            if results.count >= maxNodes { break }
            collectInteractiveNodes(from: child, depth: depth + 1, maxDepth: maxDepth, maxNodes: maxNodes, into: &results)
        }
    }

    private static func bestLabel(for element: AXUIElement) -> String {
        for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute, kAXValueAttribute] {
            if let s = stringAttribute(attr, of: element)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !s.isEmpty {
                return s
            }
        }
        return ""
    }

    private static func stringAttribute(_ attribute: String, of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func elementBounds(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = AXSafeCast.value(posRef),
              let sizeVal = AXSafeCast.value(sizeRef) else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal, .cgPoint, &pos),
              AXValueGetValue(sizeVal, .cgSize, &size),
              size.width > 1, size.height > 1 else {
            return nil
        }
        return CGRect(origin: pos, size: size)
    }

    private static func doubleValue(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    private static func virtualKeyCode(for name: String) -> CGKeyCode? {
        let map: [String: CGKeyCode] = [
            "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06,
            "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E,
            "r": 0x0F, "y": 0x10, "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14, "4": 0x15,
            "6": 0x16, "5": 0x17, "=": 0x18, "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C,
            "0": 0x1D, "]": 0x1E, "o": 0x1F, "u": 0x20, "[": 0x21, "i": 0x22, "p": 0x23,
            "l": 0x25, "j": 0x26, "k": 0x28, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F,
            "return": 0x24, "enter": 0x24, "tab": 0x30, "space": 0x31, "spacebar": 0x31,
            "`": 0x32, "delete": 0x33, "backspace": 0x33, "escape": 0x35, "esc": 0x35,
            "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E,
        ]
        return map[name.lowercased()]
    }
}
