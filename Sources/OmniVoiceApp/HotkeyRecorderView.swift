import AppKit
import SwiftUI
import OmniVoiceCore

extension Notification.Name {
    /// Posted while any hotkey recorder is actively listening so `AppDelegate` can temporarily
    /// suspend global Carbon hotkeys (allowing already-bound keys like F13–F20 to be recorded).
    static let omniCadenceHotkeyRecordingChanged = Notification.Name("com.omnicadence.hotkeyRecordingChanged")
}

private func postHotkeyRecordingState(_ isRecording: Bool) {
    NotificationCenter.default.post(
        name: .omniCadenceHotkeyRecordingChanged,
        object: nil,
        userInfo: ["isRecording": isRecording]
    )
}

struct HotkeyRecorderView: View {
    let title: String
    let binding: HotkeyBinding
    let theme: OmniVoiceTheme
    let advancedTitle: String?
    let advancedSystemImage: String?
    let onAdvanced: (() -> Void)?
    let onChange: (HotkeyBinding) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var validationMessage: String?
    @State private var pendingModifiers: UInt32 = 0
    @State private var lastModifierChord: UInt32 = 0

    init(
        title: String,
        binding: HotkeyBinding,
        theme: OmniVoiceTheme,
        advancedTitle: String? = nil,
        advancedSystemImage: String? = nil,
        onAdvanced: (() -> Void)? = nil,
        onChange: @escaping (HotkeyBinding) -> Void
    ) {
        self.title = title
        self.binding = binding
        self.theme = theme
        self.advancedTitle = advancedTitle
        self.advancedSystemImage = advancedSystemImage
        self.onAdvanced = onAdvanced
        self.onChange = onChange
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    Text(displayText)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(isRecording ? .secondary : .primary)
                        .frame(minWidth: 112, alignment: .trailing)

                    if let advancedTitle, let onAdvanced {
                        Button {
                            onAdvanced()
                        } label: {
                            Label(advancedTitle, systemImage: advancedSystemImage ?? "slider.horizontal.3")
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                    }

                    Button(isRecording ? "Cancel" : "Record") {
                        isRecording ? stopRecording() : startRecording()
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                }

                if let validationMessage {
                    Text(validationMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .themeSurface(theme, cornerRadius: 8)
        .onDisappear {
            stopRecording()
        }
    }

    private var displayText: String {
        guard isRecording else { return binding.displayName }
        let visibleModifiers = pendingModifiers.modifierCount >= lastModifierChord.modifierCount
            ? pendingModifiers
            : lastModifierChord
        guard visibleModifiers != 0 else { return "Press keys..." }
        return "\(HotkeyBinding.displayName(forModifiers: visibleModifiers)) + key"
    }

    private func startRecording() {
        stopRecording()
        validationMessage = "Press modifiers + key, or F1–F35 (Esc cancels)"
        pendingModifiers = 0
        lastModifierChord = 0
        isRecording = true
        postHotkeyRecordingState(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            guard isRecording else { return event }
            switch event.type {
            case .flagsChanged:
                handleModifierChange(event)
            case .keyDown:
                handleKeyDown(event)
            default:
                break
            }
            return nil
        }
    }

    private func handleModifierChange(_ event: NSEvent) {
        let modifiers = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
        pendingModifiers = modifiers

        if modifiers != 0 {
            if modifiers.modifierCount >= lastModifierChord.modifierCount {
                lastModifierChord = modifiers
            }
            validationMessage = modifiers.modifierCount >= 2
                ? "Release to save, or press a key"
                : "Add another modifier, or press a key"
            return
        }

        guard lastModifierChord != 0 else { return }
        if lastModifierChord.modifierCount >= 2 {
            onChange(.modifierOnly(lastModifierChord))
            stopRecording()
        } else {
            lastModifierChord = 0
            validationMessage = "Use two modifiers, or one modifier plus a key"
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        let modifiers = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
        pendingModifiers = modifiers

        if event.keyCode == 53, modifiers == 0 {
            stopRecording()
            return
        }

        if let hotkey = HotkeyBinding(event: event), hotkey.isValidShortcut {
            onChange(hotkey)
            stopRecording()
        } else {
            validationMessage = "Press a key with ⌘, ⌥, ⌃, or ⇧ — or F1–F35"
        }
    }

    private func stopRecording() {
        let wasRecording = isRecording
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        isRecording = false
        validationMessage = nil
        pendingModifiers = 0
        lastModifierChord = 0
        if wasRecording {
            postHotkeyRecordingState(false)
        }
    }
}

/// Full-width recorder row for optional hotkeys (e.g. Ember Walkie-Talkie, Command Mode, per-macro shortcuts).
struct OptionalHotkeyRecorderView: View {
    let title: String
    let subtitle: String?
    let binding: HotkeyBinding?
    let theme: OmniVoiceTheme
    let onChange: (HotkeyBinding?) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var validationMessage: String?

    init(
        title: String,
        subtitle: String? = nil,
        binding: HotkeyBinding?,
        theme: OmniVoiceTheme,
        onChange: @escaping (HotkeyBinding?) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.binding = binding
        self.theme = theme
        self.onChange = onChange
    }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    Text(isRecording ? "Press keys…" : (binding?.displayName ?? "Not set"))
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(isRecording || binding == nil ? .secondary : .primary)
                        .frame(minWidth: 92, alignment: .trailing)

                    if binding != nil && !isRecording {
                        Button("Clear") {
                            onChange(nil)
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                    }

                    Button(isRecording ? "Cancel" : "Record") {
                        isRecording ? stopRecording() : startRecording()
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                }
                if let validationMessage {
                    Text(validationMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .themeSurface(theme, cornerRadius: 8)
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        validationMessage = "Press a modifier + key, or F1–F35 (Esc cancels)"
        isRecording = true
        postHotkeyRecordingState(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard isRecording else { return event }
            let modifiers = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
            if event.keyCode == 53, modifiers == 0 {
                stopRecording()
                return nil
            }
            if let hotkey = HotkeyBinding(event: event), hotkey.isValidShortcut {
                onChange(hotkey)
                stopRecording()
            } else {
                validationMessage = "Include ⌘, ⌥, ⌃, or ⇧ — or press F1–F35"
            }
            return nil
        }
    }

    private func stopRecording() {
        let wasRecording = isRecording
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        validationMessage = nil
        if wasRecording {
            postHotkeyRecordingState(false)
        }
    }
}

/// Compact inline keycap + Record button for Dictation cards and per-macro rows.
struct InlineHotkeyRecorderPill: View {
    let binding: HotkeyBinding?
    let theme: OmniVoiceTheme
    let allowClear: Bool
    let onChange: (HotkeyBinding?) -> Void

    @State private var isRecording = false
    @State private var monitor: Any?

    init(
        binding: HotkeyBinding?,
        theme: OmniVoiceTheme,
        allowClear: Bool = true,
        onChange: @escaping (HotkeyBinding?) -> Void
    ) {
        self.binding = binding
        self.theme = theme
        self.allowClear = allowClear
        self.onChange = onChange
    }

    var body: some View {
        HStack(spacing: 4) {
            if isRecording {
                Text("Press keys…")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
            } else if let binding {
                OmniKeycapBadge(shortcut: binding.displayName, theme: theme)
            }

            Button(isRecording ? "Cancel" : (binding == nil ? "Set Hotkey" : "Record")) {
                isRecording ? stopRecording() : startRecording()
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .mini))

            if allowClear, binding != nil, !isRecording {
                Button {
                    onChange(nil)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                .help("Clear hotkey")
            }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        postHotkeyRecordingState(true)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard isRecording else { return event }
            let modifiers = HotkeyBinding.carbonModifiers(from: event.modifierFlags)
            if event.keyCode == 53, modifiers == 0 {
                stopRecording()
                return nil
            }
            if let hotkey = HotkeyBinding(event: event), hotkey.isValidShortcut {
                onChange(hotkey)
                stopRecording()
            }
            return nil
        }
    }

    private func stopRecording() {
        let wasRecording = isRecording
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        if wasRecording {
            postHotkeyRecordingState(false)
        }
    }
}

private extension UInt32 {
    var modifierCount: Int {
        HotkeyBinding.modifierCount(in: self)
    }
}

private extension HotkeyBinding {
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        carbonModifiers(
            command: flags.contains(.command),
            option: flags.contains(.option),
            control: flags.contains(.control),
            shift: flags.contains(.shift)
        )
    }

    init?(event: NSEvent) {
        let modifiers = Self.carbonModifiers(from: event.modifierFlags)
        let rawKeyCode = UInt32(event.keyCode)

        // Standard Carbon F1–F20 virtual keyCode? Use it directly so Carbon RegisterEventHotKey works natively.
        if Self.functionKeyNames[rawKeyCode] != nil {
            self.init(keyCode: rawKeyCode, modifiers: modifiers)
            return
        }

        // Extended function keys F1–F35 (e.g. F21–F30 from QMK, Karabiner, Stream Deck, macro pads)
        // arrive with Unicode scalars NSF1FunctionKey (0xF704) through NSF35FunctionKey (0xF726).
        if let scalar = event.charactersIgnoringModifiers?.unicodeScalars.first?.value,
           (0xF704...0xF726).contains(scalar) {
            let fNumber = Int(scalar - 0xF704) + 1
            // If the driver sent keyCode 0 (kVK_ANSI_A) or another non-function keyCode, store as a
            // Unicode function key so we never hijack a regular letter key with Carbon RegisterEventHotKey.
            if rawKeyCode == 0 || rawKeyCode > 127 {
                self = .unicodeFunctionKey(fNumber, modifiers: modifiers)
            } else {
                self.init(keyCode: rawKeyCode, modifiers: modifiers, keyLabel: "F\(fNumber)")
            }
            return
        }

        self.init(keyCode: rawKeyCode, modifiers: modifiers)
    }
}
