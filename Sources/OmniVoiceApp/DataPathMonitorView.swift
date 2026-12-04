import AppKit
import Foundation
import Observation
import OmniVoiceCore
import SwiftUI

enum DataPathStage: String, CaseIterable, Identifiable {
    case ears
    case eyes
    case memories
    case tier1
    case tier2
    case outputs

    var id: String { rawValue }
}

enum DataPathRouteDecision: String {
    case idle
    case localLfm3
    case toolCall
    case escalatedFrontier
    case directDictation
    case logicTranslated
}

struct DataPathTraceEvent: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let stage: DataPathStage
    let badge: String
    let message: String
    let latencyMs: Int?
    let isHighlight: Bool
    let isError: Bool
}

@Observable
@MainActor
final class DataPathMonitor {
    static let shared = DataPathMonitor()

    var isWindowOpen = false
    var activeStage: DataPathStage?
    var recentStages: Set<DataPathStage> = []
    var activeGraphNodeIDs: Set<String> = []
    var activeGraphEdgeIDs: Set<String> = []

    var currentFlowLabel = "Idle — drag/wire nodes above, dictate, or test \"Say this in Spanish...\" below"
    var routeDecision: DataPathRouteDecision = .idle

    // Live runtime telemetry
    var micLevel: Float = 0
    var isListening = false
    var activeASRLabel = "LFM3"
    var lastAudioSummary = "Waiting for voice or prompt"
    var targetAppLabel = "Active Window"

    var visionCapable = false
    var visionLoaded = false
    var visionStatusLabel = "Lazy · 0 MB RAM"
    var lastVisualDetail = "No screenshot attached"

    var memoryCount = 0
    var recalledSnippets: [String] = []
    var lastMemoryAction = "SQLite FTS5 Ready"

    var omniInstalled = false
    var omniLoaded = false
    var omniProviderID = "lfm3-omni-2b"
    var loadTimeMs: Int?
    var lastComplexityScore: Double = 0
    var lastRoutingReason = "Complexity & Logic router ready"
    var activeTier2Target = "Standby (Claude / Codex / Gemini)"

    var lastOutputKind = "Ready"
    var lastOutputPreview = "No output yet"
    var lastOutputLatencyMs: Int?
    var isSpeaking = false
    var lastMouthEngine = "Idle"

    var events: [DataPathTraceEvent] = []
    var isProbeRunning = false
    var isAnimatingEdges = false

    private var clearHighlightTask: Task<Void, Never>?

    private init() {}

    func syncStatus(_ status: OmniRuntimeStatus?, memoryCount: Int) {
        if self.memoryCount != memoryCount {
            self.memoryCount = memoryCount
        }
        guard let status else { return }
        if omniInstalled != status.installed { omniInstalled = status.installed }
        if omniLoaded != status.loaded { omniLoaded = status.loaded }
        if omniProviderID != status.providerID { omniProviderID = status.providerID }
        if loadTimeMs != status.loadTimeMs { loadTimeMs = status.loadTimeMs }
        let nextVisionCapable = status.visionCapable ?? (status.providerID == "lfm3-omni-2b")
        if visionCapable != nextVisionCapable { visionCapable = nextVisionCapable }
        let nextVisionLoaded = status.visionLoaded ?? false
        if visionLoaded != nextVisionLoaded { visionLoaded = nextVisionLoaded }
        let nextVisionLabel: String
        if nextVisionLoaded {
            nextVisionLabel = "Loaded (vision_encoder_q8)"
        } else if nextVisionCapable {
            nextVisionLabel = "Lazy · 0 MB RAM"
        } else {
            nextVisionLabel = "Escalates to Tier 2 Vision"
        }
        if visionStatusLabel != nextVisionLabel {
            visionStatusLabel = nextVisionLabel
        }
    }

    func updateMicLevel(_ level: Float) {
        guard isWindowOpen else { return }
        micLevel = min(1.0, max(0.0, level))
    }

    func beginEarsCapture(provider: String, targetApp: String?, isCommandMode: Bool = false) {
        recentStages = [.ears]
        activeStage = .ears
        activeGraphNodeIDs = ["ears"]
        activeGraphEdgeIDs = []
        isAnimatingEdges = false
        isListening = true
        activeASRLabel = provider
        targetAppLabel = (targetApp?.isEmpty == false ? targetApp : nil) ?? "Active Window"
        currentFlowLabel = isCommandMode ? "Command Mode listening…" : "Listening on 16 kHz mic…"
        lastAudioSummary = isCommandMode ? "Streaming VAD mic buffer" : "Capturing 16 kHz dictation"
        routeDecision = .idle
        record(stage: .ears, badge: "MIC", message: "Started \(provider) capture → \(targetAppLabel)")
    }

    func endEarsCapture(sampleCount16k: Int, durationMs: Int? = nil) {
        isListening = false
        micLevel = 0
        let secs = durationMs.map { String(format: "%.1fs", Double($0) / 1000.0) }
            ?? String(format: "%.1fs", Double(sampleCount16k) / 16_000.0)
        lastAudioSummary = "Captured \(secs) (16 kHz mono)"
        markActive(.tier1)
        currentFlowLabel = "Evaluating Logic Router & ONNX…"
        record(stage: .ears, badge: "16kHz", message: "Captured \(secs) audio", latencyMs: durationMs)
    }

    func recordVision(attached: Bool, detail: String) {
        if attached {
            markActive(.eyes)
            activeGraphNodeIDs.insert("eyes")
            visionStatusLabel = "Frame attached"
            lastVisualDetail = detail
            record(stage: .eyes, badge: "EYES", message: detail, isHighlight: true)
        } else {
            lastVisualDetail = detail
        }
    }

    func recordMemories(recalled: [OmniMemoryRecord], saved: OmniMemoryRecord? = nil) {
        if let saved {
            markActive(.memories)
            activeGraphNodeIDs.insert("mem-save")
            memoryCount = max(memoryCount + 1, 1)
            recalledSnippets = [saved.content]
            lastMemoryAction = "Saved to SQLite FTS5"
            record(stage: .memories, badge: "SAVE", message: "Stored [\(saved.category)] \"\(saved.content)\"", isHighlight: true)
            return
        }
        if !recalled.isEmpty {
            markActive(.memories)
            activeGraphNodeIDs.insert("mem-recall")
            recalledSnippets = recalled.prefix(3).map(\.content)
            lastMemoryAction = "Recalled \(recalled.count) fact(s)"
            record(stage: .memories, badge: "RECALL", message: "Injected \(recalled.count) SQLite memory fact(s)", isHighlight: true)
        } else {
            recalledSnippets = []
            lastMemoryAction = "No prior match"
        }
    }

