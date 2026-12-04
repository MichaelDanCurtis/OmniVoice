import AppKit
import SwiftUI
import OmniVoiceCore

extension SettingsView {
    @ViewBuilder
    var hotkeySection: some View {
        overviewCard("Hotkeys", systemImage: "keyboard") {
            VStack(alignment: .leading, spacing: 10) {
                HotkeyRecorderView(
                    title: "Dictation Hotkey",
                    binding: model.preferences.dictationHotkey,
                    theme: model.activeTheme,
                    onChange: model.setDictationHotkey
                )

                ForEach(Array(model.preferences.additionalDictationHotkeys.enumerated()), id: \.offset) { index, hotkey in
                    HotkeyRecorderView(
                        title: "Dictation Alternate \(index + 2)",
                        binding: hotkey,
                        theme: model.activeTheme,
                        advancedTitle: "Remove",
                        advancedSystemImage: "minus.circle",
                        onAdvanced: {
                            model.removeAdditionalDictationHotkey(at: index)
                        },
                        onChange: { binding in
                            model.setAdditionalDictationHotkey(binding, at: index)
                        }
                    )
                }

                Button {
                    model.addAdditionalDictationHotkey()
                } label: {
                    Label("Add Dictation Hotkey", systemImage: "plus.circle")
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                .disabled(model.preferences.additionalDictationHotkeys.count >= OmniVoicePreferences.maxAdditionalDictationHotkeys)
                .help("Add another keyboard shortcut that starts and stops dictation.")

                HotkeyRecorderView(
                    title: "Style Hotkey",
                    binding: model.preferences.styleHotkey,
                    theme: model.activeTheme,
                    onChange: model.setStyleHotkey
                )

                HotkeyRecorderView(
                    title: "Hot Menu",
                    binding: model.preferences.hotMenuHotkey,
                    theme: model.activeTheme,
                    advancedTitle: "Advanced",
                    advancedSystemImage: hotMenuAdvancedExpanded ? "chevron.up" : "slider.horizontal.3",
                    onAdvanced: {
                        withAnimation(.snappy(duration: 0.18)) {
                            hotMenuAdvancedExpanded.toggle()
                        }
                    },
                    onChange: model.setHotMenuHotkey
                )

                HotkeyRecorderView(
                    title: "Transcript Cache",
                    binding: model.preferences.transcriptCacheHotkey,
                    theme: model.activeTheme,
                    onChange: model.setTranscriptCacheHotkey
                )

                if hotMenuAdvancedExpanded {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Hot Menu Actions")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                            hotMenuActionRow(.up)
                            hotMenuActionRow(.left)
                            hotMenuActionRow(.right)
                            hotMenuActionRow(.down)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }

                Divider().opacity(0.35)

                Text("Power Modes & Voice Flows")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HotkeyRecorderView(
                    title: "15-Second Retro-Capture",
                    binding: model.preferences.nextGenVoice.retroCaptureHotkey,
                    theme: model.activeTheme,
                    onChange: model.setRetroCaptureHotkey
                )

                HotkeyRecorderView(
                    title: "Target-Lock Text Box (Until Enter)",
                    binding: model.preferences.nextGenVoice.targetLockHotkey,
                    theme: model.activeTheme,
                    onChange: model.setTargetLockHotkey
                )

                OptionalHotkeyRecorderView(
                    title: "Ember Walkie-Talkie Loop",
                    subtitle: "Start or stop hands-free Ember loop by keyboard",
                    binding: model.preferences.nextGenVoice.walkieTalkieHotkey,
                    theme: model.activeTheme,
                    onChange: model.setWalkieTalkieHotkey
                )

                OptionalHotkeyRecorderView(
                    title: "Command Mode (Computer-Use)",
                    subtitle: "Toggle voice-controlled macOS Command Mode",
                    binding: model.preferences.nextGenVoice.commandModeHotkey,
                    theme: model.activeTheme,
                    onChange: model.setCommandModeHotkey
                )

                OptionalHotkeyRecorderView(
                    title: "Scrawl Capture & Memories HUD",
                    subtitle: "Pop up cursor-anchored Area/Window/Screen capture & scrollable Memories (press again to stop & paste)",
                    binding: model.preferences.nextGenVoice.scrawlHotkey,
                    theme: model.activeTheme,
                    onChange: model.setScrawlHotkey
                )

                if !model.preferences.nextGenVoice.voiceActionMacros.isEmpty {
                    DisclosureGroup("Chained Voice Action Macro Hotkeys (\(model.preferences.nextGenVoice.voiceActionMacros.count))") {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(model.preferences.nextGenVoice.voiceActionMacros) { macro in
                                OptionalHotkeyRecorderView(
                                    title: macro.name,
                                    subtitle: "Say “\(macro.triggers.first ?? macro.name)”",
                                    binding: macro.hotkey,
                                    theme: model.activeTheme
                                ) { newBinding in
                                    model.setVoiceActionMacroHotkey(id: macro.id, binding: newBinding)
                                }
                            }
                        }
                        .padding(.top, 6)
                    }
                    .font(.caption.weight(.medium))
                }
            }
        }
    }

