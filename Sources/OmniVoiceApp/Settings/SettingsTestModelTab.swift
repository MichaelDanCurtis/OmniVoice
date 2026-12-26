import AppKit
import SwiftUI
import OmniVoiceCore

private enum TestModelSandboxMode: String, CaseIterable, Identifiable {
    case route = "Smart Route"
    case dictate = "Voice Dictate"

    var id: String { rawValue }
}

private struct TestModelTurn: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let inputLabel: String
    let originalPrompt: String?
    let responseText: String
    let decision: String
    let latencyMs: Int
    let usedKvMemory: Bool
    let usedSqliteFts: Bool
    let toolName: String?
    let reason: String
    let recalledCount: Int
    let isError: Bool
}

struct TestModelSandboxView: View {
    @Bindable var model: AppModel

    // Live runtime & KV state
    @State private var runtimeStatus: OmniRuntimeStatus?
    @State private var kvStatus: OmniKvMemoryStatus?
    @State private var kvGlobalEnabled: Bool = true
    @State private var kvAutoSync: Bool = true
    @State private var kvMaxTokens: Double = 1536

    // Memory teaching & management
    @State private var factDraft: String = ""

    // Actuable Voice & Text Sandbox controls
    @State private var sandboxMode: TestModelSandboxMode = .route
    @State private var sandboxUseKvMemory: Bool = true
    @State private var sandboxUseSqliteFts: Bool = false
    @State private var speakReplies: Bool = false
    @State private var voiceChoice: String = "female"
    @State private var audioTemperature: Double = 0.65
    @State private var dictateStyle: StyleProfile = .neutral
    @State private var personaPromptDraft: String = ""
    @State private var promptDraft: String = ""

    // Execution & AUHAL voice recording
    @State private var isBusy: Bool = false
    @State private var statusBanner: String?
    @State private var statusIsError: Bool = false
    @State private var turns: [TestModelTurn] = []

