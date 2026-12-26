import OmniVoiceCore
import SwiftUI

/// Independent SwiftUI view for the **Service Mode (Cloud / Outbound)** configuration card,
/// keeping `@Observable` invalidations isolated from the rest of `SettingsView`.
struct SettingsServiceModeCard: View {
    @Bindable var model: AppModel

    var body: some View {
        let cfg = model.preferences.serviceMode
        let hasKey = !model.effectiveCloudTranscriptionAPIKey.isEmpty
        let providerName = cfg.transcriptionProvider.displayName
        let registry = model.cachedAgentRegistry
        let discoveredIDs = Set(model.discoveredAgents.map(\.id))

        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: cfg.enabled, padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 8) {
                            Label("Service Mode (Cloud / Outbound)", systemImage: "cloud.bolt.fill")
                                .font(.subheadline.weight(.semibold))
                                .fontDesign(model.activeTheme.look.headerFontDesign)

                            OmniStatusPill(
                                title: cfg.enabled ? (hasKey ? "Active" : "API Key Needed") : "Local",
                                tint: cfg.enabled ? (hasKey ? .cyan : .orange) : .secondary,
                                systemImage: cfg.enabled ? "antenna.radiowaves.left.and.right" : "desktopcomputer",
                                theme: model.activeTheme
                            )
                        }

