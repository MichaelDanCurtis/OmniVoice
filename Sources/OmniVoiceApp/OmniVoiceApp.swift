import AppKit
import SwiftUI
import OmniVoiceCore

@main
struct OmniVoiceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @State private var model = AppModel()
    @State private var isEngineFrameExpanded = false
    @StateObject private var updater = UpdaterViewModel()

    var body: some Scene {
        Window("OmniCadence", id: "control-panel") {
            controlPanelContent
            .task {
                configureAppDelegateActions()
                appDelegate.attach(model: model)
                await model.refreshEngineStatusIfStale()
            }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    focusOrOpenControlPanel()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        Window("Conversation", id: "conversation-mode") {
            ConversationModeView(model: model)
                .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
                .task {
                    configureAppDelegateActions()
                    appDelegate.attach(model: model)
                    await model.loadConversations()
                }
        }
        .defaultSize(width: 980, height: 680)

        Window("Editor", id: "editor") {
            EditorWindowView(model: model)
                .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
                .task {
                    configureAppDelegateActions()
                    appDelegate.attach(model: model)
                    model.loadWorkspace()
                    await model.refreshTranscripts()
                }
        }
        .defaultSize(width: 1080, height: 760)

        Window("Ask AI", id: "ask-ai") {
            AskAIWindowView(model: model)
                .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
                .task {
                    configureAppDelegateActions()
                    appDelegate.attach(model: model)
                    model.loadWorkspace()
                    await model.loadConversations()
                }
        }
        .defaultSize(width: 1080, height: 760)

        Window("Live Data Path", id: "data-path") {
            DataPathMonitorView(model: model)
                .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
                .task {
                    configureAppDelegateActions()
                    appDelegate.attach(model: model)
                }
        }
        .defaultSize(width: 860, height: 540)

        MenuBarExtra("OmniCadence", systemImage: "waveform") {
            MenuBarControlsView(
                model: model,
                showTestCaption: {
                    appDelegate.showOverlay(
                        text: model.lastTestResult == "No test run yet" ? "OmniCadence is running" : model.lastTestResult,
                        styleName: model.preferences.style.displayName,
                        theme: model.activeTheme
                    )
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        appDelegate.commitOverlayAnimation()
                    }
                },
                requestAccessibilityPermission: {
                    appDelegate.requestAccessibilityPermission()
                },
                openConversationMode: {
                    openWindow(id: "conversation-mode")
                    NSApp.activate(ignoringOtherApps: true)
                },
                openEditor: {
                    model.editorWorkspaceMode = .documents
                    openWindow(id: "editor")
                    NSApp.activate(ignoringOtherApps: true)
                },
                openAskAI: {
                    openWindow(id: "ask-ai")
                    NSApp.activate(ignoringOtherApps: true)
                },
                openControlPanel: {
                    focusOrOpenControlPanel()
                },
                openHistory: {
                    isEngineFrameExpanded = true
                    focusOrOpenControlPanel()
                },
                openDataPath: {
                    openWindow(id: "data-path")
                    NSApp.activate(ignoringOtherApps: true)
                },
                checkForUpdates: {
                    updater.checkForUpdates()
                },
                canCheckForUpdates: updater.canCheckForUpdates
            )
            .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
            .task {
                configureAppDelegateActions()
                appDelegate.attach(model: model)
                await model.refreshEngineStatusIfStale()
            }
        }
        .menuBarExtraStyle(.window)
    }

    private func focusOrOpenControlPanel() {
        if let existing = NSApp.windows.first(where: { window in
            window.styleMask.contains(.titled)
                && (window.identifier?.rawValue.contains("control-panel") == true || window.title == "OmniCadence")
        }) {
            if existing.isMiniaturized {
                existing.deminiaturize(nil)
            }
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        openWindow(id: "control-panel")
        NSApp.activate(ignoringOtherApps: true)
    }

    @ViewBuilder
    private var controlPanelContent: some View {
        let side = model.activeTheme.engineFrameSide
        ZStack(alignment: side.stackAlignment) {
            settingsContent
                .frame(maxWidth: .infinity, alignment: side.settingsAlignment)

            EngineFrameView(
                model: model,
                side: side,
                isExpanded: $isEngineFrameExpanded,
                insertTranscript: { transcript in
                    Task {
                        await appDelegate.insertTextAtCurrentCursor(transcript.displayText)
                    }
                }
            )
        }
        .frame(width: controlPanelWidth)
        .background {
            ControlPanelWindowSizer(
                targetContentWidth: controlPanelWidth,
                anchor: .leading
            )
        }
        .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
    }

    private func configureAppDelegateActions() {
        appDelegate.onOpenConversationMode = {
            openWindow(id: "conversation-mode")
        }
        appDelegate.onOpenEditorNotes = {
            model.editorWorkspaceMode = .notes
            openWindow(id: "editor")
        }
        appDelegate.onOpenAskAI = {
            openWindow(id: "ask-ai")
        }
        appDelegate.onOpenEditor = {
            model.editorWorkspaceMode = .documents
            openWindow(id: "editor")
        }
        appDelegate.onOpenControlPanel = {
            focusOrOpenControlPanel()
        }
        appDelegate.onOpenDataPath = {
            openWindow(id: "data-path")
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private var settingsContent: some View {
        SettingsView(
            model: model,
            showTestCaption: showTestCaption,
            requestAccessibilityPermission: {
                appDelegate.requestAccessibilityPermission()
            },
            resetAccessibilityPermission: {
                appDelegate.resetAccessibilityPermission()
            },
            refreshPermissions: {
                appDelegate.refreshPermissionStatus()
            },
            showConversationHistory: {
                isEngineFrameExpanded = true
            },
            openConversationMode: {
                openWindow(id: "conversation-mode")
            },
            openEditor: {
                model.editorWorkspaceMode = .documents
                openWindow(id: "editor")
            },
            openAskAI: {
                openWindow(id: "ask-ai")
            }
        )
        .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
    }

    private var controlPanelWidth: CGFloat {
        SettingsView.preferredWidth
    }

    private func showTestCaption() {
        appDelegate.showOverlay(
            text: model.lastTestResult == "No test run yet" ? "OmniCadence is running" : model.lastTestResult,
            styleName: model.preferences.style.displayName,
            theme: model.activeTheme
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            appDelegate.commitOverlayAnimation()
        }
    }
}

private extension EngineFrameSide {
    var stackAlignment: Alignment {
        switch self {
        case .left:
            .leading
        case .right:
            .trailing
        }
    }

    var settingsAlignment: Alignment {
        switch self {
        case .left:
            .trailing
        case .right:
            .leading
        }
    }
}

private enum WindowWidthAnchor {
    case leading
    case trailing
}

private struct ControlPanelWindowSizer: NSViewRepresentable {
    let targetContentWidth: CGFloat
    let anchor: WindowWidthAnchor

    func makeNSView(context: Context) -> NSView {
        NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window else {
                return
            }

            resize(window)
        }
    }

    private func resize(_ window: NSWindow) {
        let currentFrame = window.frame
        let currentContentRect = window.contentRect(forFrameRect: currentFrame)
        guard abs(currentContentRect.width - targetContentWidth) > 1 else {
            return
        }

        let desiredContentRect = NSRect(
            x: 0,
            y: 0,
            width: targetContentWidth,
            height: currentContentRect.height
        )
        let desiredFrameRect = window.frameRect(forContentRect: desiredContentRect)
        var nextFrame = currentFrame
        nextFrame.size.width = desiredFrameRect.width

        if anchor == .trailing {
            nextFrame.origin.x = currentFrame.maxX - desiredFrameRect.width
        }

        window.setFrame(nextFrame, display: true, animate: true)
    }
}
