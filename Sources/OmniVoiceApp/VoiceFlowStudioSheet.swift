import AppKit
import OmniVoiceCore
import SwiftUI

/// Dedicated, freely resizable native macOS window controller for Voice Flow Studio.
/// Users can resize, expand, shrink, or maximize it to any size like any standard macOS app.
@MainActor
final class VoiceFlowStudioWindowController {
    static let shared = VoiceFlowStudioWindowController()

    private var window: NSWindow?
    private var hostingController: NSHostingController<AnyView>?

    private init() {}

    func applyAppearance(_ mode: AppAppearanceMode) {
        window?.appearance = mode.nsAppearance
    }

    func show(model: AppModel, initialMacroID: String? = nil) {
        let rootView = VoiceFlowStudioSheet(
            model: model,
            initialMacroID: initialMacroID,
            onCloseWindow: { [weak self] in
                self?.window?.close()
            }
        )

        if let existing = window {
            hostingController?.rootView = AnyView(rootView)
            existing.appearance = model.preferences.appearanceMode.nsAppearance
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: AnyView(rootView))
        let newWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        newWindow.title = "Voice Flow Studio — OmniCadence"
        newWindow.titleVisibility = .visible
        newWindow.titlebarAppearsTransparent = false
        newWindow.appearance = model.preferences.appearanceMode.nsAppearance
        newWindow.minSize = NSSize(width: 780, height: 500)
        newWindow.contentViewController = hosting
        newWindow.isReleasedWhenClosed = false
        newWindow.setFrameAutosaveName("OmniCadence.VoiceFlowStudioWindow")
        if !newWindow.setFrameUsingName("OmniCadence.VoiceFlowStudioWindow") {
            newWindow.center()
        }

        self.hostingController = hosting
        self.window = newWindow
        newWindow.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Native SwiftUI node-graph Flow Studio (inspired by React Flow) for visually creating,
/// wiring, and editing Chained Voice Action Macros right inside OmniCadence.
struct VoiceFlowStudioSheet: View {
    @Bindable var model: AppModel
    let initialMacroID: String?
    var onCloseWindow: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    private static let triggerNodeID = "__trigger__"
    private static let nodeWidth: CGFloat = 220
    private static let nodeHeight: CGFloat = 96

    @State private var selectedMacroID: String
    @State private var draftName: String = ""
    @State private var draftTriggersText: String = ""
    @State private var draftEnabled: Bool = true
    @State private var draftHotkey: HotkeyBinding?
    @State private var draftSteps: [VoiceMacroStep] = []
    @State private var nodePositions: [String: CGPoint] = [:]
    @State private var selectedNodeID: String? = VoiceFlowStudioSheet.triggerNodeID

    // Left collapsible node library + accordion states
    @State private var isLibraryOpen: Bool = true
    @State private var expandedLibrarySections: Set<NodeLibrarySection> = Set(NodeLibrarySection.allCases)

    // Drag-from-library-onto-canvas state (shared outer coordinate space)
    @State private var draggingLibraryKind: VoiceMacroStepKind?
    @State private var libraryDragLocation: CGPoint = .zero
    @State private var canvasFrameInStudio: CGRect = .zero

    // Right inspector Ask AI accordion (when opened, lowers active step summary to the very bottom)
    @State private var askAIAccordionExpanded: Bool = false
    @State private var askAIHelperPrompt: String = ""
    @State private var askAIHelperReply: String = ""
    @State private var askAIAppliedActions: [String] = []
    @State private var undoFlowSnapshot: (name: String, triggers: String, steps: [VoiceMacroStep])?
    @State private var isAskingFlowAI: Bool = false

    // Canvas pan & zoom
    @State private var canvasOffset: CGSize = .zero
    @State private var dragCanvasBase: CGSize = .zero
    @State private var canvasZoom: CGFloat = 1.0
    @State private var magnifyBaseZoom: CGFloat = 1.0

    // Interactive node dragging
    @State private var draggingNodeID: String?
    @State private var dragNodeOrigin: CGPoint = .zero

    // Interactive port-to-port wire dragging
    @State private var wiringFromNodeID: String?
    @State private var wiringCursorCanvasPoint: CGPoint = .zero

    init(model: AppModel, initialMacroID: String? = nil, onCloseWindow: (() -> Void)? = nil) {
        self.model = model
        self.initialMacroID = initialMacroID
        self.onCloseWindow = onCloseWindow
        let initialID = initialMacroID ?? model.preferences.nextGenVoice.voiceActionMacros.first?.id ?? UUID().uuidString
        _selectedMacroID = State(initialValue: initialID)
    }

    private var activeAccent: Color {
        Color(themeColor: model.activeTheme.resolvedPalette(for: colorScheme).accentGraphic)
    }

    private enum NodeLibrarySection: String, CaseIterable, Identifiable {
        case contextCapture
        case aiIntelligence
        case destinations
        case outputs

        var id: String { rawValue }

        var title: String {
            switch self {
            case .contextCapture: "Context & Capture"
            case .aiIntelligence: "AI & Transform"
            case .destinations: "Agents & Handoff"
            case .outputs: "Outputs & Actions"
            }
        }

        var icon: String {
            switch self {
            case .contextCapture: "macwindow.on.rectangle"
            case .aiIntelligence: "sparkles"
            case .destinations: "flame.fill"
            case .outputs: "arrow.up.forward.square"
            }
        }

        var tint: Color {
            switch self {
            case .contextCapture: .cyan
            case .aiIntelligence: .purple
            case .destinations: .orange
            case .outputs: .green
            }
        }

        var kinds: [VoiceMacroStepKind] {
            switch self {
            case .contextCapture:
                [
                    .captureSelectedText,
                    .captureActiveWindowContext,
                    .captureClipboard,
                    .captureScreenshot,
                    .stopActiveMeetingRecording,
                    .summarizeActiveMeeting,
                ]
            case .aiIntelligence:
                [
                    .askAI,
                    .rewriteWithTone,
                    .translateText,
                    .extractActionItems,
                ]
            case .destinations:
                [
                    .sendToEmber,
                    .runCommandModeAction,
                    .openURLOrApp,
                ]
            case .outputs:
                [
                    .insertText,
                    .copyToClipboard,
                    .saveToNotes,
                    .speakSummary,
                    .runShellCommand,
                    .sendNotification,
                ]
            }
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                topToolbar
                Divider().opacity(0.35)
                HStack(spacing: 0) {
                    if isLibraryOpen {
                        leftNodeLibrarySidebar
                            .frame(width: 248)
                            .transition(.move(edge: .leading).combined(with: .opacity))
                        Divider().opacity(0.35)
                    }

                    flowCanvasPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            GeometryReader { proxy in
                                Color.clear
                                    .onAppear {
                                        canvasFrameInStudio = proxy.frame(in: .named("studioRoot"))
                                    }
                                    .onChange(of: proxy.frame(in: .named("studioRoot"))) { _, newFrame in
                                        canvasFrameInStudio = newFrame
                                    }
                            }
                        )

                    Divider().opacity(0.35)

                    inspectorSidebar
                        .frame(width: 312)
                }
            }
            .frame(minWidth: 780, minHeight: 500)
            .themeWindowBackground(model.activeTheme)

            // Floating drag preview ghost when dragging a node out of the left library onto the canvas
            if let draggingKind = draggingLibraryKind {
                libraryDragGhost(for: draggingKind)
                    .position(libraryDragLocation)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .coordinateSpace(name: "studioRoot")
        .preferredColorScheme(model.preferences.appearanceMode.colorScheme)
        .onAppear {
            VoiceFlowStudioWindowController.shared.applyAppearance(model.preferences.appearanceMode)
            loadMacro(id: selectedMacroID)
        }
        .onChange(of: model.preferences.appearanceMode) { _, newMode in
            VoiceFlowStudioWindowController.shared.applyAppearance(newMode)
        }
    }

    // MARK: - Top Toolbar

    private var topToolbar: some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.snappy(duration: 0.22)) {
                    isLibraryOpen.toggle()
                }
            } label: {
                Image(systemName: isLibraryOpen ? "sidebar.left" : "sidebar.squares.left")
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            .help(isLibraryOpen ? "Collapse Node Library" : "Expand Node Library")

            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.title3.weight(.semibold))
                .foregroundStyle(activeAccent)

