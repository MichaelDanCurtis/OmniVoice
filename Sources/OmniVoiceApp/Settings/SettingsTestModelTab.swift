import AppKit
import SwiftUI
import OmniVoiceCore

private struct TestModelTurn: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let inputLabel: String
    let responseText: String
    let decision: String
    let latencyMs: Int
    let pureKvMode: Bool
    let toolName: String?
    let reason: String
    let recalledCount: Int
    let isError: Bool
}

struct TestModelSandboxView: View {
    @Bindable var model: AppModel

    @State private var runtimeStatus: OmniRuntimeStatus?
    @State private var kvStatus: OmniKvMemoryStatus?
    @State private var factDraft: String = ""
    @State private var promptDraft: String = ""
    @State private var pureKvMode: Bool = true
    @State private var speakReplies: Bool = false
    @State private var isBusy: Bool = false
    @State private var statusBanner: String?
    @State private var statusIsError: Bool = false
    @State private var turns: [TestModelTurn] = []

    @State private var isRecordingVoice: Bool = false
    @State private var recordingStartedAt: Date?
    @State private var captureService = AudioCaptureService()

    private let maxKvTokens = 1536

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            kvMemoryStatusCard
            teachMemoryCard
            sandboxPromptCard
            transcriptFeedCard
        }
        .task {
            await refreshStatus()
        }
        .onDisappear {
            if isRecordingVoice {
                captureService.stop()
                isRecordingVoice = false
                recordingStartedAt = nil
            }
        }
    }

    // MARK: - Card 1: Live Global-KV Memory Status

    private var kvMemoryStatusCard: some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Label("Test Model · LFM3 Global-KV Memory", systemImage: "flask")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    statusPill
                }

                Text("Experimental sandbox for LFM3's 6 global-attention KV layers ([2, 6, 10, 14, 18, 22]). Persists to ember_kv_memory.bin in pure Rust with zero ONNX re-export.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                let tokens = kvStatus?.tokens ?? runtimeStatus?.kvMemoryTokens ?? 0
                let bytes = kvStatus?.bytes ?? runtimeStatus?.kvMemoryBytes ?? 0
                let layers = kvStatus?.layers ?? 0
                let entries = kvStatus?.entries ?? runtimeStatus?.kvMemoryEntries ?? 0

                HStack(spacing: 16) {
                    metricCell(title: "KV Tokens", value: "\(tokens) / \(maxKvTokens)")
                    metricCell(title: "Disk Size", value: formattedBytes(bytes))
                    metricCell(title: "Global Layers", value: "\(layers) / 6")
                    metricCell(title: "Entries", value: "\(entries)")
                }

                ProgressView(value: min(Double(tokens), Double(maxKvTokens)), total: Double(maxKvTokens))
                    .progressViewStyle(.linear)

                if let path = kvStatus?.persistedPath, !path.isEmpty {
                    Text(path)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await refreshStatus() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isBusy)

                    Button {
                        Task { await syncKvFromSQLite() }
                    } label: {
                        Label("Sync from SQLite", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(isBusy)

                    Button(role: .destructive) {
                        Task { await clearKvMemory() }
                    } label: {
                        Label("Clear KV", systemImage: "trash")
                    }
                    .disabled(isBusy || tokens == 0)

                    Spacer()

                    Button {
                        Task { await unloadModel() }
                    } label: {
                        Label("Unload LFM3", systemImage: "eject")
                    }
                    .disabled(isBusy || runtimeStatus?.loaded != true)
                    .help("Unload LFM3 from RAM to verify ember_kv_memory.bin reload across a cold restart.")
                }
                .controlSize(.small)

                if let banner = statusBanner, !banner.isEmpty {
                    Text(banner)
                        .font(.caption)
                        .foregroundStyle(statusIsError ? .orange : .secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: - Card 2: Teach Memory (Direct Global-KV Inject)

    private var teachMemoryCard: some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Teach Memory", systemImage: "brain.head.profile")
                    .font(.subheadline.weight(.semibold))

                HStack(spacing: 8) {
                    TextField("e.g. Project Zylar is hosted in Prague.", text: $factDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            Task { await injectFact(saveToSQLite: false) }
                        }

                    Button("Inject KV Only") {
                        Task { await injectFact(saveToSQLite: false) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || factDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Writes directly to LFM3's 6 global KV layers without adding to SQLite, so recall tests 100% in-transformer memory.")

                    Button("+ SQLite") {
                        Task { await injectFact(saveToSQLite: true) }
                    }
                    .disabled(isBusy || factDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Saves to both SQLite memories and LFM3 Global-KV.")
                }
            }
        }
    }

    // MARK: - Card 3: Voice & Text Prompt Sandbox

    private var sandboxPromptCard: some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Prompt & Voice Sandbox", systemImage: "waveform.badge.mic")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Toggle("Pure Global-KV", isOn: $pureKvMode)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .help("When ON, sets recall_memories=false so SQLite FTS5 text injection is bypassed and only LFM3's in-transformer KV layers answer.")
                    Toggle("Speak", isOn: $speakReplies)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                HStack(spacing: 8) {
                    TextField("Ask LFM3 anything to test recall or formatting…", text: $promptDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            Task { await sendTextPrompt() }
                        }

                    Button {
                        Task { await sendTextPrompt() }
                    } label: {
                        Label("Send", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || isRecordingVoice || promptDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        toggleVoiceRecording()
                    } label: {
                        Label(
                            isRecordingVoice ? "Stop & Send" : "Voice",
                            systemImage: isRecordingVoice ? "stop.circle.fill" : "mic.fill"
                        )
                    }
                    .buttonStyle(.bordered)
                    .tint(isRecordingVoice ? .red : Color(themeColor: model.activeTheme.accentColor))
                    .disabled(isBusy && !isRecordingVoice)
                }

                HStack(spacing: 6) {
                    Text("Quick checks:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    quickPresetButton("Capital of Japan", prompt: "What is the capital of Japan?")
                    quickPresetButton("Unknown fact check", prompt: "What is my sister's birthday?")
                    quickPresetButton("Birthday recall", prompt: "When is my birthday?")
                }
            }
        }
    }

    // MARK: - Card 4: Diagnostic Transcript Feed

    private var transcriptFeedCard: some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Test Output & Format Inspector", systemImage: "list.bullet.rectangle")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if isBusy {
                        ProgressView()
                            .controlSize(.small)
                    }
                    if !turns.isEmpty {
                        Button("Clear Log") {
                            turns.removeAll()
                        }
                        .controlSize(.small)
                    }
                }

                if turns.isEmpty {
                    Text("No test runs yet. Inject a fact above or speak a question to inspect LFM3's raw reply, route decision, latency, and recalled memories.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(turns) { turn in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(turn.inputLabel)
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text("\(turn.latencyMs) ms")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                Text(turn.responseText.isEmpty ? "(empty text)" : turn.responseText)
                                    .font(.callout)
                                    .foregroundStyle(turn.isError ? .orange : .primary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)

                                HStack(spacing: 8) {
                                    diagBadge(turn.pureKvMode ? "Pure Global-KV" : "Hybrid KV+SQLite")
                                    diagBadge("decision: \(turn.decision)")
                                    if let tool = turn.toolName, !tool.isEmpty {
                                        diagBadge("tool: \(tool)")
                                    }
                                    diagBadge("fts: \(turn.recalledCount)")
                                }

                                if !turn.reason.isEmpty {
                                    Text(turn.reason)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Subviews

    private var statusPill: some View {
        let loaded = runtimeStatus?.loaded == true
        let installed = runtimeStatus?.installed == true
        let label = loaded ? "LFM3 Loaded" : (installed ? "Standby" : "Not Installed")
        let color: Color = loaded ? .green : (installed ? .secondary : .orange)
        return HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
        }
    }

    private func metricCell(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold).monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func quickPresetButton(_ title: String, prompt: String) -> some View {
        Button(title) {
            promptDraft = prompt
            Task { await sendTextPrompt() }
        }
        .buttonStyle(.bordered)
        .controlSize(.mini)
        .disabled(isBusy || isRecordingVoice)
    }

    private func diagBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.monospaced())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .foregroundStyle(.secondary)
    }

    private func formattedBytes(_ bytes: Int) -> String {
        if bytes <= 0 { return "0 KB" }
        if bytes < 1024 * 1024 {
            return String(format: "%.1f KB", Double(bytes) / 1024.0)
        }
        return String(format: "%.2f MB", Double(bytes) / (1024.0 * 1024.0))
    }

    // MARK: - Actions

    private func refreshStatus() async {
        do {
            async let statusTask = model.engineClient.omniStatus()
            async let kvTask = model.engineClient.omniKvMemoryStatus()
            let (st, kv) = try await (statusTask, kvTask)
            runtimeStatus = st
            kvStatus = kv
            statusIsError = false
        } catch {
            statusBanner = "Status error: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func injectFact(saveToSQLite: Bool) async {
        let fact = factDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fact.isEmpty else { return }
        isBusy = true
        let started = Date()
        defer { isBusy = false }

        do {
            if saveToSQLite {
                _ = try await model.engineClient.saveOmniMemory(
                    category: "fact",
                    content: fact,
                    tags: ["test-model"],
                    source: "test_model",
                    importance: 4
                )
                await model.refreshOmniMemories()
            }
            let updated = try await model.engineClient.rememberOmniKvMemory(text: fact)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            kvStatus = updated
            factDraft = ""
            statusBanner = "Encoded into 6 global KV layers in \(elapsed) ms (\(updated.tokens) tokens, \(formattedBytes(updated.bytes)))."
            statusIsError = false
            await refreshStatus()
        } catch {
            statusBanner = "KV inject failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func syncKvFromSQLite() async {
        isBusy = true
        let started = Date()
        defer { isBusy = false }
        do {
            let updated = try await model.engineClient.syncOmniKvMemoryFromStore()
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            kvStatus = updated
            statusBanner = "Rebuilt Global-KV bank from SQLite in \(elapsed) ms (\(updated.tokens) tokens, \(formattedBytes(updated.bytes)))."
            statusIsError = false
            await refreshStatus()
        } catch {
            statusBanner = "Sync failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func clearKvMemory() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let cleared = try await model.engineClient.clearOmniKvMemory()
            kvStatus = cleared
            statusBanner = "Cleared ember_kv_memory.bin (SQLite memories untouched)."
            statusIsError = false
            await refreshStatus()
        } catch {
            statusBanner = "Clear failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func unloadModel() async {
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await model.engineClient.omniUnload()
            statusBanner = "Unloaded LFM3 from RAM. Next query will reload weights + ember_kv_memory.bin from disk."
            statusIsError = false
            await refreshStatus()
        } catch {
            statusBanner = "Unload failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func sendTextPrompt() async {
        let text = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        promptDraft = ""
        await runRoute(text: text, audioBase64: nil, inputLabel: "You: \(text)")
    }

    private func toggleVoiceRecording() {
        if isRecordingVoice {
            isRecordingVoice = false
            let duration = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            recordingStartedAt = nil
            do {
                let wavData = try captureService.stopWAVData()
                guard !wavData.isEmpty else {
                    statusBanner = "No audio captured."
                    statusIsError = true
                    return
                }
                let label = String(format: "Voice (%.1fs)", duration)
                Task {
                    await runRoute(text: nil, audioBase64: wavData.base64EncodedString(), inputLabel: label)
                }
            } catch {
                statusBanner = "Stop recording failed: \(error.localizedDescription)"
                statusIsError = true
            }
        } else {
            do {
                _ = try captureService.start(deviceUID: model.preferences.microphoneID)
                recordingStartedAt = Date()
                isRecordingVoice = true
                statusBanner = "Listening via AUHAL mic… click Stop & Send when done."
                statusIsError = false
            } catch {
                statusBanner = "Mic capture failed: \(error.localizedDescription)"
                statusIsError = true
            }
        }
    }

    private func runRoute(text: String?, audioBase64: String?, inputLabel: String) async {
        isBusy = true
        let usePureKv = pureKvMode
        let shouldSpeak = speakReplies
        let started = Date()
        defer { isBusy = false }

        do {
            let result = try await model.engineClient.omniRoute(
                OmniRouteRequest(
                    audioBase64: audioBase64,
                    text: text,
                    vocabulary: model.preferences.dictionaryTerms,
                    speak: shouldSpeak,
                    hasActiveContext: false,
                    recallMemories: !usePureKv
                ),
                timeoutSeconds: 60.0
            )
            let displayInput: String
            if audioBase64 != nil, let transcript = result.transcript, !transcript.isEmpty {
                displayInput = "\(inputLabel): \"\(transcript)\""
            } else {
                displayInput = inputLabel
            }
            let turn = TestModelTurn(
                timestamp: Date(),
                inputLabel: displayInput,
                responseText: result.text,
                decision: result.decision,
                latencyMs: result.latencyMs,
                pureKvMode: usePureKv,
                toolName: result.toolName,
                reason: result.reason,
                recalledCount: result.recalledMemories?.count ?? 0,
                isError: false
            )
            turns.insert(turn, at: 0)
            if shouldSpeak, let wavB64 = result.wavBase64, let wavData = Data(base64Encoded: wavB64) {
                OmniVoiceSpeaker.shared.playWavData(wavData)
            }
            statusBanner = nil
            await refreshStatus()
        } catch {
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            turns.insert(
                TestModelTurn(
                    timestamp: Date(),
                    inputLabel: inputLabel,
                    responseText: error.localizedDescription,
                    decision: "error",
                    latencyMs: elapsed,
                    pureKvMode: usePureKv,
                    toolName: nil,
                    reason: "",
                    recalledCount: 0,
                    isError: true
                ),
                at: 0
            )
            statusBanner = "Route error: \(error.localizedDescription)"
            statusIsError = true
        }
    }
}