    func recordGraphPlan(_ plan: ModularExecutionPlan, outputText: String? = nil, latencyMs: Int? = nil) {
        activeGraphNodeIDs.formUnion(plan.traversedNodeIDs)
        activeGraphEdgeIDs.formUnion(plan.traversedEdgeIDs)
        isAnimatingEdges = !activeGraphEdgeIDs.isEmpty
        lastComplexityScore = plan.complexityScore

        switch plan.action {
        case .translate:
            routeDecision = .logicTranslated
            let lang = plan.targetLanguage ?? "Spanish"
            lastRoutingReason = "\(plan.matchedRuleName ?? "Logic Router") → Translator (\(lang))"
            lastOutputKind = "Translated (\(lang))"
            if let outputText {
                lastOutputPreview = preview(outputText)
            }
            lastOutputLatencyMs = latencyMs
            currentFlowLabel = "Logic matched → Translated to \(lang)"
            record(
                stage: .tier1,
                badge: "LOGIC→\(lang.uppercased())",
                message: "Rule \"\(plan.matchedRuleName ?? "Match")\" stripped payload \"\(preview(plan.payloadText, limit: 45))\" → \(lang)",
                latencyMs: latencyMs,
                isHighlight: true
            )
        case .saveMemory:
            markActive(.memories)
            routeDecision = .localLfm3
            lastRoutingReason = "\(plan.matchedRuleName ?? "Logic") → SQLite Memory"
            currentFlowLabel = "Logic matched → Saved to Memory"
        case .tier1Local:
            markActive(.tier1)
            routeDecision = .localLfm3
        case .tier2Escalate:
            markActive(.tier2)
            routeDecision = .escalatedFrontier
        }
        scheduleClearHighlight()
    }

    func recordDictationPass(provider: String, style: String, polishedText: String, translated: Bool, latencyMs: Int?) {
        markActive(.tier1)
        markActive(.outputs)
        activeGraphNodeIDs.formUnion(["ears", "tier1-lfm3", "out-paste"])
        activeGraphEdgeIDs.formUnion(["e-ears-gate"])
        isAnimatingEdges = true
        routeDecision = translated ? .logicTranslated : .directDictation
        lastComplexityScore = 0.12
        lastRoutingReason = translated ? "Translated dictation pass" : "Single-pass ASR + \(style) cleanup"
        lastOutputKind = translated ? "Translated Paste" : "Pasted (\(provider))"
        lastOutputPreview = preview(polishedText)
        lastOutputLatencyMs = latencyMs
        currentFlowLabel = "Inserted into \(targetAppLabel)"
        record(
            stage: .outputs,
            badge: "PASTE",
            message: "\(provider) → \"\(preview(polishedText, limit: 60))\"",
            latencyMs: latencyMs,
            isHighlight: true
        )
        scheduleClearHighlight()
    }

    func recordRouterOutcome(_ routed: OmniRouteResult) {
        lastComplexityScore = routed.complexityScore
        lastRoutingReason = routed.reason
        if let recalled = routed.recalledMemories {
            recordMemories(recalled: recalled, saved: routed.savedMemory)
        } else if let saved = routed.savedMemory {
            recordMemories(recalled: [], saved: saved)
        }

        if routed.decision == "escalate" {
            routeDecision = .escalatedFrontier
            markActive(.tier1)
            markActive(.tier2)
            activeGraphNodeIDs.formUnion(["ears", "gate-complexity", "tier2-frontier"])
            activeGraphEdgeIDs.formUnion(["e-ears-gate", "e-gate-tier2"])
            isAnimatingEdges = true
            activeTier2Target = routed.toolName?.capitalized ?? "Frontier LLM"
            currentFlowLabel = "Complexity gate escalated → \(activeTier2Target)"
            record(
                stage: .tier2,
                badge: "TIER 2",
                message: "Escalated (score \(String(format: "%.2f", routed.complexityScore))): \(routed.reason)",
                latencyMs: routed.latencyMs,
                isHighlight: true
            )
        } else {
            routeDecision = routed.decision == "tool_call" ? .toolCall : .localLfm3
            markActive(.tier1)
            markActive(.outputs)
            activeGraphNodeIDs.formUnion(["ears", "gate-complexity", "tier1-lfm3"])
            activeGraphEdgeIDs.formUnion(["e-ears-gate", "e-gate-tier1"])
            isAnimatingEdges = true
            if routed.wavBase64 != nil {
                activeGraphNodeIDs.insert("out-mouth")
                activeGraphEdgeIDs.insert("e-tier1-mouth")
            }
            activeTier2Target = "Skipped (handled locally)"
            lastOutputKind = routed.toolName ?? "Tier 1 Local Answer"
            lastOutputPreview = preview(routed.text)
            lastOutputLatencyMs = routed.latencyMs
            currentFlowLabel = "Answered locally on Tier 1 in \(routed.latencyMs) ms"
            record(
                stage: .tier1,
                badge: "TIER 1",
                message: "LFM3 answered: \"\(preview(routed.text, limit: 60))\"",
                latencyMs: routed.latencyMs,
                isHighlight: true
            )
        }
        scheduleClearHighlight()
    }

    func recordTier2Completion(targetLabel: String, previewText: String, latencyMs: Int?) {
        markActive(.tier2)
        markActive(.outputs)
        activeGraphNodeIDs.formUnion(["tier2-frontier", "out-paste"])
        activeGraphEdgeIDs.insert("e-tier2-paste")
        isAnimatingEdges = true
        routeDecision = .escalatedFrontier
        activeTier2Target = targetLabel
        lastOutputKind = targetLabel
        lastOutputPreview = preview(previewText)
        lastOutputLatencyMs = latencyMs
        currentFlowLabel = "Tier 2 (\(targetLabel)) completed"
        record(stage: .outputs, badge: targetLabel, message: "Output: \"\(preview(previewText, limit: 60))\"", latencyMs: latencyMs, isHighlight: true)
        scheduleClearHighlight()
    }