    @State private var isRecordingVoice: Bool = false
    @State private var recordingStartedAt: Date?
    @State private var recordingSeconds: Double = 0
    @State private var recordingTimer: Task<Void, Never>?
    @State private var captureService = AudioCaptureService()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            kvMemoryControlCard
            storedMemoriesCard
            sandboxControlCard
            transcriptFeedCard
        }
        .task {
            await refreshAll()
        }
        .onDisappear {
            stopRecordingCleanup()
        }
    }

    // MARK: - Card 1: Master LFM3 Runtime & Global-KV Actuation

    private var kvMemoryControlCard: some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center) {
                    Label("Test Model · LFM3 Global-KV Memory", systemImage: "flask")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    statusPill
                }

                // Master ON/OFF switches so every memory capability can be actuated live
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(
                        "Enable In-Transformer Global-KV Memory (Ask & Voice)",
                        isOn: Binding(
                            get: { kvGlobalEnabled },
                            set: { newVal in
                                kvGlobalEnabled = newVal
                                Task { await applyKvConfig(enabled: newVal, autoSync: nil, maxTokens: nil) }
                            }
                        )
                    )
                    .toggleStyle(.switch)

                    Toggle(
                        "Auto-Sync New Memories to Global-KV",
                        isOn: Binding(
                            get: { kvAutoSync },
                            set: { newVal in
                                kvAutoSync = newVal
                                Task { await applyKvConfig(enabled: nil, autoSync: newVal, maxTokens: nil) }
                            }
                        )
                    )
                    .toggleStyle(.switch)

                    HStack(spacing: 10) {
                        Text("KV Capacity Cap")
                            .font(.caption.weight(.medium))
                        Slider(
                            value: $kvMaxTokens,
                            in: 256...2048,
                            step: 128
                        ) { editing in
                            if !editing {
                                Task { await applyKvConfig(enabled: nil, autoSync: nil, maxTokens: Int(kvMaxTokens)) }
                            }
                        }
                        Text("\(Int(kvMaxTokens)) tok")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 64, alignment: .trailing)
                    }
                }

                Divider().opacity(0.3)

                let tokens = kvStatus?.tokens ?? runtimeStatus?.kvMemoryTokens ?? 0
                let cap = max(256, kvStatus?.maxTokens ?? Int(kvMaxTokens))
                let bytes = kvStatus?.bytes ?? runtimeStatus?.kvMemoryBytes ?? 0
                let layers = kvStatus?.layers ?? 0
                let entries = kvStatus?.entries ?? runtimeStatus?.kvMemoryEntries ?? 0

                HStack(spacing: 14) {
                    metricCell(title: "KV Tokens", value: "\(tokens) / \(cap)")
                    metricCell(title: "Disk Size", value: formattedBytes(bytes))
                    metricCell(title: "Global Layers", value: "\(layers) / 6")
                    metricCell(title: "Entries", value: "\(entries)")
                }

                ProgressView(value: min(Double(tokens), Double(cap)), total: Double(cap))
                    .progressViewStyle(.linear)

                HStack(spacing: 8) {
                    Button {
                        Task { await refreshAll() }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                    .disabled(isBusy)

                    if runtimeStatus?.loaded == true {
                        Button {
                            Task { await unloadModel() }
                        } label: {
                            Label("Unload LFM3", systemImage: "eject")
                        }
                        .disabled(isBusy)
                    } else {
                        Button {
                            Task { await warmModel() }
                        } label: {
                            Label("Load LFM3", systemImage: "bolt.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isBusy || runtimeStatus?.installed != true)
                    }

                    Button {
                        Task { await syncKvFromSQLite() }
                    } label: {
                        Label("Sync SQLite → KV", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(isBusy)

                    Spacer()

                    Button(role: .destructive) {
                        Task { await clearKvMemory() }
                    } label: {
                        Label("Clear KV", systemImage: "trash")
                    }
                    .disabled(isBusy || tokens == 0)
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

    // MARK: - Card 2: Teach & Manage Stored Memories

    private var storedMemoriesCard: some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Memories in Brain (\(model.omniMemories.count) saved)", systemImage: "brain.head.profile")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if !model.omniMemories.isEmpty {
                        Button("Clear All", role: .destructive) {
                            Task { await clearAllMemories() }
                        }
                        .controlSize(.mini)
                        .disabled(isBusy)
                    }
                }

                HStack(spacing: 8) {
                    TextField("Teach a fact, e.g. Project Zylar is hosted in Prague.", text: $factDraft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            Task { await injectFact(saveToSQLite: true) }
                        }

                    Button("Inject KV Only") {
                        Task { await injectFact(saveToSQLite: false) }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isBusy || factDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Writes directly to LFM3's 6 global KV layers without saving to SQLite.")

                    Button("Save + KV") {
                        Task { await injectFact(saveToSQLite: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy || factDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Saves to SQLite AND encodes into LFM3's 6 global KV layers.")
                }

                if !model.omniMemories.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.omniMemories.prefix(8)) { mem in
                            HStack(alignment: .center, spacing: 8) {
                                Text(mem.content)
                                    .font(.caption)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("×\(mem.recallCount)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button {
                                    Task { await deleteMemory(id: mem.id) }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(isBusy)
                                .help("Delete memory and rebuild Global-KV bank")
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Card 3: Actuable Voice & Text Sandbox

    private var sandboxControlCard: some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Label("Voice & Text Sandbox", systemImage: "waveform.badge.mic")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("Mode", selection: $sandboxMode) {
                        ForEach(TestModelSandboxMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }

                if sandboxMode == .route {
                    HStack(spacing: 16) {
                        Toggle("Use Global-KV", isOn: $sandboxUseKvMemory)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help("Per-turn override: flip OFF to test Stock LFM3 without clearing your KV bank.")

                        Toggle("SQLite FTS Text", isOn: $sandboxUseSqliteFts)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help("When OFF, tests 100% pure in-transformer Global-KV recall with zero prompt text injection.")

                        Toggle("Speak Aloud", isOn: $speakReplies)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Text("Voice")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Voice", selection: $voiceChoice) {
                                Text("Female").tag("female")
                                Text("Male").tag("male")
                            }
                            .labelsHidden()
                            .frame(width: 96)
                            .controlSize(.small)
                        }

                        HStack(spacing: 6) {
                            Text("Audio Temp")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Slider(value: $audioTemperature, in: 0.2...1.2, step: 0.05)
                                .frame(width: 110)
                            Text(String(format: "%.2f", audioTemperature))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 30)
                        }
                    }

                    TextField("Optional reply format / persona instruction (e.g. Answer in 1 short sentence, plain text only)", text: $personaPromptDraft)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                } else {
                    HStack(spacing: 10) {
                        Text("Dictation Style")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Style", selection: $dictateStyle) {
                            ForEach(StyleProfile.allCases, id: \.self) { s in
                                Text(s.displayName).tag(s)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    Text("Click Voice below to record raw 16 kHz audio via AUHAL and send directly to LFM3 /api/omni/dictate.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 8) {
                    if sandboxMode == .route {
                        TextField("Type a test prompt or click Voice to speak…", text: $promptDraft)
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
                    }

                    Button {
                        toggleVoiceRecording()
                    } label: {
                        Label(
                            isRecordingVoice
                                ? String(format: "Stop & Send (%.1fs)", recordingSeconds)
                                : (sandboxMode == .dictate ? "Record Voice Dictation" : "Voice"),
                            systemImage: isRecordingVoice ? "stop.circle.fill" : "mic.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isRecordingVoice ? .red : Color(themeColor: model.activeTheme.accentColor))
                    .disabled(isBusy && !isRecordingVoice)
                }

                if sandboxMode == .route {
                    HStack(spacing: 6) {
                        Text("Quick tests:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        quickPresetButton("Capital of Japan", prompt: "What is the capital of Japan?")
                        quickPresetButton("Unknown fact", prompt: "What is my sister's birthday?")
                        quickPresetButton("Birthday recall", prompt: "When is my birthday?")
                    }
                }
            }
        }
    }

    // MARK: - Card 4: Output & Format Inspector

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
                    Text("No test runs yet. Toggle Global-KV / SQLite FTS above and send a text or voice prompt to compare responses, latency, and formatting side-by-side.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 6)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(turns) { turn in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(turn.inputLabel)
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    if let prompt = turn.originalPrompt, !prompt.isEmpty {
                                        Button("Re-run") {
                                            Task {
                                                await runRoute(text: prompt, audioBase64: nil, inputLabel: "You: \(prompt)")
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.mini)
                                        .disabled(isBusy)
                                    }
                                    Button("Copy") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(turn.responseText, forType: .string)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                    Text("\(turn.latencyMs) ms")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                Text(turn.responseText.isEmpty ? "(empty text)" : turn.responseText)
                                    .font(.callout)
                                    .foregroundStyle(turn.isError ? .orange : .primary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)

                                HStack(spacing: 6) {
                                    diagBadge(turn.usedKvMemory ? "KV: ON" : "KV: OFF")
                                    diagBadge(turn.usedSqliteFts ? "FTS: ON (\(turn.recalledCount))" : "FTS: OFF")
                                    diagBadge("decision: \(turn.decision)")
                                    if let tool = turn.toolName, !tool.isEmpty {
                                        diagBadge("tool: \(tool)")
                                    }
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

    // MARK: - Live Actuation Actions

    private func refreshAll() async {
        await model.refreshOmniMemories()
        do {
            async let statusTask = model.engineClient.omniStatus()
            async let kvTask = model.engineClient.omniKvMemoryStatus()
            let (st, kv) = try await (statusTask, kvTask)
            runtimeStatus = st
            kvStatus = kv
            kvGlobalEnabled = kv.enabled
            kvAutoSync = kv.autoSync
            kvMaxTokens = Double(kv.maxTokens)
            statusIsError = false
        } catch {
            statusBanner = "Status error: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func applyKvConfig(enabled: Bool?, autoSync: Bool?, maxTokens: Int?) async {
        do {
            let updated = try await model.engineClient.configureOmniKvMemory(
                enabled: enabled,
                autoSync: autoSync,
                maxTokens: maxTokens
            )
            kvStatus = updated
            kvGlobalEnabled = updated.enabled
            kvAutoSync = updated.autoSync
            kvMaxTokens = Double(updated.maxTokens)
            statusBanner = "Updated Global-KV: enabled=\(updated.enabled ? "ON" : "OFF"), auto-sync=\(updated.autoSync ? "ON" : "OFF"), cap=\(updated.maxTokens) tok."
            statusIsError = false
        } catch {
            statusBanner = "Config update failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func warmModel() async {
        isBusy = true
        let started = Date()
        defer { isBusy = false }
        do {
            let st = try await model.engineClient.omniWarm()
            runtimeStatus = st
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            statusBanner = "Loaded \(st.providerID) in \(elapsed) ms."
            statusIsError = false
            await refreshAll()
        } catch {
            statusBanner = "Warm load failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func unloadModel() async {
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await model.engineClient.omniUnload()
            statusBanner = "Unloaded LFM3 from RAM. Next query reloads weights + ember_kv_memory.bin from disk."
            statusIsError = false
            await refreshAll()
        } catch {
            statusBanner = "Unload failed: \(error.localizedDescription)"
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
            }
            let updated = try await model.engineClient.rememberOmniKvMemory(text: fact)
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            kvStatus = updated
            factDraft = ""
            statusBanner = "Encoded into 6 global KV layers in \(elapsed) ms (\(updated.tokens) tokens, \(formattedBytes(updated.bytes)))."
            statusIsError = false
            await refreshAll()
        } catch {
            statusBanner = "KV inject failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func deleteMemory(id: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await model.engineClient.deleteOmniMemory(id: id)
            let updated = try await model.engineClient.syncOmniKvMemoryFromStore()
            kvStatus = updated
            statusBanner = "Deleted memory and rebuilt Global-KV bank (\(updated.tokens) tokens)."
            statusIsError = false
            await refreshAll()
        } catch {
            statusBanner = "Delete failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func clearAllMemories() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let cleared = try await model.engineClient.clearOmniMemories()
            statusBanner = "Cleared \(cleared) SQLite memories and wiped Global-KV bank."
            statusIsError = false
            await refreshAll()
        } catch {
            statusBanner = "Clear all failed: \(error.localizedDescription)"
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
            await refreshAll()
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
            await refreshAll()
        } catch {
            statusBanner = "Clear failed: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func sendTextPrompt() async {
        let text = promptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        promptDraft = ""
        await runRoute(text: text, audioBase64: nil, inputLabel: "You: \(text)")
    }

    private func stopRecordingCleanup() {
        recordingTimer?.cancel()
        recordingTimer = nil
        if isRecordingVoice {
            captureService.stop()
            isRecordingVoice = false
            recordingStartedAt = nil
            recordingSeconds = 0
        }
    }

    private func toggleVoiceRecording() {
        if isRecordingVoice {
            recordingTimer?.cancel()
            recordingTimer = nil
            isRecordingVoice = false
            let duration = recordingStartedAt.map { Date().timeIntervalSince($0) } ?? 0
            recordingStartedAt = nil
            recordingSeconds = 0
            do {
                let wavData = try captureService.stopWAVData()
                guard !wavData.isEmpty else {
                    statusBanner = "No audio captured."
                    statusIsError = true
                    return
                }
                let b64 = wavData.base64EncodedString()
                let label = String(format: "Voice (%.1fs)", duration)
                Task {
                    if sandboxMode == .dictate {
                        await runDictate(audioBase64: b64, inputLabel: label)
                    } else {
                        await runRoute(text: nil, audioBase64: b64, inputLabel: label)
                    }
                }
            } catch {
                statusBanner = "Stop recording failed: \(error.localizedDescription)"
                statusIsError = true
            }
        } else {
            do {
                _ = try captureService.start(deviceUID: model.preferences.microphoneID)
                recordingStartedAt = Date()
                recordingSeconds = 0
                isRecordingVoice = true
                statusBanner = "Recording via AUHAL mic… click Stop & Send when finished."
                statusIsError = false
                recordingTimer?.cancel()
                recordingTimer = Task { @MainActor in
                    while !Task.isCancelled && isRecordingVoice {
                        if let start = recordingStartedAt {
                            recordingSeconds = Date().timeIntervalSince(start)
                        }
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
            } catch {
                statusBanner = "Mic capture failed: \(error.localizedDescription)"
                statusIsError = true
            }
        }
    }

    private func runDictate(audioBase64: String, inputLabel: String) async {
        isBusy = true
        let style = dictateStyle.rawValue
        let started = Date()
        defer { isBusy = false }
        do {
            let result = try await model.engineClient.omniDictate(
                OmniDictateRequest(
                    audioBase64: audioBase64,
                    style: style,
                    vocabulary: model.preferences.dictionaryTerms
                )
            )
            turns.insert(
                TestModelTurn(
                    timestamp: Date(),
                    inputLabel: "\(inputLabel) [Dictate: \(style)]",
                    originalPrompt: nil,
                    responseText: result.text,
                    decision: result.mode,
                    latencyMs: result.latencyMs,
                    usedKvMemory: false,
                    usedSqliteFts: false,
                    toolName: nil,
                    reason: "provider: \(result.provider) · llm_applied: \(result.llmApplied)",
                    recalledCount: 0,
                    isError: false
                ),
                at: 0
            )
            statusBanner = nil
            await refreshAll()
        } catch {
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            turns.insert(
                TestModelTurn(
                    timestamp: Date(),
                    inputLabel: inputLabel,
                    originalPrompt: nil,
                    responseText: error.localizedDescription,
                    decision: "error",
                    latencyMs: elapsed,
                    usedKvMemory: false,
                    usedSqliteFts: false,
                    toolName: nil,
                    reason: "",
                    recalledCount: 0,
                    isError: true
                ),
                at: 0
            )
            statusBanner = "Dictate error: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    private func runRoute(text: String?, audioBase64: String?, inputLabel: String) async {
        isBusy = true
        let useKv = sandboxUseKvMemory
        let useFts = sandboxUseSqliteFts
        let shouldSpeak = speakReplies
        let voice = voiceChoice
        let temp = audioTemperature
        let persona = personaPromptDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let started = Date()
        defer { isBusy = false }

        do {
            let result = try await model.engineClient.omniRoute(
                OmniRouteRequest(
                    audioBase64: audioBase64,
                    text: text,
                    vocabulary: model.preferences.dictionaryTerms,
                    speak: shouldSpeak,
                    voice: voice,
                    personaPrompt: persona.isEmpty ? nil : persona,
                    audioTemperature: temp,
                    hasActiveContext: false,
                    recallMemories: useFts,
                    useKvMemory: useKv
                ),
                timeoutSeconds: 60.0
            )
            let displayInput: String
            if audioBase64 != nil, let transcript = result.transcript, !transcript.isEmpty {
                displayInput = "\(inputLabel): \"\(transcript)\""
            } else {
                displayInput = inputLabel
            }
            turns.insert(
                TestModelTurn(
                    timestamp: Date(),
                    inputLabel: displayInput,
                    originalPrompt: text,
                    responseText: result.text,
                    decision: result.decision,
                    latencyMs: result.latencyMs,
                    usedKvMemory: useKv,
                    usedSqliteFts: useFts,
                    toolName: result.toolName,
                    reason: result.reason,
                    recalledCount: result.recalledMemories?.count ?? 0,
                    isError: false
                ),
                at: 0
            )
            if shouldSpeak, let wavB64 = result.wavBase64, let wavData = Data(base64Encoded: wavB64) {
                OmniVoiceSpeaker.shared.playWavData(wavData)
            }
            statusBanner = nil
            await refreshAll()
        } catch {
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            turns.insert(
                TestModelTurn(
                    timestamp: Date(),
                    inputLabel: inputLabel,
                    originalPrompt: text,
                    responseText: error.localizedDescription,
                    decision: "error",
                    latencyMs: elapsed,
                    usedKvMemory: useKv,
                    usedSqliteFts: useFts,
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
