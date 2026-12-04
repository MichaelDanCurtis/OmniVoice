import AppKit
import OmniVoiceCore
import SwiftUI

@MainActor
final class ScrawlQuickHUDState: ObservableObject {
    @Published var memories: [ScrawlMemoryItem] = []
    @Published var selectedIndex: Int = 0
    @Published var thumbnailCache: [String: NSImage] = [:]
    @Published var isHoveringMemories: Bool = false
    @Published var statusBadge: String?

    var selectedMemory: ScrawlMemoryItem? {
        guard selectedIndex >= 0, selectedIndex < memories.count else { return nil }
        return memories[selectedIndex]
    }

    func reload(from directory: URL, selectBundleID: String? = nil) {
        let loaded = ScrawlBundleStore.listMemories(in: directory, limit: 80)
        memories = loaded
        if let selectBundleID, let idx = loaded.firstIndex(where: { $0.id == selectBundleID }) {
            selectedIndex = idx
        } else {
            selectedIndex = 0
        }
        preloadNearbyThumbnails()
    }

    func stepSelection(by delta: Int) {
        guard !memories.isEmpty else { return }
        let next = min(max(0, selectedIndex + delta), memories.count - 1)
        if next != selectedIndex {
            selectedIndex = next
            preloadNearbyThumbnails()
        }
    }

    func preloadNearbyThumbnails() {
        guard !memories.isEmpty else { return }
        let start = max(0, selectedIndex - 2)
        let end = min(memories.count - 1, selectedIndex + 2)
        for idx in start...end {
            let item = memories[idx]
            guard thumbnailCache[item.id] == nil, let url = item.contactSheetURL else { continue }
            let itemID = item.id
            Task.detached(priority: .userInitiated) {
                guard let image = NSImage(contentsOf: url) else { return }
                await MainActor.run { [weak self] in
                    self?.thumbnailCache[itemID] = image
                }
            }
        }
    }
}

/// Cursor-anchored Liquid Glass Quick HUD:
/// - Top: Area · Window · Screen capture triggers
/// - Center: Hover + mouse-wheel scrollable Memories buffer showing live contact sheets
/// - Bottom: Cancel (left) · Copy & Paste Here (right)
@MainActor
final class ScrawlQuickHUDController {
    private var panel: NSPanel?
    private let state = ScrawlQuickHUDState()
    private var scrollMonitor: Any?
    private var keyMonitor: Any?
    private var outsideClickMonitor: Any?
    private var scrollAccumulator: CGFloat = 0

    private var savedTargetApp: NSRunningApplication?
    private var savedFocusedElement: AXUIElement?
    private var capturesDirectory: URL = ScrawlBundleStore.resolvedCapturesDirectory()

    var onStartCapture: ((ScrawlCaptureMode) -> Void)?
    var onPasteHere: ((ScrawlMemoryItem, NSRunningApplication?, AXUIElement?) -> Void)?
    var onCopyOnly: ((ScrawlMemoryItem) -> Void)?

    var isVisible: Bool {
        panel?.isVisible == true
    }

    func toggle(
        capturesDirectory: URL,
        targetApp: NSRunningApplication?,
        focusedElement: AXUIElement?
    ) {
        if isVisible {
            dismiss()
        } else {
            present(
                capturesDirectory: capturesDirectory,
                targetApp: targetApp,
                focusedElement: focusedElement,
                selectBundleID: nil
            )
        }
    }

    func present(
        capturesDirectory: URL,
        targetApp: NSRunningApplication?,
        focusedElement: AXUIElement?,
        selectBundleID: String? = nil,
        statusBadge: String? = nil
    ) {
        self.capturesDirectory = capturesDirectory
        self.savedTargetApp = targetApp
        self.savedFocusedElement = focusedElement
        self.scrollAccumulator = 0
        state.statusBadge = statusBadge
        state.reload(from: capturesDirectory, selectBundleID: selectBundleID)

        let hudWidth: CGFloat = 356
        let hudHeight: CGFloat = 368

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)