    func recordCommandTool(tool: String, detail: String, isError: Bool = false) {
        markActive(.tier2)
        markActive(.outputs)
        lastOutputKind = "Tool: \(tool)"
        lastOutputPreview = preview(detail)
        currentFlowLabel = isError ? "Tool \(tool) failed" : "Executed tool \(tool)"
        record(stage: .outputs, badge: "TOOL", message: "\(tool): \(preview(detail, limit: 70))", isError: isError)
        scheduleClearHighlight()
    }

    func recordMouthStarted(engineLabel: String, text: String) {
        isSpeaking = true
        lastMouthEngine = engineLabel
        markActive(.outputs)
        activeGraphNodeIDs.insert("out-mouth")
        record(stage: .outputs, badge: "MOUTH", message: "\(engineLabel) speaking: \"\(preview(text, limit: 55))\"", isHighlight: true)
    }

    func recordMouthStopped() {
        isSpeaking = false
        scheduleClearHighlight()
    }

    func clearTrace() {
        events.removeAll()
        recalledSnippets.removeAll()
        activeGraphNodeIDs.removeAll()
        activeGraphEdgeIDs.removeAll()
        isAnimatingEdges = false
        currentFlowLabel = "Trace cleared — ready"
    }

    /// Runs an input prompt through the active `ModularSystemGraph` + live local/frontier backends.
    func runLiveProbe(prompt: String, model: AppModel, speakReply: Bool) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isProbeRunning else { return }
        isProbeRunning = true
        defer { isProbeRunning = false }

        let graph = model.preferences.nextGenVoice.modularSystemGraph
        let plan = ModularGraphEvaluator.evaluate(text: trimmed, hasImage: false, graph: graph)

        activeGraphNodeIDs = Set(plan.traversedNodeIDs)
        activeGraphEdgeIDs = Set(plan.traversedEdgeIDs)
        isAnimatingEdges = !activeGraphEdgeIDs.isEmpty
        lastAudioSummary = "Input: \"\(preview(trimmed, limit: 48))\""
        currentFlowLabel = "Running modular graph…"
        record(stage: .ears, badge: "INPUT", message: "\"\(trimmed)\"")

        let t0 = Date()
        do {
            let status = try? await model.engineClient.omniStatus()
            syncStatus(status, memoryCount: model.omniMemories.count)

            switch plan.action {
            case .translate:
                let targetLang = plan.targetLanguage ?? "Spanish"
                let langCode = Self.isoLanguageCode(for: targetLang)
                let translated: String
                if let direct = await model.translateTextZeroConfig(
                    plan.payloadText,
                    targetLanguageCode: langCode,
                    targetLanguageName: targetLang
                ) {
                    translated = direct
                } else {
                    let fallback = try await model.engineClient.omniRoute(
                        OmniRouteRequest(
                            text: "Translate the following into \(targetLang) and output ONLY the translation: \(plan.payloadText)",
                            vocabulary: model.preferences.dictionaryTerms,
                            speak: false,
                            hasActiveContext: false,
                            recallMemories: false
                        )
                    )
                    translated = fallback.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let elapsed = Int((Date().timeIntervalSince(t0) * 1000).rounded())
                recordGraphPlan(plan, outputText: translated, latencyMs: elapsed)
                record(stage: .outputs, badge: targetLang.uppercased(), message: "Result: \"\(translated)\"", latencyMs: elapsed, isHighlight: true)

                if plan.sendToMouth || speakReply {
                    OmniVoiceSpeaker.shared.speak(
                        translated,
                        engineClient: model.engineClient,
                        preferLfm3: status?.installed == true,
                        language: targetLang
                    )
                }

            case .saveMemory:
                let saved = try await model.engineClient.saveOmniMemory(
                    category: "fact",
                    content: plan.payloadText,
                    tags: [],
                    source: "flow_graph",
                    importance: 4
                )
                let elapsed = Int((Date().timeIntervalSince(t0) * 1000).rounded())
                recordGraphPlan(plan, outputText: "Remembered: \(saved.content)", latencyMs: elapsed)
                recordMemories(recalled: [], saved: saved)
                lastOutputKind = "Saved Memory"
                lastOutputPreview = saved.content
                await model.refreshOmniMemories()
                if plan.sendToMouth || speakReply {
                    OmniVoiceSpeaker.shared.speak(
                        "Remembered \(saved.content)",
                        engineClient: model.engineClient,
                        preferLfm3: status?.installed == true
                    )
                }

            case .tier1Local, .tier2Escalate:
                let routed = try await model.engineClient.omniRoute(
                    OmniRouteRequest(
                        text: trimmed,
                        vocabulary: model.preferences.dictionaryTerms,
                        speak: (plan.sendToMouth || speakReply) && (status?.installed == true),
                        hasActiveContext: false,
                        recallMemories: plan.useMemories
                    )
                )
                recordGraphPlan(plan, outputText: routed.text, latencyMs: routed.latencyMs)
                recordRouterOutcome(routed)
                await model.refreshOmniMemories()
                if let wavB64 = routed.wavBase64, let wavData = Data(base64Encoded: wavB64) {
                    OmniVoiceSpeaker.shared.playWavData(wavData)
                }
            }
        } catch {
            record(stage: .tier1, badge: "ERR", message: error.localizedDescription, isError: true)
            currentFlowLabel = "Probe failed: \(error.localizedDescription)"
        }
    }

    private func markActive(_ stage: DataPathStage) {
        activeStage = stage
        recentStages.insert(stage)
    }

    private func record(
        stage: DataPathStage,
        badge: String,
        message: String,
        latencyMs: Int? = nil,
        isHighlight: Bool = false,
        isError: Bool = false
    ) {
        let entry = DataPathTraceEvent(
            timestamp: Date(),
            stage: stage,
            badge: badge,
            message: message,
            latencyMs: latencyMs,
            isHighlight: isHighlight,
            isError: isError
        )
        events.insert(entry, at: 0)
        if events.count > 60 {
            events.removeLast(events.count - 60)
        }
    }