            VStack(alignment: .leading, spacing: 1) {
                Text("Voice Flow Studio")
                    .font(.headline)
                Text("Drag nodes from the left library onto the canvas · Scroll to pan · ⌃+Scroll to zoom")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 10)

            Picker("Flow", selection: $selectedMacroID) {
                ForEach(model.preferences.nextGenVoice.voiceActionMacros) { macro in
                    Text(macro.name).tag(macro.id)
                }
                if !model.preferences.nextGenVoice.voiceActionMacros.contains(where: { $0.id == selectedMacroID }) {
                    Text(draftName.isEmpty ? "Untitled Flow" : draftName).tag(selectedMacroID)
                }
            }
            .labelsHidden()
            .frame(width: 185)
            .onChange(of: selectedMacroID) { _, newID in
                loadMacro(id: newID)
            }

            Button {
                createNewFlow()
            } label: {
                Label("New Flow", systemImage: "plus")
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))

            Button {
                autoLayoutNodes()
            } label: {
                Label("Auto-Layout", systemImage: "rectangle.3.group")
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))

            HStack(spacing: 4) {
                Button {
                    canvasZoom = max(0.35, (canvasZoom - 0.1).rounded(toPlaces: 2))
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))

                Text("\(Int((canvasZoom * 100).rounded()))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 40)

                Button {
                    canvasZoom = min(2.2, (canvasZoom + 0.1).rounded(toPlaces: 2))
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
            }

            Button("Save Flow") {
                saveCurrentFlow()
            }
            .buttonStyle(OmniProminentButtonStyle(tint: activeAccent, size: .small))

            Button("Done") {
                saveCurrentFlow()
                if let onCloseWindow {
                    onCloseWindow()
                } else {
                    dismiss()
                }
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Left Collapsible Node Library (Accordion Sections + Drag to Canvas)

    private var leftNodeLibrarySidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label("Node Library", systemImage: "square.stack.3d.up.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        isLibraryOpen = false
                    }
                } label: {
                    Image(systemName: "chevron.left.to.line")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Slide Node Library closed")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider().opacity(0.3)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Drag any node onto the canvas, or click + to append it.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 2)

                    ForEach(NodeLibrarySection.allCases) { section in
                        let isExpanded = expandedLibrarySections.contains(section)
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                withAnimation(.snappy(duration: 0.18)) {
                                    if isExpanded {
                                        expandedLibrarySections.remove(section)
                                    } else {
                                        expandedLibrarySections.insert(section)
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 12)
                                    Image(systemName: section.icon)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(section.tint)
                                    Text(section.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("\(section.kinds.count)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                            if isExpanded {
                                VStack(spacing: 6) {
                                    ForEach(section.kinds, id: \.self) { kind in
                                        libraryNodeTile(kind: kind)
                                    }
                                }
                                .padding(.leading, 4)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }
                }
                .padding(10)
            }
        }
    }

    private func libraryNodeTile(kind: VoiceMacroStepKind) -> some View {
        let tint = categoryTint(for: kind)
        return HStack(spacing: 8) {
            Image(systemName: iconName(for: kind))
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                Text(kind.displayName)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                Text(defaultStepHint(for: kind))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                addStep(kind: kind)
            } label: {
                Image(systemName: "plus.circle.fill")
                    .font(.caption)
                    .foregroundStyle(tint.opacity(0.9))
            }
            .buttonStyle(.plain)
            .help("Append \(kind.displayName) to flow")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .themeSurface(model.activeTheme, cornerRadius: 9, strong: false, interactive: false)
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(tint.opacity(draggingLibraryKind == kind ? 0.85 : 0.28), lineWidth: 1)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named("studioRoot"))
                .onChanged { value in
                    draggingLibraryKind = kind
                    libraryDragLocation = value.location
                }
                .onEnded { value in
                    let dropLocation = value.location
                    if canvasFrameInStudio.contains(dropLocation) {
                        let localPoint = CGPoint(
                            x: dropLocation.x - canvasFrameInStudio.minX,
                            y: dropLocation.y - canvasFrameInStudio.minY
                        )
                        let canvasPoint = CGPoint(
                            x: (localPoint.x - canvasOffset.width) / canvasZoom,
                            y: (localPoint.y - canvasOffset.height) / canvasZoom
                        )
                        addStep(kind: kind, atCanvasPoint: canvasPoint)
                    }
                    draggingLibraryKind = nil
                }
        )
    }

    private func libraryDragGhost(for kind: VoiceMacroStepKind) -> some View {
        let tint = categoryTint(for: kind)
        let overCanvas = canvasFrameInStudio.contains(libraryDragLocation)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: iconName(for: kind))
                    .foregroundStyle(tint)
                Text(categoryBadge(for: kind))
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(tint)
                Spacer()
                if overCanvas {
                    Text("Drop to add")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.green)
                }
            }
            Text(kind.displayName)
                .font(.caption.weight(.semibold))
            Text(defaultStepHint(for: kind))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(width: 210)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(overCanvas ? Color.green : tint, lineWidth: 2)
        }
        .shadow(color: Color.black.opacity(0.32), radius: 12, y: 6)
    }

    // MARK: - Interactive Dot-Grid Node Canvas (Scroll Pan + Control+Scroll Zoom)

    private var flowCanvasPane: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // 1. Native NSView scroll-wheel monitor (pan on scroll, zoom on Control+scroll up/down, horizontal pan preserved)
                CanvasScrollEventCatcher { deltaX, deltaY, controlHeld, localCursor in
                    if controlHeld {
                        // Control + scroll up/down zooms in/out around cursor; left/right still pans horizontally!
                        if abs(deltaY) > 0.001 {
                            let zoomFactor = exp(deltaY * 0.012)
                            let oldZoom = canvasZoom
                            let newZoom = min(2.2, max(0.35, oldZoom * zoomFactor))
                            let ratio = newZoom / oldZoom
                            // Keep canvas point under cursor anchored
                            let newOffsetX = localCursor.x - (localCursor.x - canvasOffset.width) * ratio
                            let newOffsetY = localCursor.y - (localCursor.y - canvasOffset.height) * ratio
                            canvasZoom = newZoom
                            canvasOffset = CGSize(width: newOffsetX + deltaX, height: newOffsetY)
                            dragCanvasBase = canvasOffset
                        } else if abs(deltaX) > 0.001 {
                            canvasOffset.width += deltaX
                            dragCanvasBase = canvasOffset
                        }
                    } else {
                        // Plain scroll pans up/down and left/right naturally
                        canvasOffset = CGSize(
                            width: canvasOffset.width + deltaX,
                            height: canvasOffset.height + deltaY
                        )
                        dragCanvasBase = canvasOffset
                    }
                }
                .allowsHitTesting(false)

                // 2. Dot-matrix grid background + click-drag pan
                Canvas { ctx, size in
                    let spacing = max(14, 24 * canvasZoom)
                    let ox = canvasOffset.width.truncatingRemainder(dividingBy: spacing)
                    let oy = canvasOffset.height.truncatingRemainder(dividingBy: spacing)
                    let dotColor = (colorScheme == .dark ? Color.white : Color.black).opacity(0.15)
                    var x = ox
                    while x < size.width {
                        var y = oy
                        while y < size.height {
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)),
                                with: .color(dotColor)
                            )
                            y += spacing
                        }
                        x += spacing
                    }
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            canvasOffset = CGSize(
                                width: dragCanvasBase.width + value.translation.width,
                                height: dragCanvasBase.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            dragCanvasBase = canvasOffset
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { scale in
                            canvasZoom = min(2.2, max(0.35, magnifyBaseZoom * scale))
                        }
                        .onEnded { _ in
                            magnifyBaseZoom = canvasZoom
                        }
                )
                .onTapGesture {
                    selectedNodeID = Self.triggerNodeID
                }

                // 3. Cubic Bézier edges layer
                Canvas { ctx, _ in
                    let orderedIDs = [Self.triggerNodeID] + draftSteps.map(\.id)
                    for idx in 0..<max(0, orderedIDs.count - 1) {
                        let fromID = orderedIDs[idx]
                        let toID = orderedIDs[idx + 1]
                        guard let p0 = outputPortScreenPoint(for: fromID),
                              let p1 = inputPortScreenPoint(for: toID) else { continue }
                        drawBezierEdge(in: &ctx, from: p0, to: p1, highlighted: selectedNodeID == fromID || selectedNodeID == toID)
                    }

                    if let sourceID = wiringFromNodeID,
                       let startPt = outputPortScreenPoint(for: sourceID) {
                        let endPt = CGPoint(
                            x: wiringCursorCanvasPoint.x * canvasZoom + canvasOffset.width,
                            y: wiringCursorCanvasPoint.y * canvasZoom + canvasOffset.height
                        )
                        drawBezierEdge(in: &ctx, from: startPt, to: endPt, highlighted: true, dashed: true)
                    }
                }
                .allowsHitTesting(false)

                // 4. Trigger Node
                flowNodeView(
                    id: Self.triggerNodeID,
                    title: draftName.isEmpty ? "Voice Trigger" : draftName,
                    subtitle: triggerPreviewText,
                    badge: "TRIGGER",
                    icon: "mic.fill",
                    tint: activeAccent,
                    stepIndex: nil
                )

                // 5. Step Nodes
                ForEach(Array(draftSteps.enumerated()), id: \.element.id) { idx, step in
                    flowNodeView(
                        id: step.id,
                        title: step.kind.displayName,
                        subtitle: step.template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? defaultStepHint(for: step.kind)
                            : step.template,
                        badge: categoryBadge(for: step.kind),
                        icon: iconName(for: step.kind),
                        tint: categoryTint(for: step.kind),
                        stepIndex: idx
                    )
                }

                // Floating re-open Library tab when collapsed
                if !isLibraryOpen {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            isLibraryOpen = true
                        }
                    } label: {
                        Label("Nodes", systemImage: "chevron.right.to.line")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                    .padding(12)
                }

                // Floating canvas legend
                HStack(spacing: 8) {
                    Image(systemName: "hand.draw")
                    Text("Scroll: pan · ⌃+Scroll: zoom · Drag from left library to add · Drag right port → left port to reorder")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false, interactive: false)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .allowsHitTesting(false)
            }
            .clipped()
            .onChange(of: geo.size) { _, _ in
                if nodePositions.isEmpty {
                    autoLayoutNodes()
                }
            }
        }
    }

    @ViewBuilder
    private func flowNodeView(
        id: String,
        title: String,
        subtitle: String,
        badge: String,
        icon: String,
        tint: Color,
        stepIndex: Int?
    ) -> some View {
        let pos = nodePositions[id] ?? CGPoint(x: 160, y: 200)
        let isSelected = selectedNodeID == id
        let screenPos = CGPoint(
            x: pos.x * canvasZoom + canvasOffset.width,
            y: pos.y * canvasZoom + canvasOffset.height
        )

        ZStack {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icon)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(tint)
                    Text(badge)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(tint)
                    Spacer()
                    if let stepIndex {
                        Text("STEP \(stepIndex + 1)")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(.secondary)
                    } else {
                        Circle()
                            .fill(draftEnabled ? Color.green : Color.secondary)
                            .frame(width: 7, height: 7)
                    }
                }

                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)

                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(width: Self.nodeWidth, height: Self.nodeHeight, alignment: .topLeading)
            .themeSurface(model.activeTheme, cornerRadius: 12, strong: isSelected, interactive: false)
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(isSelected ? tint : tint.opacity(colorScheme == .dark ? 0.34 : 0.42), lineWidth: isSelected ? 2.0 : 1.0)
            }
            .shadow(
                color: isSelected ? tint.opacity(colorScheme == .dark ? 0.28 : 0.22) : Color.black.opacity(colorScheme == .dark ? 0.22 : 0.08),
                radius: isSelected ? 12 : 5,
                y: 3
            )

            // Input port (left) for non-trigger nodes
            if stepIndex != nil {
                Circle()
                    .fill(tint)
                    .frame(width: 11, height: 11)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                    .offset(x: -Self.nodeWidth * 0.5)
            }

            // Output port (right)
            Circle()
                .fill(tint)
                .frame(width: 12, height: 12)
                .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                .offset(x: Self.nodeWidth * 0.5)
                .gesture(
                    DragGesture(coordinateSpace: .named("flowCanvas"))
                        .onChanged { value in
                            wiringFromNodeID = id
                            let nodeBase = nodePositions[id] ?? .zero
                            wiringCursorCanvasPoint = CGPoint(
                                x: nodeBase.x + Self.nodeWidth * 0.5 + value.translation.width / canvasZoom,
                                y: nodeBase.y + value.translation.height / canvasZoom
                            )
                        }
                        .onEnded { _ in
                            completePortWire(from: id, at: wiringCursorCanvasPoint)
                            wiringFromNodeID = nil
                        }
                )
        }
        .scaleEffect(canvasZoom)
        .position(screenPos)
        .onTapGesture {
            selectedNodeID = id
        }
        .gesture(
            DragGesture()
                .onChanged { value in
                    if draggingNodeID != id {
                        draggingNodeID = id
                        dragNodeOrigin = nodePositions[id] ?? CGPoint(x: 160, y: 200)
                        selectedNodeID = id
                    }
                    nodePositions[id] = CGPoint(
                        x: dragNodeOrigin.x + value.translation.width / canvasZoom,
                        y: dragNodeOrigin.y + value.translation.height / canvasZoom
                    )
                }
                .onEnded { _ in
                    draggingNodeID = nil
                }
        )
    }

    // MARK: - Right Inspector Sidebar (Node Explanation + Prompts + Accordioned Ask AI with Lowered Step Summary)

    private var inspectorSidebar: some View {
        VStack(spacing: 0) {
            // Accordioned "Ask AI" drawer at the top of the right panel:
            // Expanding it opens the Flow AI Assistant and lowers the active step card to the bottom footer!
            askAIAccordionHeader

            if askAIAccordionExpanded {
                askAIAssistantBody
                Spacer(minLength: 0)
                Divider().opacity(0.35)
                loweredBottomStepSummaryCard
            } else {
                Divider().opacity(0.35)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        inspectorMainContent
                    }
                    .padding(14)
                }
            }
        }
    }

    private var askAIAccordionHeader: some View {
        Button {
            withAnimation(.snappy(duration: 0.22)) {
                askAIAccordionExpanded.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ask AI")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(askAIAccordionExpanded
                        ? "Click to return to step editor"
                        : "Build flows, edit nodes, or explain library")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: askAIAccordionExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color.purple.opacity(askAIAccordionExpanded ? 0.14 : 0.06))
    }

    private var askAIAssistantBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Flow Architect (\(model.resolvedUnifiedAILabel)) knows all \(VoiceFlowNodeCatalog.allSpecs.count) nodes and can build, add, edit, or reorder steps directly on the canvas.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                TextEditor(text: $askAIHelperPrompt)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 82)
                    .padding(6)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

                HStack(spacing: 8) {
                    Button {
                        Task { await runAskAIFlowHelper() }
                    } label: {
                        if isAskingFlowAI {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("Run Flow AI", systemImage: "wand.and.stars")
                        }
                    }
                    .buttonStyle(OmniProminentButtonStyle(tint: .purple, size: .small))
                    .disabled(isAskingFlowAI || askAIHelperPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if undoFlowSnapshot != nil {
                        Button("Undo AI Edit") {
                            restoreUndoSnapshot()
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                }

                // Quick starter prompts so users discover the AI's Flow-Building tools right away
                VStack(alignment: .leading, spacing: 4) {
                    Text("Try asking:")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach([
                        "Build a flow that grabs highlighted text, translates it to Spanish, and copies it",
                        "Add a screen capture node before Ask AI to debug errors",
                        "Which nodes should I use for meeting follow-ups?",
                    ], id: \.self) { sample in
                        Button {
                            askAIHelperPrompt = sample
                        } label: {
                            Text("“\(sample)”")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !askAIAppliedActions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Applied Canvas Changes")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                        ForEach(askAIAppliedActions, id: \.self) { action in
                            Text("✓ \(action)")
                                .font(.caption2)
                                .foregroundStyle(.primary)
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                if !askAIHelperReply.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(askAIAppliedActions.isEmpty ? "AI Response" : "Architect Notes")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(askAIHelperReply)
                            .font(.system(.caption2))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

                        if askAIAppliedActions.isEmpty, let idx = selectedStepIndex {
                            Button("Apply Text as Template to Step #\(idx + 1)") {
                                undoFlowSnapshot = (draftName, draftTriggersText, draftSteps)
                                draftSteps[idx].template = askAIHelperReply
                                withAnimation(.snappy(duration: 0.2)) {
                                    askAIAccordionExpanded = false
                                }
                            }
                            .buttonStyle(OmniProminentButtonStyle(tint: activeAccent, size: .mini))
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private var loweredBottomStepSummaryCard: some View {
        Button {
            withAnimation(.snappy(duration: 0.22)) {
                askAIAccordionExpanded = false
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                if let idx = selectedStepIndex {
                    let step = draftSteps[idx]
                    HStack(spacing: 6) {
                        Image(systemName: iconName(for: step.kind))
                            .foregroundStyle(categoryTint(for: step.kind))
                        Text("Step \(idx + 1) · \(step.kind.displayName)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    Text(detailedNodeExplanation(for: step.kind))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "mic.fill")
                            .foregroundStyle(activeAccent)
                        Text("Trigger · \(draftName.isEmpty ? "Voice Flow" : draftName)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.up")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    Text("Starts when you speak \(triggerPreviewText) or press its shortcut.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var inspectorMainContent: some View {
        if selectedNodeID == Self.triggerNodeID || selectedStepIndex == nil {
            Label("Flow Trigger", systemImage: "mic.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(activeAccent)

            Text("The entry point of your workflow. Speak any trigger phrase below (or press its optional keyboard hotkey) to run all connected steps in order.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

            Toggle("Flow Enabled", isOn: $draftEnabled)
                .font(.callout)

            VStack(alignment: .leading, spacing: 4) {
                Text("Flow Name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("e.g. Ship Release Notes", text: $draftName)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Manual Keyboard Hotkey (Optional)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                InlineHotkeyRecorderPill(
                    binding: draftHotkey,
                    theme: model.activeTheme,
                    allowClear: true
                ) { newBinding in
                    draftHotkey = newBinding
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Spoken Trigger Phrases (one per line)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: $draftTriggersText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 92)
                    .padding(6)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                Text("Speak any of these phrases followed by optional details (`{{input}}`) to run this flow.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if !selectedMacroID.hasPrefix("builtin.") {
                Divider().opacity(0.35)
                Button("Delete Custom Flow", role: .destructive) {
                    model.deleteVoiceActionMacro(id: selectedMacroID)
                    if let first = model.preferences.nextGenVoice.voiceActionMacros.first {
                        selectedMacroID = first.id
                        loadMacro(id: first.id)
                    } else {
                        createNewFlow()
                    }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }
        } else if let idx = selectedStepIndex {
            let step = draftSteps[idx]
            HStack {
                Label("Step \(idx + 1)", systemImage: iconName(for: step.kind))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(categoryTint(for: step.kind))
                Spacer()
                Button {
                    moveStep(at: idx, offset: -1)
                } label: {
                    Image(systemName: "arrow.left")
                }
                .disabled(idx == 0)
                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))

                Button {
                    moveStep(at: idx, offset: 1)
                } label: {
                    Image(systemName: "arrow.right")
                }
                .disabled(idx >= draftSteps.count - 1)
                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
            }

            // Clear explanation of what this node does
            VStack(alignment: .leading, spacing: 4) {
                Text(step.kind.displayName)
                    .font(.caption.weight(.semibold))
                Text(detailedNodeExplanation(for: step.kind))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

            VStack(alignment: .leading, spacing: 4) {
                Text("Node Action")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker("Action", selection: Binding(
                    get: { draftSteps[idx].kind },
                    set: { draftSteps[idx].kind = $0 }
                )) {
                    let pickerKinds = draftSteps[idx].kind == .sendToInferno
                        ? VoiceMacroStepKind.allCases
                        : VoiceMacroStepKind.libraryCases
                    ForEach(pickerKinds, id: \.self) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Prompt / Output Template")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextEditor(text: Binding(
                    get: { draftSteps[idx].template },
                    set: { draftSteps[idx].template = $0 }
                ))
                .font(.system(.caption, design: .monospaced))
                .frame(height: 132)
                .padding(6)
                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

                Text("Click a variable to insert:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 94))], spacing: 5) {
                    ForEach(["{{input}}", "{{previous}}", "{{selection}}", "{{clipboard}}", "{{window_context}}", "{{date}}"], id: \.self) { token in
                        Button(token) {
                            let current = draftSteps[idx].template
                            draftSteps[idx].template = current.isEmpty ? token : "\(current) \(token)"
                        }
                        .font(.system(size: 10, design: .monospaced))
                        .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                    }
                }
            }

            Divider().opacity(0.35)

            Button("Remove Node", role: .destructive) {
                let removedID = draftSteps[idx].id
                draftSteps.remove(at: idx)
                nodePositions.removeValue(forKey: removedID)
                selectedNodeID = draftSteps.indices.contains(max(0, idx - 1))
                    ? draftSteps[max(0, idx - 1)].id
                    : Self.triggerNodeID
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
        }
    }

    // MARK: - Helpers & Geometry

    private func runAskAIFlowHelper() async {
        let userRequest = askAIHelperPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userRequest.isEmpty else { return }
        isAskingFlowAI = true
        askAIAppliedActions = []
        defer { isAskingFlowAI = false }

        let currentStepsSummary: String = {
            if draftSteps.isEmpty { return "(empty canvas — no nodes yet)" }
            return draftSteps.enumerated().map { idx, step in
                let selectedTag = (step.id == selectedNodeID) ? " [SELECTED]" : ""
                let tpl = step.template.isEmpty ? "(no template)" : step.template.replacingOccurrences(of: "\n", with: "\\n")
                return "\(idx + 1). `\(step.kind.rawValue)` (\(step.kind.displayName))\(selectedTag) | template: \(tpl)"
            }.joined(separator: "\n")
        }()

        let triggersList = draftTriggersText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")

        let system = OmniAIToolRegistry.voiceFlowStudioSystemPrompt()
        let prompt = """
        Current Flow on Canvas:
        - Name: \(draftName.isEmpty ? "Untitled Flow" : draftName)
        - Spoken triggers: \(triggersList.isEmpty ? "(none)" : triggersList)
        - Selected node: \(selectedStepIndex.map { "Step #\($0 + 1) (\(draftSteps[$0].kind.rawValue))" } ?? "Trigger node")
        - Steps:
        \(currentStepsSummary)

        User request: \(userRequest)
        """

        if let rawReply = await model.runUnifiedAIPrompt(systemPrompt: system, userPrompt: prompt, sanitize: false),
           !rawReply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let parsed = OmniAIToolParser.parse(rawReply)
            if !parsed.calls.isEmpty {
                let applied = applyFlowStudioToolCalls(parsed.calls)
                askAIAppliedActions = applied
                askAIHelperReply = parsed.cleanText
            } else {
                askAIHelperReply = parsed.cleanText.isEmpty
                    ? rawReply.trimmingCharacters(in: .whitespacesAndNewlines)
                    : parsed.cleanText
            }
        } else {
            askAIHelperReply = "Could not reach your configured AI engine. Check Settings → AI to select an active agent, API provider, or Local MLX model."
        }
    }

    private func applyFlowStudioToolCalls(_ calls: [OmniAIToolCall]) -> [String] {
        undoFlowSnapshot = (draftName, draftTriggersText, draftSteps)
        var receipts: [String] = []
        var mutatedCanvas = false

        for call in calls.prefix(8) {
            let args = call.arguments
            switch call.name {
            case "replace_flow":
                if let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    draftName = name
                }
                if let triggers = args["triggers"] as? [String] {
                    let cleaned = triggers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if !cleaned.isEmpty {
                        draftTriggersText = cleaned.joined(separator: "\n")
                    }
                }
                if let rawSteps = args["steps"] as? [[String: Any]] {
                    let built: [VoiceMacroStep] = rawSteps.compactMap { item in
                        guard let rawKind = (item["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                              let kind = VoiceMacroStepKind(rawValue: rawKind),
                              kind != .sendToInferno else {
                            return nil
                        }
                        let tpl = (item["template"] as? String) ?? defaultTemplate(for: kind)
                        return VoiceMacroStep(kind: kind, template: tpl)
                    }
                    if !built.isEmpty {
                        draftSteps = built
                        selectedNodeID = built.first?.id ?? Self.triggerNodeID
                        mutatedCanvas = true
                        receipts.append("Built flow “\(draftName)” with \(built.count) nodes")
                    }
                }

            case "add_node":
                guard let rawKind = (args["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let kind = VoiceMacroStepKind(rawValue: rawKind),
                      kind != .sendToInferno else { continue }
                let tpl = (args["template"] as? String) ?? defaultTemplate(for: kind)
                let newStep = VoiceMacroStep(kind: kind, template: tpl)
                if let oneBased = (args["index"] as? Int) ?? (args["index"] as? NSNumber)?.intValue {
                    let insertIdx = max(0, min(oneBased - 1, draftSteps.count))
                    draftSteps.insert(newStep, at: insertIdx)
                    receipts.append("Inserted \(kind.displayName) at Step #\(insertIdx + 1)")
                } else {
                    draftSteps.append(newStep)
                    receipts.append("Added \(kind.displayName) as Step #\(draftSteps.count)")
                }
                selectedNodeID = newStep.id
                mutatedCanvas = true

            case "update_node":
                guard let oneBased = (args["step_index"] as? Int) ?? (args["step_index"] as? NSNumber)?.intValue else { continue }
                let idx = oneBased - 1
                guard draftSteps.indices.contains(idx) else { continue }
                if let rawKind = (args["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   let kind = VoiceMacroStepKind(rawValue: rawKind),
                   kind != .sendToInferno {
                    draftSteps[idx].kind = kind
                }
                if let tpl = args["template"] as? String {
                    draftSteps[idx].template = tpl
                }
                selectedNodeID = draftSteps[idx].id
                receipts.append("Updated Step #\(oneBased) (\(draftSteps[idx].kind.displayName))")

            case "remove_node":
                guard let oneBased = (args["step_index"] as? Int) ?? (args["step_index"] as? NSNumber)?.intValue else { continue }
                let idx = oneBased - 1
                guard draftSteps.indices.contains(idx) else { continue }
                let removed = draftSteps.remove(at: idx)
                nodePositions.removeValue(forKey: removed.id)
                selectedNodeID = draftSteps.indices.contains(max(0, idx - 1))
                    ? draftSteps[max(0, idx - 1)].id
                    : Self.triggerNodeID
                mutatedCanvas = true
                receipts.append("Removed Step #\(oneBased) (\(removed.kind.displayName))")

            case "move_node":
                guard let fromOne = (args["from_index"] as? Int) ?? (args["from_index"] as? NSNumber)?.intValue,
                      let toOne = (args["to_index"] as? Int) ?? (args["to_index"] as? NSNumber)?.intValue else { continue }
                let fromIdx = fromOne - 1
                let toIdx = max(0, min(toOne - 1, draftSteps.count - 1))
                guard draftSteps.indices.contains(fromIdx), fromIdx != toIdx else { continue }
                let moved = draftSteps.remove(at: fromIdx)
                draftSteps.insert(moved, at: toIdx)
                selectedNodeID = moved.id
                mutatedCanvas = true
                receipts.append("Moved \(moved.kind.displayName) to Step #\(toIdx + 1)")

            case "set_flow_metadata":
                if let name = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    draftName = name
                    receipts.append("Renamed flow to “\(name)”")
                }
                if let triggers = args["triggers"] as? [String] {
                    let cleaned = triggers.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if !cleaned.isEmpty {
                        draftTriggersText = cleaned.joined(separator: "\n")
                        receipts.append("Updated triggers (\(cleaned.count))")
                    }
                }

            default:
                break
            }
        }

        if mutatedCanvas {
            withAnimation(.snappy(duration: 0.24)) {
                autoLayoutNodes()
            }
        }
        return receipts
    }

    private func restoreUndoSnapshot() {
        guard let snap = undoFlowSnapshot else { return }
        draftName = snap.name
        draftTriggersText = snap.triggers
        draftSteps = snap.steps
        undoFlowSnapshot = nil
        askAIAppliedActions = []
        withAnimation(.snappy(duration: 0.22)) {
            autoLayoutNodes()
        }
    }

    private var selectedStepIndex: Int? {
        guard let selectedNodeID else { return nil }
        return draftSteps.firstIndex(where: { $0.id == selectedNodeID })
    }

    private var triggerPreviewText: String {
        let phrases = draftTriggersText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if phrases.isEmpty {
            return "Add a spoken trigger phrase…"
        }
        return phrases.prefix(2).map { "“\($0)”" }.joined(separator: ", ")
    }

    private func loadMacro(id: String) {
        if let existing = model.preferences.nextGenVoice.voiceActionMacros.first(where: { $0.id == id }) {
            draftName = existing.name
            draftTriggersText = existing.triggers.joined(separator: "\n")
            draftEnabled = existing.enabled
            draftHotkey = existing.hotkey
            draftSteps = existing.steps
        }
        selectedNodeID = Self.triggerNodeID
        autoLayoutNodes()
    }

    private func createNewFlow() {
        let newID = "custom.flow.\(UUID().uuidString.prefix(8))"
        selectedMacroID = newID
        draftName = "New Voice Flow"
        draftTriggersText = "run my flow"
        draftEnabled = true
        draftHotkey = nil
        draftSteps = [
            VoiceMacroStep(kind: .captureActiveWindowContext),
            VoiceMacroStep(kind: .askAI, template: "Summarize this context and handle: {{input}}\n\nContext:\n{{window_context}}"),
            VoiceMacroStep(kind: .copyToClipboard, template: "{{previous}}"),
        ]
        selectedNodeID = Self.triggerNodeID
        autoLayoutNodes()
    }

    private func saveCurrentFlow() {
        let trimmedName = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let triggers = draftTriggersText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let finalName = trimmedName.isEmpty ? "Custom Voice Flow" : trimmedName
        let finalTriggers = triggers.isEmpty ? [finalName.lowercased()] : triggers

        let macro = VoiceActionMacro(
            id: selectedMacroID,
            name: finalName,
            triggers: finalTriggers,
            steps: draftSteps,
            enabled: draftEnabled,
            hotkey: draftHotkey
        )
        model.saveVoiceActionMacro(macro)
    }

    private func addStep(kind: VoiceMacroStepKind, atCanvasPoint dropPoint: CGPoint? = nil) {
        let step = VoiceMacroStep(kind: kind, template: defaultTemplate(for: kind))
        if let dropPoint {
            draftSteps.append(step)
            nodePositions[step.id] = dropPoint
        } else {
            let lastID = draftSteps.last?.id ?? Self.triggerNodeID
            let basePos = nodePositions[lastID] ?? CGPoint(x: 150, y: 220)
            draftSteps.append(step)
            nodePositions[step.id] = CGPoint(x: basePos.x + 270, y: basePos.y)
        }
        selectedNodeID = step.id
    }

    private func moveStep(at idx: Int, offset: Int) {
        let dest = idx + offset
        guard draftSteps.indices.contains(idx), draftSteps.indices.contains(dest) else { return }
        draftSteps.swapAt(idx, dest)
        autoLayoutNodes()
    }

    private func completePortWire(from sourceID: String, at canvasPoint: CGPoint) {
        let targetStep = draftSteps.first { step in
            guard step.id != sourceID, let pos = nodePositions[step.id] else { return false }
            let rect = CGRect(
                x: pos.x - Self.nodeWidth * 0.65,
                y: pos.y - Self.nodeHeight * 0.65,
                width: Self.nodeWidth * 1.3,
                height: Self.nodeHeight * 1.3
            )
            return rect.contains(canvasPoint)
        }
        guard let target = targetStep,
              let targetIdx = draftSteps.firstIndex(where: { $0.id == target.id }) else {
            return
        }

        let moved = draftSteps.remove(at: targetIdx)
        if sourceID == Self.triggerNodeID {
            draftSteps.insert(moved, at: 0)
        } else if let sourceIdx = draftSteps.firstIndex(where: { $0.id == sourceID }) {
            draftSteps.insert(moved, at: min(sourceIdx + 1, draftSteps.count))
        } else {
            draftSteps.append(moved)
        }
    }

    private func autoLayoutNodes() {
        var next: [String: CGPoint] = [:]
        let startX: CGFloat = 155
        let stepX: CGFloat = 272
        let rowY: CGFloat = 185
        let wrapRowOffset: CGFloat = 160

        next[Self.triggerNodeID] = CGPoint(x: startX, y: rowY)
        for (idx, step) in draftSteps.enumerated() {
            let slot = idx + 1
            let row = slot / 3
            let col = slot % 3
            let x = startX + CGFloat(col) * stepX
            let y = rowY + CGFloat(row) * wrapRowOffset
            next[step.id] = CGPoint(x: x, y: y)
        }
        nodePositions = next
        canvasOffset = .zero
        dragCanvasBase = .zero
    }

    private func outputPortScreenPoint(for id: String) -> CGPoint? {
        guard let pos = nodePositions[id] else { return nil }
        return CGPoint(
            x: (pos.x + Self.nodeWidth * 0.5) * canvasZoom + canvasOffset.width,
            y: pos.y * canvasZoom + canvasOffset.height
        )
    }

    private func inputPortScreenPoint(for id: String) -> CGPoint? {
        guard let pos = nodePositions[id] else { return nil }
        return CGPoint(
            x: (pos.x - Self.nodeWidth * 0.5) * canvasZoom + canvasOffset.width,
            y: pos.y * canvasZoom + canvasOffset.height
        )
    }

    private func drawBezierEdge(
        in ctx: inout GraphicsContext,
        from p0: CGPoint,
        to p1: CGPoint,
        highlighted: Bool,
        dashed: Bool = false
    ) {
        let dx = max(44, abs(p1.x - p0.x) * 0.45)
        let c1 = CGPoint(x: p0.x + dx, y: p0.y)
        let c2 = CGPoint(x: p1.x - dx, y: p1.y)

        var path = Path()
        path.move(to: p0)
        path.addCurve(to: p1, control1: c1, control2: c2)

        let strokeColor = highlighted ? activeAccent : activeAccent.opacity(0.58)
        let style = StrokeStyle(
            lineWidth: highlighted ? 2.5 : 1.8,
            lineCap: .round,
            dash: dashed ? [6, 5] : []
        )
        ctx.stroke(path, with: .color(strokeColor), style: style)

        var arrow = Path()
        arrow.move(to: CGPoint(x: p1.x - 8, y: p1.y - 4))
        arrow.addLine(to: p1)
        arrow.addLine(to: CGPoint(x: p1.x - 8, y: p1.y + 4))
        ctx.stroke(arrow, with: .color(strokeColor), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
    }

    private func categoryBadge(for kind: VoiceMacroStepKind) -> String {
        switch kind {
        case .stopActiveMeetingRecording, .summarizeActiveMeeting, .captureActiveWindowContext, .captureClipboard, .captureSelectedText, .captureScreenshot:
            return "CONTEXT"
        case .askAI, .rewriteWithTone, .translateText, .extractActionItems:
            return "AI TRANSFORM"
        case .sendToEmber, .sendToInferno, .runCommandModeAction, .openURLOrApp:
            return "AGENT / APP"
        case .saveToNotes, .copyToClipboard, .insertText, .speakSummary, .runShellCommand, .sendNotification:
            return "ACTION"
        }
    }

    private func categoryTint(for kind: VoiceMacroStepKind) -> Color {
        switch kind {
        case .stopActiveMeetingRecording, .summarizeActiveMeeting, .captureActiveWindowContext, .captureClipboard, .captureSelectedText, .captureScreenshot:
            return .cyan
        case .askAI, .rewriteWithTone, .translateText, .extractActionItems:
            return .purple
        case .sendToEmber, .sendToInferno, .runCommandModeAction, .openURLOrApp:
            return .orange
        case .saveToNotes, .copyToClipboard, .insertText, .speakSummary, .runShellCommand, .sendNotification:
            return .green
        }
    }

    private func iconName(for kind: VoiceMacroStepKind) -> String {
        switch kind {
        case .stopActiveMeetingRecording: return "stop.circle.fill"
        case .summarizeActiveMeeting: return "doc.text.magnifyingglass"
        case .captureActiveWindowContext: return "macwindow"
        case .captureClipboard: return "doc.on.clipboard"
        case .captureSelectedText: return "text.cursor"
        case .captureScreenshot: return "camera.viewfinder"
        case .askAI: return "sparkles"
        case .rewriteWithTone: return "wand.and.stars"
        case .translateText: return "globe"
        case .extractActionItems: return "checklist"
        case .sendToEmber: return "flame.fill"
        case .sendToInferno: return "bolt.fill"
        case .runCommandModeAction: return "command.square.fill"
        case .openURLOrApp: return "arrow.up.forward.app.fill"
        case .saveToNotes: return "note.text.badge.plus"
        case .copyToClipboard: return "doc.on.doc"
        case .insertText: return "text.insert"
        case .speakSummary: return "speaker.wave.2.fill"
        case .runShellCommand: return "terminal.fill"
        case .sendNotification: return "bell.badge.fill"
        }
    }

    private func defaultStepHint(for kind: VoiceMacroStepKind) -> String {
        switch kind {
        case .stopActiveMeetingRecording: return "Stops active call recording"
        case .summarizeActiveMeeting: return "Summarizes active meeting"
        case .captureActiveWindowContext: return "Reads active app & window text"
        case .captureClipboard: return "Reads current clipboard"
        case .captureSelectedText: return "Reads highlighted text in front app"
        case .captureScreenshot: return "Attaches live screen image to AI"
        case .askAI: return "Runs your configured AI prompt"
        case .rewriteWithTone: return "Rewrites text in a target tone/format"
        case .translateText: return "Translates text to target language"
        case .extractActionItems: return "Extracts Markdown checklist tasks"
        case .sendToEmber: return "Sends payload to Ember"
        case .sendToInferno: return "Retired — switch to Send to Ember"
        case .runCommandModeAction: return "Executes macOS Computer-Use command"
        case .openURLOrApp: return "Launches a macOS app or opens a URL"
        case .saveToNotes: return "Creates an Editor Note"
        case .copyToClipboard: return "Copies output to clipboard"
        case .insertText: return "Inserts output at cursor"
        case .speakSummary: return "Speaks result aloud"
        case .runShellCommand: return "Runs zsh command & pipes stdout"
        case .sendNotification: return "Posts native macOS banner alert"
        }
    }

    private func detailedNodeExplanation(for kind: VoiceMacroStepKind) -> String {
        switch kind {
        case .stopActiveMeetingRecording:
            return "Ends any active meeting/call recording cleanly so downstream steps can summarize the finished transcript."
        case .summarizeActiveMeeting:
            return "Generates a structured summary with key decisions and action items from the latest meeting transcript and passes it to {{previous}}."
        case .captureActiveWindowContext:
            return "Inspects the foreground app, window title, and visible text so later steps can reference {{window_context}}."
        case .captureClipboard:
            return "Reads the current macOS clipboard text into {{clipboard}} and {{previous}} for downstream prompts."
        case .captureSelectedText:
            return "Captures whatever text is currently highlighted in the frontmost app into {{selection}} and {{previous}}."
        case .captureScreenshot:
            return "Captures a live ScreenCaptureKit snapshot of your active display and attaches it to downstream Ask AI / Extract Action Items / Computer-Use nodes."
        case .askAI:
            return "Sends the rendered prompt below (plus any captured screenshot) to your configured AI Engine and passes the model's answer into {{previous}}."
        case .rewriteWithTone:
            return "Rewrites {{previous}} using the style or format instruction below (e.g., Executive Email, Slack Message, Bullet Points) and outputs the result into {{previous}}."
        case .translateText:
            return "Translates {{previous}} naturally into the language specified below (e.g., Spanish, Japanese, French), or your default Translate language if left blank."
        case .extractActionItems:
            return "Extracts concrete tasks, owners, and due dates from {{previous}} (or a captured screenshot) into a clean Markdown checklist."
        case .sendToEmber:
            return "Delivers the rendered payload to your auto-discovered local Ember.app or configured remote Ember agent."
        case .sendToInferno:
            return "Inferno CLI has been retired. Switch this node to Send to Ember instead."
        case .runCommandModeAction:
            return "Executes a natural-language macOS desktop action (e.g., \"Open Safari and search for {{previous}}\") through OmniCadence's built-in Computer-Use Driver."
        case .openURLOrApp:
            return "Opens a URL (e.g. https://… or obsidian://…) in your default handler, or launches/focuses a macOS app by name (e.g. Safari, Slack, Notes)."
        case .saveToNotes:
            return "Creates a new timestamped document inside OmniCadence's built-in Editor Notes."
        case .copyToClipboard:
            return "Copies the rendered output to your macOS clipboard so you can paste it anywhere."
        case .insertText:
            return "Inserts the rendered output directly at your active text cursor."
        case .speakSummary:
            return "Speaks the rendered text aloud using macOS speech synthesis."
        case .runShellCommand:
            return "Runs a local zsh command and passes stdout into {{previous}}. Environment variables $OMNICADENCE_PREVIOUS, $OMNICADENCE_INPUT, $OMNICADENCE_SELECTION, and $OMNICADENCE_CLIPBOARD are set automatically."
        case .sendNotification:
            return "Displays a native macOS banner notification and updates the OmniCadence status bar with the rendered message."
        }
    }

    private func defaultTemplate(for kind: VoiceMacroStepKind) -> String {
        switch kind {
        case .askAI: return "Process this request concisely:\n{{input}}\n\nContext:\n{{previous}}"
        case .rewriteWithTone: return "Rewrite as a crisp, friendly executive Slack message."
        case .translateText: return "Spanish"
        case .extractActionItems: return "{{previous}}"
        case .runCommandModeAction: return "{{input}}"
        case .openURLOrApp: return "Safari"
        case .runShellCommand: return "echo \"$OMNICADENCE_PREVIOUS\""
        case .sendNotification, .saveToNotes, .copyToClipboard, .insertText, .sendToEmber, .sendToInferno, .speakSummary:
            return "{{previous}}"
        default:
            return ""
        }
    }
}

/// Installs a local scroll-wheel event monitor scoped to the canvas bounds so trackpad/mouse
/// scrolling pans vertically & horizontally, while Control+Scroll zooms smoothly around the pointer.
private struct CanvasScrollEventCatcher: NSViewRepresentable {
    let onScroll: (_ deltaX: CGFloat, _ deltaY: CGFloat, _ controlHeld: Bool, _ localPoint: CGPoint) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScroll: onScroll)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.attach(to: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onScroll = onScroll
        context.coordinator.attach(to: nsView)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var onScroll: (_ deltaX: CGFloat, _ deltaY: CGFloat, _ controlHeld: Bool, _ localPoint: CGPoint) -> Void
        private weak var hostView: NSView?
        nonisolated(unsafe) private var monitor: Any?

        init(onScroll: @escaping (_ deltaX: CGFloat, _ deltaY: CGFloat, _ controlHeld: Bool, _ localPoint: CGPoint) -> Void) {
            self.onScroll = onScroll
        }

        func attach(to view: NSView) {
            self.hostView = view
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self] event in
                let eventWindowNumber = event.windowNumber
                let locationInWindow = event.locationInWindow
                let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
                let dx = event.scrollingDeltaX * scale
                let dy = event.scrollingDeltaY * scale
                let controlHeld = event.modifierFlags.contains(.control)
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self,
                          let view = self.hostView,
                          let window = view.window,
                          eventWindowNumber == window.windowNumber else {
                        return false
                    }
                    let pointInView = view.convert(locationInWindow, from: nil)
                    guard view.bounds.contains(pointInView) else {
                        return false
                    }
                    let swiftUIPoint = CGPoint(x: pointInView.x, y: view.bounds.height - pointInView.y)
                    self.onScroll(dx, dy, controlHeld, swiftUIPoint)
                    return true
                }
                return handled ? nil : event
            }
        }

        func detach() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let multiplier = pow(10.0, CGFloat(places))
        return (self * multiplier).rounded() / multiplier
    }
}