        // Anchor centered horizontally at the cursor, slightly below or above so it stays cleanly on-screen
        let rawX = mouse.x - hudWidth / 2
        let rawY = mouse.y - hudHeight * 0.55
        let clampedX = min(max(visible.minX + 12, rawX), visible.maxX - hudWidth - 12)
        let clampedY = min(max(visible.minY + 12, rawY), visible.maxY - hudHeight - 12)
        let frame = CGRect(x: clampedX, y: clampedY, width: hudWidth, height: hudHeight)

        if panel == nil {
            let newPanel = ScrawlHUDPanel(contentRect: frame)
            let rootView = ScrawlQuickHUDView(
                state: state,
                onSelectMode: { [weak self] mode in
                    self?.dismiss()
                    self?.onStartCapture?(mode)
                },
                onCancel: { [weak self] in
                    self?.dismiss()
                },
                onCopy: { [weak self] item in
                    self?.onCopyOnly?(item)
                    self?.dismiss()
                },
                onPasteHere: { [weak self] item in
                    guard let self else { return }
                    let app = self.savedTargetApp
                    let element = self.savedFocusedElement
                    self.dismiss()
                    self.onPasteHere?(item, app, element)
                },
                onRevealInFinder: { item in
                    NSWorkspace.shared.activateFileViewerSelecting([item.bundleURL])
                },
                onDeleteMemory: { [weak self] item in
                    guard let self else { return }
                    _ = ScrawlBundleStore.trashMemory(item)
                    self.state.reload(from: self.capturesDirectory)
                }
            )
            let hosting = NSHostingView(rootView: rootView)
            hosting.frame = CGRect(origin: .zero, size: frame.size)
            newPanel.contentView = hosting
            panel = newPanel
        } else {
            panel?.setFrame(frame, display: true)
        }

        panel?.makeKeyAndOrderFront(nil)
        installMonitors()
    }

    func dismiss() {
        removeMonitors()
        panel?.orderOut(nil)
    }

    private func installMonitors() {
        removeMonitors()

        // Smooth scroll-wheel / trackpad scrubbing through Memories when hovering over the HUD
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let deltaY = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.deltaY * 18.0
            let isHovering = self.state.isHoveringMemories
            guard isHovering else { return event }

            self.scrollAccumulator += deltaY
            let threshold: CGFloat = 24.0
            if self.scrollAccumulator <= -threshold {
                self.scrollAccumulator = 0
                self.state.stepSelection(by: 1) // Scroll down -> older memory
            } else if self.scrollAccumulator >= threshold {
                self.scrollAccumulator = 0
                self.state.stepSelection(by: -1) // Scroll up -> newer memory
            }
            return nil
        }

        // Keyboard shortcuts while HUD is visible:
        // A = Area, W = Window, S = Screen, Esc = Cancel, Return / ⌘V = Paste Here, Arrows = Browse Memories
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isVisible else { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // ⌘V (or Ctrl+V) while HUD is visible pastes the currently selected Scrawl immediately
            if event.keyCode == 9, mods == .command || mods == .control {
                if let selected = self.state.selectedMemory {
                    let app = self.savedTargetApp
                    let element = self.savedFocusedElement
                    self.dismiss()
                    self.onPasteHere?(selected, app, element)
                }
                return nil
            }

            guard mods.isEmpty else { return event }

            switch event.keyCode {
            case 0: // A -> Area capture
                self.dismiss()
                self.onStartCapture?(.area)
                return nil
            case 13: // W -> Window capture
                self.dismiss()
                self.onStartCapture?(.window)
                return nil
            case 1: // S -> Screen capture
                self.dismiss()
                self.onStartCapture?(.screen)
                return nil
            case 53: // Escape
                self.dismiss()
                return nil
            case 36, 76: // Return / Enter
                if let selected = self.state.selectedMemory {
                    let app = self.savedTargetApp
                    let element = self.savedFocusedElement
                    self.dismiss()
                    self.onPasteHere?(selected, app, element)
                }
                return nil
            case 125, 124: // Down / Right arrow
                self.state.stepSelection(by: 1)
                return nil
            case 126, 123: // Up / Left arrow
                self.state.stepSelection(by: -1)
                return nil
            default:
                return event
            }
        }

        // Clicking outside the HUD dismisses it cleanly
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let mouse = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if !panel.frame.contains(mouse) {
                    self.dismiss()
                }
            }
        }
    }

    private func removeMonitors() {
        if let scrollMonitor {
            NSEvent.removeMonitor(scrollMonitor)
            self.scrollMonitor = nil
        }
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }
}