    private func scheduleClearHighlight() {
        clearHighlightTask?.cancel()
        clearHighlightTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled, let self else { return }
            self.activeStage = nil
            self.isAnimatingEdges = false
        }
    }

    private func preview(_ text: String, limit: Int = 85) -> String {
        let compact = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard compact.count > limit else { return compact.isEmpty ? "…" : compact }
        return String(compact.prefix(limit)) + "…"
    }

    static func isoLanguageCode(for name: String) -> String {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "spanish", "español", "es": "es"
        case "french", "français", "fr": "fr"
        case "german", "deutsch", "de": "de"
        case "italian", "italiano", "it": "it"
        case "portuguese", "pt": "pt"
        case "japanese", "ja": "ja"
        case "korean", "ko": "ko"
        case "chinese", "mandarin", "zh": "zh"
        case "arabic", "ar": "ar"
        default: "es"
        }
    }
}

// MARK: - React Flow-Style Modular System Studio + Live Tracer Window

struct DataPathMonitorView: View {
    @Bindable var model: AppModel
    @State private var monitor = DataPathMonitor.shared
    @State private var alwaysOnTop = true
    @State private var selectedNodeID: String? = "logic-spanish"
    @State private var isLibraryOpen = true
    @State private var isInspectorOpen = true

    // Canvas pan / zoom / node dragging / interactive wire drawing
    @State private var canvasOffset: CGSize = .zero
    @State private var dragCanvasBase: CGSize = .zero
    @State private var canvasZoom: CGFloat = 0.78
    @State private var magnifyBaseZoom: CGFloat = 0.78
    @State private var draggingNodeID: String?
    @State private var dragNodeOrigin: CGPoint = .zero
    @State private var draggingNodePosition: PipelinePoint?
    @State private var wiringFromNodeID: String?
    @State private var wiringFromPort: PipelinePortKind = .text
    @State private var wiringCursorPoint: CGPoint = .zero

    @State private var probeText = ""
    @State private var speakProbeReply = true

    private static let nodeWidth: CGFloat = 216
    private static let nodeHeight: CGFloat = 94

    private static let timeFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    private var graph: ModularSystemGraph {
        model.preferences.nextGenVoice.modularSystemGraph
    }

    var body: some View {
        let theme = model.activeTheme
        let accent = Color(themeColor: theme.accentColor)

        VStack(spacing: 0) {
            topToolbar(theme: theme, accent: accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            Divider().opacity(0.35)

            HStack(spacing: 0) {
                if isLibraryOpen {
                    nodeLibrarySidebar(theme: theme, accent: accent)
                        .frame(width: 200)
                    Divider().opacity(0.35)
                }

                reactFlowCanvas(theme: theme, accent: accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isInspectorOpen {
                    Divider().opacity(0.35)
                    inspectorSidebar(theme: theme, accent: accent)
                        .frame(width: 264)
                }
            }

            Divider().opacity(0.35)

            bottomLivePanel(theme: theme, accent: accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
        }
        .frame(minWidth: 960, minHeight: 620)
        .themeWindowBackground(theme)
        .background(WindowLevelSetter(floating: alwaysOnTop))
        .onAppear {
            monitor.isWindowOpen = true
        }
        .onDisappear {
            monitor.isWindowOpen = false
        }
        .task {
            var tick = 0
            while !Task.isCancelled {
                if let status = try? await model.engineClient.omniStatus() {
                    if tick % 5 == 0 {
                        await model.refreshOmniMemories()
                    }
                    monitor.syncStatus(status, memoryCount: model.omniMemories.count)
                }
                tick &+= 1
                try? await Task.sleep(for: .seconds(4.0))
            }
        }
    }

    // MARK: - Top Toolbar

    @ViewBuilder
    private func topToolbar(theme: OmniVoiceTheme, accent: Color) -> some View {
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { isLibraryOpen.toggle() }
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            .help("Toggle Module Library")

            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.title3.weight(.semibold))
                .foregroundStyle(accent)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text("Modular System Studio · Live Flow")
                        .font(.headline)
                        .fontDesign(theme.look.headerFontDesign)
                    OmniStatusPill(
                        title: monitor.omniLoaded ? "ONNX Warm" : (monitor.omniInstalled ? "ONNX Ready" : "Engine Ready"),
                        tint: monitor.omniLoaded ? .green : accent,
                        pulsing: monitor.omniLoaded || monitor.isListening || monitor.isSpeaking,
                        theme: theme
                    )
                    OmniStatusPill(
                        title: "\(monitor.memoryCount) Memories",
                        tint: .purple,
                        theme: theme
                    )
                }
                Text(monitor.currentFlowLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 4) {
                Button("-") { canvasZoom = max(0.5, canvasZoom - 0.1) }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                Text("\(Int((canvasZoom * 100).rounded()))%")
                    .font(.caption2.monospacedDigit())
                    .frame(width: 36)
                Button("+") { canvasZoom = min(1.5, canvasZoom + 0.1) }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                Button("Fit") {
                    withAnimation(.spring(duration: 0.25)) {
                        canvasOffset = .zero
                        canvasZoom = 0.78
                    }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }

            Toggle("Pin Top", isOn: $alwaysOnTop)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.caption)

            Button("Reset Graph") {
                model.resetModularSystemGraph()
                selectedNodeID = "logic-spanish"
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))

            Button {
                withAnimation(.easeInOut(duration: 0.16)) { isInspectorOpen.toggle() }
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            .help("Toggle Inspector")
        }
    }

    // MARK: - Left Module Library