                        Text("Flip everything to cloud/outbound services — \(providerName) handles dictation and conversations while your AI subscriptions handle cleanup, Ask AI, and Meeting Co-Pilot. Zero local models loaded in RAM.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { model.preferences.serviceMode.enabled },
                        set: { model.setServiceModeEnabled($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                Divider().opacity(0.35)

                HStack(spacing: 8) {
                    Text("Voice Provider")
                        .font(.callout)
                        .frame(width: 136, alignment: .leading)
                    Picker("Voice Provider", selection: Binding(
                        get: { model.preferences.serviceMode.transcriptionProvider },
                        set: { model.setServiceModeTranscriptionProvider($0) }
                    )) {
                        ForEach(CloudTranscriptionProvider.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 220)
                    Spacer()
                }

                switch cfg.transcriptionProvider {
                case .deepgram:
                    deepgramSection(hasKey: hasKey)
                case .openAI:
                    openAISection(cfg: cfg)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Voice Language")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Voice Language", selection: Binding(
                        get: { model.preferences.serviceMode.deepgramLanguage },
                        set: { model.setServiceModeDeepgramLanguage($0) }
                    )) {
                        ForEach(ServiceModeConfiguration.languageOptions, id: \.code) { item in
                            Text(item.label).tag(item.code)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Subscription LLM")
                            .font(.callout)
                        Text("Use your existing Gemini Antigravity, Claude, Codex, Gemini, or Copilot subscription — no extra API key required.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Picker("Subscription LLM", selection: Binding<String>(
                        get: { model.preferences.serviceMode.llmRoute.pickerID },
                        set: { model.setServiceModeLLMRoute(ServiceModeLLMRoute(pickerID: $0)) }
                    )) {
                        Text("Follow AI Configuration (\(model.resolvedUnifiedAILabel))").tag(ServiceModeLLMRoute.auto.pickerID)
                        Section("Installed Subscription CLIs") {
                            ForEach(registry.all, id: \.id) { agent in
                                let badge = discoveredIDs.contains(agent.id) ? " ✓" : ""
                                Text("\(agent.displayName) CLI\(badge)")
                                    .tag(ServiceModeLLMRoute.subscriptionAgent(agentID: agent.id).pickerID)
                            }
                        }
                        Section("Configured AI Providers (OAuth / API)") {
                            ForEach(TextLLMProviderKind.allCases, id: \.self) { provider in
                                let cfgProvider = model.preferences.textLLMConfiguration(for: provider)
                                let badge = cfgProvider.isConfigured ? " ✓" : ""
                                Text("\(cfgProvider.displayName)\(badge)")
                                    .tag(ServiceModeLLMRoute.configuredTextLLM(provider: provider).pickerID)
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                HStack(spacing: 16) {
                    if cfg.transcriptionProvider == .deepgram {
                        Toggle("Smart Format & Punctuation", isOn: Binding(
                            get: { model.preferences.serviceMode.deepgramSmartFormat },
                            set: { model.setServiceModeDeepgramSmartFormat($0) }
                        ))
                        .font(.caption)

                        Toggle("Cloud Speaker Diarization", isOn: Binding(
                            get: { model.preferences.serviceMode.deepgramDiarize },
                            set: { model.setServiceModeDeepgramDiarize($0) }
                        ))
                        .font(.caption)
                    }

                    Toggle("Unload local MLX RAM", isOn: Binding(
                        get: { model.preferences.serviceMode.unloadLocalModelsWhenEnabled },
                        set: { model.setServiceModeUnloadLocalModels($0) }
                    ))
                    .font(.caption)
                }
                .onChange(of: providerName) { _, _ in
                    // Keeps a stale "Connected" line from the other vendor off screen.
                    model.deepgramConnectionStatus = nil
                    model.openAITranscriptionConnectionStatus = nil
                }
            }
        }
    }

    // MARK: Provider sections

    @ViewBuilder
    private func deepgramSection(hasKey: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            keyRow(
                title: "Deepgram API Key",
                placeholder: "dg_... (stored in macOS Keychain)",
                text: Binding(
                    get: { model.deepgramAPIKey },
                    set: { model.setDeepgramAPIKey($0) }
                ),
                isTesting: model.isTestingDeepgramConnection,
                canTest: hasKey,
                test: { await model.testDeepgramConnection() }
            )

            if let status = model.deepgramConnectionStatus, !status.isEmpty {
                statusLine(status)
            } else if model.deepgramAPIKey.isEmpty, hasKey {
                Text("Using DEEPGRAM_API_KEY from your shell environment.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Deepgram Model")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Deepgram Model", selection: Binding(
                    get: { model.preferences.serviceMode.deepgramModel },
                    set: { model.setServiceModeDeepgramModel($0) }
                )) {
                    ForEach(DeepgramModel.allCases) { option in
                        Text("\(option.displayName) — \(option.badge)").tag(option)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 260)
            }
        }
    }

    @ViewBuilder
    private func openAISection(cfg: ServiceModeConfiguration) -> some View {
        let source = model.openAITranscriptionKeySource
        VStack(alignment: .leading, spacing: 8) {
            keyRow(
                title: "OpenAI API Key",
                placeholder: "sk-... (stored in macOS Keychain)",
                text: Binding(
                    get: { model.openAITranscriptionAPIKey },
                    set: { model.setOpenAITranscriptionAPIKey($0) }
                ),
                isTesting: model.isTestingOpenAITranscriptionConnection,
                canTest: source != .none,
                test: { await model.testOpenAITranscriptionConnection() }
            )

            if let status = model.openAITranscriptionConnectionStatus, !status.isEmpty {
                statusLine(status)
            } else {
                switch source {
                case .textLLMProvider:
                    hint("Using the key from AI Providers → OpenAI.")
                case .environment:
                    hint("Using OPENAI_API_KEY from your shell environment.")
                case .none:
                    hint("Needs an OpenAI Platform API key (billed per minute). ChatGPT / Codex subscriptions don’t include the audio API.")
                case .dedicated:
                    EmptyView()
                }
            }

            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Transcription Model")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Transcription Model", selection: Binding(
                        get: { model.preferences.serviceMode.openAIModel },
                        set: { model.setServiceModeOpenAIModel($0) }
                    )) {
                        ForEach(OpenAITranscriptionModel.allCases) { option in
                            Text("\(option.displayName) — \(option.badge)").tag(option)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 260)
                }

                Toggle("Live Streaming", isOn: Binding(
                    get: { model.preferences.serviceMode.openAILiveStreaming },
                    set: { model.setServiceModeOpenAILiveStreaming($0) }
                ))
                .font(.caption)
                .help("On: words appear as you speak via \(cfg.resolvedOpenAIRealtimeModel) (Realtime API). Off: one upload when you release the key — simpler, slightly slower to paste.")
            }

            hint(cfg.openAILiveStreaming
                ? "Live captions via \(cfg.resolvedOpenAIRealtimeModel); \(cfg.openAIModel.rawValue) is the fallback for retro-capture and hands-free. Meetings use Me/Them 2-track labels (no cloud diarization)."
                : "Transcribes with \(cfg.openAIModel.rawValue) when you release the key. Meetings still stream live via \(cfg.resolvedOpenAIRealtimeModel) with Me/Them 2-track labels.")
        }
    }

    private func keyRow(
        title: String,
        placeholder: String,
        text: Binding<String>,
        isTesting: Bool,
        canTest: Bool,
        test: @escaping () async -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.callout)
                .frame(width: 136, alignment: .leading)

            SecureField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)

            Button {
                Task { await test() }
            } label: {
                Text(isTesting ? "Testing…" : "Test Key")
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            .disabled(isTesting || !canTest)
        }
    }

    private func statusLine(_ status: String) -> some View {
        Text(status)
            .font(.caption2)
            .foregroundStyle(status.lowercased().hasPrefix("connected") ? .green : .orange)
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
    }
}