private final class ScrawlHUDPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
}

private struct ScrawlQuickHUDView: View {
    @ObservedObject var state: ScrawlQuickHUDState
    let onSelectMode: (ScrawlCaptureMode) -> Void
    let onCancel: () -> Void
    let onCopy: (ScrawlMemoryItem) -> Void
    let onPasteHere: (ScrawlMemoryItem) -> Void
    let onRevealInFinder: (ScrawlMemoryItem) -> Void
    let onDeleteMemory: (ScrawlMemoryItem) -> Void

    var body: some View {
        VStack(spacing: 10) {
            // Header + Top capture mode buttons (Area · Window · Screen)
            VStack(spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.red)
                    Text("Scrawl")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary)
                    if let badge = state.statusBadge, !badge.isEmpty {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }
                    Spacer()
                    Text("Record new")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    ForEach(ScrawlCaptureMode.allCases) { mode in
                        let keyHint: String = switch mode {
                        case .area: "A"
                        case .window: "W"
                        case .screen: "S"
                        }
                        Button {
                            onSelectMode(mode)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.symbolName)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(mode.title)
                                    .font(.system(size: 12, weight: .semibold))
                                Text(keyHint)
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Center: Hover-scrollable Memories buffer
            memoriesCard
                .onHover { hovering in
                    state.isHoveringMemories = hovering
                }

            // Bottom Action Bar: Left = Cancel, Right = Copy + Paste Here
            HStack(spacing: 8) {
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                Spacer()

                if let selected = state.selectedMemory {
                    Button {
                        onCopy(selected)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Copy")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(Color.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        onPasteHere(selected)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.down.doc.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Paste Here")
                                .font(.system(size: 12, weight: .bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .frame(width: 356, height: 368)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.16), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var memoriesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("Memories")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if state.isHoveringMemories && state.memories.count > 1 {
                    Text("· Scroll wheel to browse")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                if !state.memories.isEmpty {
                    HStack(spacing: 4) {
                        Button {
                            state.stepSelection(by: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 10, weight: .bold))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.selectedIndex == 0)

                        Text("\(state.selectedIndex + 1) / \(state.memories.count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.secondary)

                        Button {
                            state.stepSelection(by: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .disabled(state.selectedIndex >= state.memories.count - 1)
                    }
                }
            }

            if let item = state.selectedMemory {
                // Live contact-sheet thumbnail preview
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.black.opacity(0.28))
                        .frame(maxWidth: .infinity)
                        .frame(height: 148)
                        .overlay {
                            if let thumb = state.thumbnailCache[item.id] {
                                Image(nsImage: thumb)
                                    .resizable()
                                    .scaledToFit()
                                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .padding(3)
                            } else {
                                VStack(spacing: 5) {
                                    Image(systemName: "photo.on.rectangle.angled")
                                        .font(.system(size: 20))
                                        .foregroundStyle(.secondary)
                                    Text("Loading contact sheet…")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                    // Subtle reveal/delete overlay pills
                    HStack(spacing: 4) {
                        Button {
                            onRevealInFinder(item)
                        } label: {
                            Image(systemName: "folder")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Color.black.opacity(0.65), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Reveal .scrawl bundle in Finder")

                        Button {
                            onDeleteMemory(item)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Color.black.opacity(0.65), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Move capture to Trash")
                    }
                    .padding(6)
                }

                // Metadata + summary excerpt
                HStack(spacing: 6) {
                    Text(item.appName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Text("· \(item.formattedDuration)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if item.keyframeCount > 0 {
                        Text("· \(item.keyframeCount) frames")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(item.createdAt, style: .relative)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                Text(item.excerpt.isEmpty ? item.id : item.excerpt)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "scribble.variable")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text("No Scrawl memories yet")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Choose Area, Window, or Screen above to record your first capture.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 16)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    state.isHoveringMemories ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.09),
                    lineWidth: 1
                )
        )
    }
}