    @ViewBuilder
    var mouseControlsSection: some View {
        overviewCard("Mouse Controls", systemImage: "computermouse") {
            VStack(alignment: .leading, spacing: 8) {
                MouseControlRow(
                    title: "Mouse Push-to-Talk",
                    isEnabled: mousePushToTalkEnabledBinding,
                    binding: model.preferences.mousePushToTalkButton,
                    theme: model.activeTheme,
                    helpText: "Hold a configured extra mouse button to dictate without using the keyboard.",
                    onChange: model.setMousePushToTalkButton
                )

                MouseControlRow(
                    title: "Transcript Cache Picker",
                    isEnabled: transcriptCacheMouseEnabledBinding,
                    binding: model.preferences.transcriptCacheMouseButton,
                    theme: model.activeTheme,
                    helpText: "Open a floating picker for recent dictations, then scroll and click to insert one.",
                    onChange: model.setTranscriptCacheMouseButton
                )

                MouseControlRow(
                    title: "Target-Lock Text Box (Until Enter)",
                    isEnabled: Binding(
                        get: { model.preferences.nextGenVoice.targetLockMouseEnabled },
                        set: { model.setTargetLockMouseEnabled($0) }
                    ),
                    binding: model.preferences.nextGenVoice.targetLockMouseButton,
                    theme: model.activeTheme,
                    helpText: "Click any text box and press this mouse button to lock voice-to-text onto that box until you press Enter.",
                    onChange: model.setTargetLockMouseButton
                )

                MouseControlRow(
                    title: "15-Second Retro-Capture",
                    isEnabled: Binding(
                        get: { model.preferences.nextGenVoice.retroCaptureMouseEnabled },
                        set: { model.setRetroCaptureMouseEnabled($0) }
                    ),
                    binding: model.preferences.nextGenVoice.retroCaptureMouseButton,
                    theme: model.activeTheme,
                    helpText: "Press an extra mouse button to transcribe the last 15 seconds from the RAM buffer.",
                    onChange: model.setRetroCaptureMouseButton
                )

                MouseControlRow(
                    title: "Ember Walkie-Talkie Loop",
                    isEnabled: Binding(
                        get: { model.preferences.nextGenVoice.walkieTalkieMouseEnabled },
                        set: { model.setWalkieTalkieMouseEnabled($0) }
                    ),
                    binding: model.preferences.nextGenVoice.walkieTalkieMouseButton,
                    theme: model.activeTheme,
                    helpText: "Toggle hands-free Ember Walkie-Talkie loop with an extra mouse button.",
                    onChange: model.setWalkieTalkieMouseButton
                )

                MouseControlRow(
                    title: "Scrawl Capture & Memories HUD",
                    isEnabled: Binding(
                        get: { model.preferences.nextGenVoice.scrawlMouseEnabled },
                        set: { model.setScrawlMouseEnabled($0) }
                    ),
                    binding: model.preferences.nextGenVoice.scrawlMouseButton,
                    theme: model.activeTheme,
                    helpText: "Open the cursor-anchored Scrawl HUD (Area/Window/Screen + hover-scrollable Memories + Paste Here) with an extra mouse button.",
                    onChange: model.setScrawlMouseButton
                )

                Divider().padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Label("Scrawl Capture & Memories", systemImage: "scribble.variable")
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Button {
                            model.onTriggerScrawlHUD?()
                        } label: {
                            Label("Open Quick HUD", systemImage: "sparkles.rectangle.stack")
                        }
                        .buttonStyle(OmniSecondaryButtonStyle())
                    }

                    Picker("Red-Ink Markup Key (Hold)", selection: Binding(
                        get: { model.preferences.nextGenVoice.scrawlMarkupModifier },
                        set: { model.setScrawlMarkupModifier($0) }
                    )) {
                        ForEach(ScrawlMarkupModifier.allCases) { modifier in
                            Text(modifier.displayName).tag(modifier)
                        }
                    }
                    .font(.caption)

                    Toggle(
                        "Paste contact-sheet.png image along with summary.md",
                        isOn: Binding(
                            get: { model.preferences.nextGenVoice.scrawlPasteAttachesContactSheet },
                            set: { model.setScrawlPasteAttachesContactSheet($0) }
                        )
                    )
                    .font(.caption)

                    HStack(spacing: 8) {
                        let resolvedDir = model.cachedScrawlCapturesDirectory
                        Text("Captures folder: \(resolvedDir.path)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Open") {
                            NSWorkspace.shared.open(resolvedDir)
                        }
                        .buttonStyle(OmniSecondaryButtonStyle())
                        Button("Choose…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            panel.canCreateDirectories = true
                            panel.directoryURL = resolvedDir
                            if panel.runModal() == .OK, let url = panel.url {
                                model.setScrawlCapturesDirectory(url.path)
                            }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle())
                    }
                }

                Text("Mouse shortcuts only accept extra side/thumb buttons so normal left, right, and middle clicks stay untouched.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    func hotMenuActionRow(_ direction: HotMenuDirection) -> some View {
        GridRow {
            Label(direction.displayName, systemImage: direction.systemImage)
                .frame(minWidth: 72, alignment: .leading)

            HStack(spacing: 8) {
                ForEach(0..<HotMenuAction.visibleSlotCount, id: \.self) { slot in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(slot + 1)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)

                        Picker(
                            "\(direction.displayName) Slot \(slot + 1)",
                            selection: hotMenuActionBinding(for: direction, slot: slot)
                        ) {
                            ForEach(HotMenuAction.configurationCases, id: \.self) { action in
                                Text(action.displayName).tag(action)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 122)
                    }
                }
            }
        }
    }

    @ViewBuilder
    var recordingCueSection: some View {
        SettingsRecordingCuesCard(model: model)
    }

}

extension HotMenuDirection {
    var systemImage: String {
        switch self {
        case .up:
            "arrow.up"
        case .left:
            "arrow.left"
        case .right:
            "arrow.right"
        case .down:
            "arrow.down"
        }
    }
}