    @ViewBuilder
    private func nodeLibrarySidebar(theme: OmniVoiceTheme, accent: Color) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("ADD MODULES")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)

                ForEach(PipelineNodeCategory.allCases, id: \.self) { category in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(category.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        let kinds = PipelineModuleKind.allCases.filter { $0.category == category }
                        ForEach(kinds) { kind in
                            Button {
                                addNodeToGraph(kind)
                            } label: {
                                HStack(spacing: 7) {
                                    Circle()
                                        .fill(Color(hexString: kind.accentHex))
                                        .frame(width: 8, height: 8)
                                    Image(systemName: kind.systemImage)
                                        .font(.caption)
                                        .frame(width: 16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(kind.defaultTitle)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        Text(kind.defaultSubtitle)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "plus")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(10)
        }
    }

    // MARK: - Interactive React Flow Canvas

    @ViewBuilder
    private func reactFlowCanvas(theme: OmniVoiceTheme, accent: Color) -> some View {
        let currentGraph = graph
        let nodeByID = Dictionary(uniqueKeysWithValues: currentGraph.nodes.map { ($0.id, $0) })

        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                // Static dotted grid + edge wires + live wire preview
                Canvas { ctx, size in
                    drawDottedGrid(ctx: ctx, size: size)
                    drawStaticEdges(ctx: ctx, edges: currentGraph.edges, nodeByID: nodeByID)
                    drawLiveWiringPreview(ctx: ctx, nodeByID: nodeByID)
                }
                .contentShape(Rectangle())
                .gesture(canvasPanGesture)
                .gesture(canvasMagnifyGesture)
                .onTapGesture {
                    wiringFromNodeID = nil
                    selectedNodeID = nil
                }

                // Animated pulse dots isolated strictly to their own lightweight overlay Canvas
                if monitor.isAnimatingEdges && !monitor.activeGraphEdgeIDs.isEmpty {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
                        let phase = timeline.date.timeIntervalSinceReferenceDate
                        Canvas { ctx, _ in
                            drawEdgePulses(ctx: ctx, edges: currentGraph.edges, nodeByID: nodeByID, phase: phase)
                        }
                    }
                    .allowsHitTesting(false)
                }

                // Clickable Edge Labels (click pill to inspect or remove wire)
                ForEach(currentGraph.edges) { edge in
                    edgeLabelButton(edge: edge, nodeByID: nodeByID, accent: accent)
                }

                // Draggable Module Nodes
                ForEach(currentGraph.nodes) { node in
                    nodeCardView(node: node, theme: theme, accent: accent)
                }
            }
            .clipped()
        }
    }

    private func drawDottedGrid(ctx: GraphicsContext, size: CGSize) {
        let spacing = max(14, 26 * canvasZoom)
        let offsetX = canvasOffset.width.truncatingRemainder(dividingBy: spacing)
        let offsetY = canvasOffset.height.truncatingRemainder(dividingBy: spacing)
        var gridPath = Path()
        var x = offsetX
        while x < size.width {
            var y = offsetY
            while y < size.height {
                gridPath.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                y += spacing
            }
            x += spacing
        }
        ctx.fill(gridPath, with: .color(Color.secondary.opacity(0.22)))
    }

    private func drawStaticEdges(ctx: GraphicsContext, edges: [PipelineEdge], nodeByID: [String: PipelineNode]) {
        for edge in edges {
            guard let src = nodeByID[edge.sourceNodeID], let dst = nodeByID[edge.targetNodeID] else { continue }
            let p0 = screenOutputPort(for: src)
            let p3 = screenInputPort(for: dst)
            let path = bezierPath(from: p0, to: p3)
            let isLit = monitor.activeGraphEdgeIDs.contains(edge.id)
            let wireColor = Color(hexString: edge.sourcePort.accentHex)

            ctx.stroke(
                path,
                with: .color(wireColor.opacity(isLit ? 0.95 : 0.42)),
                style: StrokeStyle(
                    lineWidth: isLit ? max(2.4, 3.2 * canvasZoom) : max(1.4, 2.0 * canvasZoom),
                    lineCap: .round
                )
            )
        }
    }

    private func drawEdgePulses(ctx: GraphicsContext, edges: [PipelineEdge], nodeByID: [String: PipelineNode], phase: TimeInterval) {
        let t = CGFloat((phase * 0.85).truncatingRemainder(dividingBy: 1.0))
        let r = max(3.5, 4.5 * canvasZoom)
        for edge in edges where monitor.activeGraphEdgeIDs.contains(edge.id) {
            guard let src = nodeByID[edge.sourceNodeID], let dst = nodeByID[edge.targetNodeID] else { continue }
            let p0 = screenOutputPort(for: src)
            let p3 = screenInputPort(for: dst)
            let pt = cubicBezierPoint(t: t, p0: p0, p3: p3)
            let wireColor = Color(hexString: edge.sourcePort.accentHex)
            ctx.fill(
                Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)),
                with: .color(wireColor)
            )
        }
    }

    private func drawLiveWiringPreview(ctx: GraphicsContext, nodeByID: [String: PipelineNode]) {
        guard let fromID = wiringFromNodeID,
              let src = nodeByID[fromID] else { return }
        let p0 = screenOutputPort(for: src)
        let path = bezierPath(from: p0, to: wiringCursorPoint)
        ctx.stroke(
            path,
            with: .color(Color(hexString: wiringFromPort.accentHex).opacity(0.9)),
            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 4])
        )
    }

    @ViewBuilder
    private func edgeLabelButton(edge: PipelineEdge, nodeByID: [String: PipelineNode], accent: Color) -> some View {
        if let src = nodeByID[edge.sourceNodeID], let dst = nodeByID[edge.targetNodeID] {
            let p0 = screenOutputPort(for: src)
            let p3 = screenInputPort(for: dst)
            let mid = cubicBezierPoint(t: 0.5, p0: p0, p3: p3)
            let isLit = monitor.activeGraphEdgeIDs.contains(edge.id)
            let label = edge.label ?? edge.sourcePort.rawValue

            Menu {
                Text("\(src.title) → \(dst.title)")
                Button("Remove Wire", role: .destructive) {
                    removeEdge(edge.id)
                }
            } label: {
                Text(label)
                    .font(.system(size: max(9, 10 * canvasZoom), weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(
                        Capsule().stroke(
                            isLit ? accent : Color(hexString: edge.sourcePort.accentHex).opacity(0.55),
                            lineWidth: isLit ? 1.4 : 0.8
                        )
                    )
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .position(mid)
        }
    }

    @ViewBuilder
    private func nodeCardView(node: PipelineNode, theme: OmniVoiceTheme, accent: Color) -> some View {
        let w = Self.nodeWidth * canvasZoom
        let h = Self.nodeHeight * canvasZoom
        let topLeft = screenPoint(for: effectivePosition(for: node))
        let isSelected = selectedNodeID == node.id
        let isLit = monitor.activeGraphNodeIDs.contains(node.id)
        let nodeAccent = Color(hexString: node.kind.accentHex)

        ZStack {
            OmniGlassCard(theme: theme, cornerRadius: 12 * canvasZoom, strong: isLit || isSelected, padding: 9 * canvasZoom) {
                VStack(alignment: .leading, spacing: 4 * canvasZoom) {
                    HStack(spacing: 5 * canvasZoom) {
                        Image(systemName: node.kind.systemImage)
                            .font(.system(size: 11 * canvasZoom, weight: .semibold))
                            .foregroundStyle(nodeAccent)
                        Text(node.title)
                            .font(.system(size: 11.5 * canvasZoom, weight: .semibold))
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Button {
                            toggleNodeEnabled(node.id)
                        } label: {
                            Circle()
                                .fill(node.enabled ? (isLit ? .green : nodeAccent) : Color.secondary.opacity(0.4))
                                .frame(width: 8 * canvasZoom, height: 8 * canvasZoom)
                        }
                        .buttonStyle(.plain)
                    }

                    Text(liveSubtitle(for: node))
                        .font(.system(size: 10 * canvasZoom))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Spacer(minLength: 0)

                    HStack(spacing: 4 * canvasZoom) {
                        Text(node.kind.category.title.uppercased())
                            .font(.system(size: 8.5 * canvasZoom, weight: .bold, design: .monospaced))
                            .foregroundStyle(nodeAccent)
                        Spacer()
                        if isLit {
                            Text("ACTIVE")
                                .font(.system(size: 8.5 * canvasZoom, weight: .bold, design: .monospaced))
                                .foregroundStyle(.green)
                        }
                    }
                }
            }
            .frame(width: w, height: h)
            .opacity(node.enabled ? 1.0 : 0.45)
            .overlay(
                RoundedRectangle(cornerRadius: 12 * canvasZoom, style: .continuous)
                    .stroke(isSelected ? accent : (isLit ? nodeAccent : Color.clear), lineWidth: isSelected ? 2 : 1.5)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                selectedNodeID = node.id
            }
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        selectedNodeID = node.id
                        if draggingNodeID != node.id {
                            draggingNodeID = node.id
                            dragNodeOrigin = CGPoint(x: node.position.x, y: node.position.y)
                        }
                        let nx = dragNodeOrigin.x + (value.translation.width / canvasZoom)
                        let ny = dragNodeOrigin.y + (value.translation.height / canvasZoom)
                        draggingNodePosition = PipelinePoint(x: nx, y: ny)
                    }
                    .onEnded { _ in
                        if let finalPos = draggingNodePosition {
                            commitNodePosition(node.id, to: finalPos)
                        }
                        draggingNodeID = nil
                        draggingNodePosition = nil
                    }
            )

            // Input Handle (left edge)
            if !node.kind.inputPorts.isEmpty {
                let inColor = Color(hexString: node.kind.inputPorts[0].accentHex)
                Circle()
                    .fill(inColor)
                    .overlay(Circle().stroke(Color.white.opacity(0.8), lineWidth: 1.2))
                    .frame(width: 11 * canvasZoom, height: 11 * canvasZoom)
                    .offset(x: -w / 2, y: 0)
            }

            // Output Handle (right edge) — drag to another node to create a live wire
            if let outPort = node.kind.outputPorts.first {
                let outColor = Color(hexString: outPort.accentHex)
                Circle()
                    .fill(outColor)
                    .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.4))
                    .frame(width: 12 * canvasZoom, height: 12 * canvasZoom)
                    .offset(x: w / 2, y: 0)
                    .help("Drag from output port onto another module to wire")
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                if wiringFromNodeID != node.id {
                                    wiringFromNodeID = node.id
                                    wiringFromPort = outPort
                                }
                                let origin = screenOutputPort(for: node)
                                wiringCursorPoint = CGPoint(
                                    x: origin.x + value.translation.width,
                                    y: origin.y + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                finishWireDrop()
                            }
                    )
            }
        }
        .position(x: topLeft.x + w / 2, y: topLeft.y + h / 2)
    }

    // MARK: - Right Node Inspector

    @ViewBuilder
    private func inspectorSidebar(theme: OmniVoiceTheme, accent: Color) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("NODE INSPECTOR")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)

                if let selectedID = selectedNodeID,
                   let idx = graph.nodes.firstIndex(where: { $0.id == selectedID }) {
                    let node = graph.nodes[idx]
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Image(systemName: node.kind.systemImage)
                                .foregroundStyle(Color(hexString: node.kind.accentHex))
                            Text(node.kind.defaultTitle)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }

                        Toggle("Module Enabled", isOn: bindingForNode(idx, keyPath: \.enabled))
                            .font(.caption)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Title")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            TextField("Node Title", text: bindingForNode(idx, keyPath: \.title))
                                .textFieldStyle(.roundedBorder)
                        }

                        moduleConfigFields(index: idx, node: node, accent: accent)

                        Divider().opacity(0.35)

                        Text("Wires")
                            .font(.caption.weight(.semibold))
                        let connectedEdges = graph.edges.filter { $0.sourceNodeID == node.id || $0.targetNodeID == node.id }
                        if connectedEdges.isEmpty {
                            Text("Drag the right dot of any module onto a target module to connect.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(connectedEdges) { edge in
                                HStack(spacing: 6) {
                                    let peerID = edge.sourceNodeID == node.id ? edge.targetNodeID : edge.sourceNodeID
                                    let arrow = edge.sourceNodeID == node.id ? "→" : "←"
                                    let peerTitle = graph.nodes.first(where: { $0.id == peerID })?.title ?? peerID
                                    Text("\(arrow) \(peerTitle)")
                                        .font(.caption2)
                                        .lineLimit(1)
                                    Spacer()
                                    Button {
                                        removeEdge(edge.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.caption2)
                                            .foregroundStyle(.red)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Divider().opacity(0.35)

                        if node.kind != .earsAudioIn {
                            Button("Delete Module", role: .destructive) {
                                deleteNode(node.id)
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    }
                } else {
                    Text("Click any node on the canvas to configure its triggers, language, complexity threshold, or wires.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private func moduleConfigFields(index idx: Int, node: PipelineNode, accent: Color) -> some View {
        switch node.kind {
        case .logicBranch:
            VStack(alignment: .leading, spacing: 6) {
                Text("Match Phrases (`|` separated)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextField(
                    "say this in spanish|in spanish",
                    text: bindingForNode(idx, keyPath: \.config.matchPattern)
                )
                .textFieldStyle(.roundedBorder)
                Toggle(
                    "Strip matched trigger prefix before forwarding",
                    isOn: bindingForNode(idx, keyPath: \.config.stripTriggerPrefix)
                )
                .font(.caption2)
            }
        case .translatorNode:
            VStack(alignment: .leading, spacing: 6) {
                Text("Target Language")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Picker("Language", selection: bindingForNode(idx, keyPath: \.config.targetLanguage)) {
                    ForEach(["Spanish", "French", "German", "Italian", "Portuguese", "Japanese", "Korean", "Chinese"], id: \.self) { lang in
                        Text(lang).tag(lang)
                    }
                }
                .labelsHidden()
            }
        case .complexityGate:
            VStack(alignment: .leading, spacing: 6) {
                let pct = Int((node.config.complexityThreshold * 100).rounded())
                Text("Escalation Threshold: \(pct)%")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Slider(
                    value: bindingForNode(idx, keyPath: \.config.complexityThreshold),
                    in: 0.15...0.95,
                    step: 0.05
                )
                .tint(accent)
            }
        case .tier2Frontier:
            VStack(alignment: .leading, spacing: 6) {
                Text("Target Agent ID (blank = Default)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                TextField("claude / codex / gemini", text: bindingForNode(idx, keyPath: \.config.agentID))
                    .textFieldStyle(.roundedBorder)
            }
        case .mouthTTS:
            Toggle(
                "Prefer LFM3 24 kHz Neural Voice",
                isOn: bindingForNode(idx, keyPath: \.config.preferNeuralVoice)
            )
            .font(.caption2)
        default:
            EmptyView()
        }
    }

    // MARK: - Bottom Trace + Interactive Probe Bar

    @ViewBuilder
    private func bottomLivePanel(theme: OmniVoiceTheme, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                LiveMicMeterView(monitor: monitor, accent: accent)
                Divider().frame(height: 14)
                Text("Last Output:")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(monitor.lastOutputPreview)
                    .font(.caption)
                    .lineLimit(1)
                Spacer()
                if !monitor.recalledSnippets.isEmpty {
                    Text("Memories: \(monitor.recalledSnippets.joined(separator: " · "))")
                        .font(.caption2)
                        .foregroundStyle(.purple)
                        .lineLimit(1)
                }
                Button("Clear Trace") {
                    monitor.clearTrace()
                }
                .controlSize(.mini)
                .buttonStyle(.bordered)
            }

            if !monitor.events.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(monitor.events.prefix(10)) { ev in
                            HStack(spacing: 8) {
                                Text(Self.timeFormatter.string(from: ev.timestamp))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(ev.badge)
                                    .font(.caption2.weight(.semibold).monospaced())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background((ev.isError ? Color.red : (ev.isHighlight ? accent : Color.secondary)).opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
                                    .foregroundStyle(ev.isError ? .red : (ev.isHighlight ? accent : .primary))
                                Text(ev.message)
                                    .font(.caption2)
                                    .lineLimit(1)
                                Spacer()
                                if let ms = ev.latencyMs {
                                    Text("\(ms) ms")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                .frame(height: 68)
            }

            HStack(spacing: 8) {
                TextField("Test any phrase through your live wired graph…", text: $probeText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        let q = probeText
                        probeText = ""
                        Task { await monitor.runLiveProbe(prompt: q, model: model, speakReply: speakProbeReply) }
                    }
                Toggle("Speak", isOn: $speakProbeReply)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Button(monitor.isProbeRunning ? "Running…" : "Run Flow") {
                    let q = probeText
                    probeText = ""
                    Task { await monitor.runLiveProbe(prompt: q, model: model, speakReply: speakProbeReply) }
                }
                .disabled(monitor.isProbeRunning || probeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .buttonStyle(.borderedProminent)
            }

            HStack(spacing: 6) {
                Text("Try live:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                ForEach([
                    "Say this in Spanish where is the coffee shop?",
                    "Remember that my staging port is 8840",
                    "What is 2 plus 2?",
                    "Ask Claude to debug this Tokio deadlock"
                ], id: \.self) { sample in
                    Button(sample) {
                        Task { await monitor.runLiveProbe(prompt: sample, model: model, speakReply: speakProbeReply) }
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                    .disabled(monitor.isProbeRunning)
                }
            }
        }
    }

    // MARK: - Geometry & Graph Mutators

    private func effectivePosition(for node: PipelineNode) -> PipelinePoint {
        if draggingNodeID == node.id, let dragPos = draggingNodePosition {
            return dragPos
        }
        return node.position
    }

    private func screenPoint(for p: PipelinePoint) -> CGPoint {
        CGPoint(x: p.x * canvasZoom + canvasOffset.width, y: p.y * canvasZoom + canvasOffset.height)
    }

    private func screenOutputPort(for node: PipelineNode) -> CGPoint {
        let p = screenPoint(for: effectivePosition(for: node))
        return CGPoint(x: p.x + Self.nodeWidth * canvasZoom, y: p.y + (Self.nodeHeight * canvasZoom) / 2)
    }

    private func screenInputPort(for node: PipelineNode) -> CGPoint {
        let p = screenPoint(for: effectivePosition(for: node))
        return CGPoint(x: p.x, y: p.y + (Self.nodeHeight * canvasZoom) / 2)
    }

    private func bezierPath(from p0: CGPoint, to p3: CGPoint) -> Path {
        let dx = max(44 * canvasZoom, abs(p3.x - p0.x) * 0.48)
        var path = Path()
        path.move(to: p0)
        path.addCurve(to: p3, control1: CGPoint(x: p0.x + dx, y: p0.y), control2: CGPoint(x: p3.x - dx, y: p3.y))
        return path
    }

    private func cubicBezierPoint(t: CGFloat, p0: CGPoint, p3: CGPoint) -> CGPoint {
        let dx = max(44 * canvasZoom, abs(p3.x - p0.x) * 0.48)
        let p1 = CGPoint(x: p0.x + dx, y: p0.y)
        let p2 = CGPoint(x: p3.x - dx, y: p3.y)
        let u = 1 - t
        let x = u * u * u * p0.x + 3 * u * u * t * p1.x + 3 * u * t * t * p2.x + t * t * t * p3.x
        let y = u * u * u * p0.y + 3 * u * u * t * p1.y + 3 * u * t * t * p2.y + t * t * t * p3.y
        return CGPoint(x: x, y: y)
    }

    private var canvasPanGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                canvasOffset = CGSize(
                    width: dragCanvasBase.width + value.translation.width,
                    height: dragCanvasBase.height + value.translation.height
                )
            }
            .onEnded { _ in
                dragCanvasBase = canvasOffset
            }
    }

    private var canvasMagnifyGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                canvasZoom = min(1.5, max(0.5, magnifyBaseZoom * value))
            }
            .onEnded { _ in
                magnifyBaseZoom = canvasZoom
            }
    }

    private func liveSubtitle(for node: PipelineNode) -> String {
        switch node.kind {
        case .earsAudioIn: monitor.lastAudioSummary
        case .eyesVisionIn: monitor.visionStatusLabel
        case .memoryRecall: "\(monitor.memoryCount) stored · \(monitor.lastMemoryAction)"
        case .logicBranch: node.config.matchPattern.isEmpty ? "No triggers configured" : node.config.matchPattern
        case .translatorNode: "Target → \(node.config.targetLanguage)"
        case .complexityGate: String(format: "Threshold ≥ %.2f · last %.2f", node.config.complexityThreshold, monitor.lastComplexityScore)
        case .tier1Lfm3: monitor.omniLoaded ? "\(monitor.omniProviderID) (Warm)" : "\(monitor.omniProviderID)"
        case .tier2Frontier: node.config.agentID.isEmpty ? monitor.activeTier2Target : node.config.agentID
        case .pasteOutput: monitor.lastOutputPreview
        case .mouthTTS: monitor.isSpeaking ? "Speaking (\(monitor.lastMouthEngine))" : "24 kHz ONNX / Fallback"
        case .memorySave: "Persist to SQLite FTS5"
        }
    }

    private func bindingForNode<Value>(_ index: Int, keyPath: WritableKeyPath<PipelineNode, Value>) -> Binding<Value> {
        Binding(
            get: { graph.nodes[index][keyPath: keyPath] },
            set: { newValue in
                var updated = graph
                guard updated.nodes.indices.contains(index) else { return }
                updated.nodes[index][keyPath: keyPath] = newValue
                model.setModularSystemGraph(updated)
            }
        )
    }

    private func commitNodePosition(_ id: String, to point: PipelinePoint) {
        var updated = graph
        guard let idx = updated.nodes.firstIndex(where: { $0.id == id }) else { return }
        updated.nodes[idx].position = point
        model.setModularSystemGraph(updated)
    }

    private func toggleNodeEnabled(_ id: String) {
        var updated = graph
        guard let idx = updated.nodes.firstIndex(where: { $0.id == id }) else { return }
        updated.nodes[idx].enabled.toggle()
        model.setModularSystemGraph(updated)
    }

    private func addNodeToGraph(_ kind: PipelineModuleKind) {
        var updated = graph
        let offsetIndex = Double(updated.nodes.count % 5) * 28.0
        let baseX: Double = switch kind.category {
        case .input: 60
        case .memory: 290
        case .logic: 340
        case .compute: 600
        case .output: 1080
        }
        var cfg = PipelineNodeConfig()
        var title = kind.defaultTitle
        if kind == .logicBranch {
            title = "Logic · Custom Phrase"
            cfg.matchPattern = "say this in french|in french"
        } else if kind == .translatorNode {
            title = "Translator · French"
            cfg.targetLanguage = "French"
        }
        let node = PipelineNode(
            kind: kind,
            title: title,
            position: PipelinePoint(x: baseX + offsetIndex, y: 120 + offsetIndex),
            config: cfg
        )
        updated.nodes.append(node)
        selectedNodeID = node.id
        model.setModularSystemGraph(updated)
    }

    private func finishWireDrop() {
        defer { wiringFromNodeID = nil }
        guard let srcID = wiringFromNodeID else { return }
        let dropPoint = wiringCursorPoint
        let targetNode = graph.nodes.first { candidate in
            guard candidate.id != srcID, !candidate.kind.inputPorts.isEmpty else { return false }
            let p = screenPoint(for: candidate.position)
            let rect = CGRect(
                x: p.x - 16,
                y: p.y - 8,
                width: Self.nodeWidth * canvasZoom + 24,
                height: Self.nodeHeight * canvasZoom + 16
            )
            return rect.contains(dropPoint)
        }
        guard let dst = targetNode else { return }
        var updated = graph
        let alreadyExists = updated.edges.contains { $0.sourceNodeID == srcID && $0.targetNodeID == dst.id }
        guard !alreadyExists else { return }
        let dstPort = dst.kind.inputPorts.contains(wiringFromPort) ? wiringFromPort : (dst.kind.inputPorts.first ?? .text)
        let label = wiringFromPort == .condition ? "Match" : dstPort.rawValue.capitalized
        updated.edges.append(
            PipelineEdge(
                sourceNodeID: srcID,
                sourcePort: wiringFromPort,
                targetNodeID: dst.id,
                targetPort: dstPort,
                label: label
            )
        )
        model.setModularSystemGraph(updated)
    }

    private func removeEdge(_ id: String) {
        var updated = graph
        updated.edges.removeAll { $0.id == id }
        model.setModularSystemGraph(updated)
    }

    private func deleteNode(_ id: String) {
        var updated = graph
        updated.nodes.removeAll { $0.id == id }
        updated.edges.removeAll { $0.sourceNodeID == id || $0.targetNodeID == id }
        if selectedNodeID == id { selectedNodeID = nil }
        model.setModularSystemGraph(updated)
    }
}

private struct LiveMicMeterView: View {
    let monitor: DataPathMonitor
    let accent: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "waveform")
                .font(.caption)
                .foregroundStyle(monitor.isListening ? .green : accent)
            ProgressView(value: Double(monitor.micLevel), total: 1.0)
                .frame(width: 68)
                .tint(monitor.isListening ? .green : accent)
        }
    }
}

private struct WindowLevelSetter: NSViewRepresentable {
    let floating: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let target: NSWindow.Level = floating ? .floating : .normal
        DispatchQueue.main.async {
            if view.window?.level != target {
                view.window?.level = target
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let target: NSWindow.Level = floating ? .floating : .normal
        guard nsView.window?.level != target else { return }
        DispatchQueue.main.async {
            if nsView.window?.level != target {
                nsView.window?.level = target
            }
        }
    }
}

private extension Color {
    init(hexString: String) {
        var value: UInt64 = 0
        for byte in hexString.utf8 {
            let digit: UInt64
            switch byte {
            case 48...57: digit = UInt64(byte - 48)       // '0'...'9'
            case 65...70: digit = UInt64(byte - 55)       // 'A'...'F'
            case 97...102: digit = UInt64(byte - 87)      // 'a'...'f'
            default: continue
            }
            value = (value << 4) | digit
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
