import AppKit
import SwiftUI
import OmniVoiceCore

extension SettingsView {
    @ViewBuilder
    var dictationSection: some View {
        overviewCard("Speech & Cleanup", systemImage: "mic.fill") {
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text("ASR Provider")
                        .font(.callout)
                    Spacer()
                    Picker("ASR Provider", selection: providerBinding) {
                        ForEach(providerOrder, id: \.self) { provider in
                            Text(model.label(for: provider)).tag(provider)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 280)
                }

                HStack(spacing: 8) {
                    Text("Microphone")
                        .font(.callout)
                    Spacer()
                    Picker("Microphone", selection: microphoneBinding) {
                        Text("System Default").tag(String?.none)
                        ForEach(model.microphoneDevices) { device in
                            Text(device.displayName).tag(Optional(device.id))
                        }
                        if let selected = model.preferences.microphoneID,
                           !model.microphoneDevices.contains(where: { $0.id == selected }) {
                            Text("Missing: \(selected)").tag(Optional(selected))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 230)

                    Button {
                        model.refreshMicrophones()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .help("Refresh available microphones")
                }

                VStack(alignment: .leading, spacing: 3) {
                    Toggle("Mute background audio while dictating", isOn: muteBackgroundAudioWhileDictatingBinding)
                    Text("Temporarily mutes system music and media while your mic is keyed up, then restores playback automatically on release.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("Cleanup Style")
                            .font(.callout)
                        if let activeCustom = model.activeCustomStyle {
                            OmniStatusPill(
                                title: "Custom: \(activeCustom.name)",
                                tint: Color(themeColor: activePalette.accentGraphic),
                                systemImage: "slider.horizontal.3",
                                theme: model.activeTheme
                            )
                        }
                        Spacer()
                        Button {
                            editingCustomStyle = nil
                            showCustomStyleEditor = true
                        } label: {
                            Label("New Style…", systemImage: "plus")
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        .help("Combine your current options and custom AI instructions into a reusable style preset")
                    }
                    Picker("Cleanup Style", selection: styleBinding) {
                        ForEach(StyleProfile.allCases, id: \.self) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .opacity(model.activeCustomStyle == nil ? 1.0 : 0.72)

                    if !model.preferences.nextGenVoice.customDictationStyles.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(model.preferences.nextGenVoice.customDictationStyles) { custom in
                                    let isSelected = model.preferences.nextGenVoice.activeCustomStyleID == custom.id
                                    HStack(spacing: 4) {
                                        Button {
                                            model.selectCustomStyle(id: custom.id)
                                        } label: {
                                            HStack(spacing: 5) {
                                                Image(systemName: isSelected ? "checkmark.circle.fill" : "sparkles")
                                                    .font(.caption2)
                                                Text(custom.name)
                                                    .font(.caption.weight(isSelected ? .semibold : .medium))
                                            }
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            editingCustomStyle = custom
                                            showCustomStyleEditor = true
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                                .frame(width: 20, height: 20)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help("Edit “\(custom.name)”")
                                    }
                                    .padding(.trailing, 4)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(isSelected
                                                ? Color(themeColor: activePalette.accentGraphic).opacity(0.22)
                                                : Color.primary.opacity(0.06))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(isSelected
                                                ? Color(themeColor: activePalette.accentGraphic).opacity(0.8)
                                                : Color.primary.opacity(0.14), lineWidth: 1)
                                    )
                                }
                            }
                        }
                    }

                    Text(model.activeStyleSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Smart AI cleanup (LLM)", isOn: llmCleanupEnabledBinding)
                    if model.preferences.llmCleanupEnabled {
                        Picker("Cleanup Source", selection: llmCleanupBackendBinding) {
                            ForEach(CleanupLLMBackend.allCases, id: \.self) { backend in
                                Text(backend.displayName).tag(backend)
                            }
                        }
                        .pickerStyle(.segmented)

                        if model.preferences.llmCleanupBackend == .aiConfiguration {
                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "sparkles")
                                            .foregroundStyle(Color(themeColor: model.activeTheme.accentColor))
                                        Text("Using: \(model.resolvedUnifiedAILabel)")
                                            .font(.callout.weight(.medium))
                                    }
                                    Text("Follows your Default AI Engine in Settings → AI (supports CLI Agents, API/OAuth providers, or Local MLX).")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Configure in AI") {
                                    withAnimation(.snappy(duration: 0.22)) {
                                        selectedTab = .integrations
                                    }
                                }
                                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            }
                            .padding(10)
                            .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                        } else if model.preferences.llmCleanupBackend == .localMLX {
                            Picker("Local Cleanup Model", selection: llmCleanupLocalModelBinding) {
                                ForEach(CleanupModelRecommendation.allCases) { option in
                                    Text("\(option.displayName) (\(option.badge))").tag(option.providerID)
                                }
                            }

                            let selectedCleanupModel = CleanupModelRecommendation(providerID: model.preferences.llmCleanupLocalModelID)
                            let cleanupStatus = model.modelStatus(forProviderID: selectedCleanupModel.providerID)
                            let isDownloadingCleanup = cleanupStatus?.downloadState == "downloading"
                                || (model.modelDownloadStatus?.providerID == selectedCleanupModel.providerID && model.modelDownloadStatus?.state == "downloading")
                            HStack {
                                if cleanupStatus?.installed == true {
                                    Label("Installed locally", systemImage: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                    Spacer()
                                    Button("Delete Model", role: .destructive) {
                                        Task { await model.deleteModel(providerID: selectedCleanupModel.providerID) }
                                    }
                                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                                } else if isDownloadingCleanup {
                                    ProgressView().controlSize(.small)
                                    Text(cleanupStatus?.downloadMessage ?? model.modelDownloadStatus?.message ?? "Downloading \(selectedCleanupModel.displayName)…")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                } else {
                                    Button("Download \(selectedCleanupModel.displayName)") {
                                        Task { await model.downloadSelectedCleanupModel() }
                                    }
                                    .buttonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small))
                                    Spacer()
                                    if let size = cleanupStatus?.size {
                                        Text(size)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }

                            Text(selectedCleanupModel.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Idle Auto-Cooldown")
                                        .font(.callout)
                                    Text("Automatically unloads local MLX GPU weights after inactivity to reclaim unified RAM.")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Picker("Idle Auto-Cooldown", selection: Binding(
                                    get: { model.preferences.idleMLXAutoUnloadMinutes },
                                    set: { model.setIdleMLXAutoUnloadMinutes($0) }
                                )) {
                                    Text("Off").tag(0)
                                    Text("5 min").tag(5)
                                    Text("15 min").tag(15)
                                    Text("30 min").tag(30)
                                    Text("60 min").tag(60)
                                }
                                .labelsHidden()
                                .frame(maxWidth: 120)
                            }
                        } else if model.preferences.llmCleanupBackend == .agent {
                            let registry = model.cachedAgentRegistry
                            let discoveredIDs = Set(model.discoveredAgents.map(\.id))
                            HStack(spacing: 8) {
                                Picker("Cleanup AI Agent", selection: Binding(
                                    get: { model.preferences.llmCleanupAgentID },
                                    set: { model.setLLMCleanupAgentID($0) }
                                )) {
                                    ForEach(registry.all, id: \.id) { agent in
                                        let badge = discoveredIDs.contains(agent.id) ? " ✓" : ""
                                        Text("\(agent.displayName) (\(agent.binaryName))\(badge)").tag(agent.id)
                                    }
                                }

                                Button(model.isScanningAgents ? "Scanning…" : "Rescan") {
                                    Task { await model.discoverSystemAgents() }
                                }
                                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                                .disabled(model.isScanningAgents)
                            }

                            Text("Routes dictation cleanup through any installed CLI agent subscription on your Mac — no extra API key required.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Cleanup LLM Provider", selection: llmCleanupProviderBinding) {
                                Text("Default (\(model.preferences.textLLMDefaultProvider.displayName))")
                                    .tag(Optional<TextLLMProviderKind>.none)
                                ForEach(TextLLMProviderKind.allCases, id: \.self) { provider in
                                    Text(provider.displayName).tag(Optional(provider))
                                }
                            }
                            if model.preferences.resolvedLLMCleanupConfig() == nil {
                                Text("Configure the selected Text LLM provider in Settings → AI. Falls back to instant local polish when unavailable.")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            } else {
                                Text("Polishes grammar, self-corrections, tone, and formatting for the active app. Falls back to instant local polish on timeout.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Optional: enable an AI pass for tone rewriting and deeper semantic formatting in Neutral, Professional, Concise, and Expanded styles.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Live type draft into cursor", isOn: liveDraftInsertionEnabledBinding)
                    Text("Streams draft text into plain native text fields while listening. Rich composers still commit the cleaned text on release.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Label("Local Punctuation & Grammar (Zero-LLM)", systemImage: "text.badge.checkmark")
                            .font(.callout.weight(.semibold))
                        Spacer()
                        if model.isCoreMLPunctuationInstalled {
                            OmniStatusPill(title: "CoreML ANE Ready", tint: .green, systemImage: "cpu", theme: model.activeTheme)
                        } else if model.isDownloadingCoreMLPunctuation {
                            OmniStatusPill(
                                title: "Downloading \(Int((model.coreMLPunctuationDownloadProgress * 100).rounded()))%…",
                                tint: Color(themeColor: activePalette.accentGraphic),
                                systemImage: "arrow.down.circle",
                                pulsing: true,
                                theme: model.activeTheme
                            )
                        } else if model.preferences.localStreamPolish.punctuationEngine == .coreMLAuto {
                            Button {
                                Task { await model.downloadCoreMLPunctuationModel() }
                            } label: {
                                Label("Install CoreML ANE", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .mini))
                            .help("CoreML ANE is selected but Lark (~235 MB) isn't downloaded yet — click to install now (using Fast Rules + Harper until installed).")
                        } else {
                            let activeLabel: String = {
                                let punct = model.preferences.localStreamPolish.punctuationEngine.shortLabel
                                let grammar = model.preferences.localStreamPolish.grammarEngine.shortLabel
                                return "Active: \(punct) + \(grammar)"
                            }()
                            Text(activeLabel)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Punctuation Engine")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Picker("Punctuation Engine", selection: Binding(
                            get: { model.preferences.localStreamPolish.punctuationEngine },
                            set: { model.setLocalPunctuationEngine($0) }
                        )) {
                            ForEach(LocalPunctuationEngine.allCases, id: \.self) { engine in
                                Text(engine.shortLabel).tag(engine)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(model.preferences.localStreamPolish.punctuationEngine.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Grammar Engine")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            let customCount = model.preferences.localStreamPolish.customizedRuleCount
                            Button {
                                showGrammarRulesSheet = true
                            } label: {
                                Label(
                                    customCount > 0 ? "Configure Rules (\(customCount) custom)…" : "Configure Rules…",
                                    systemImage: "slider.horizontal.below.rectangle"
                                )
                            }
                            .controlSize(.mini)
                            .buttonStyle(.bordered)
                            .help("Toggle individual Dictation, macOS Native, and Harper Rust rules (including profanity censoring, commas, lists, and spelling)")
                        }
                        Picker("Grammar Engine", selection: Binding(
                            get: { model.preferences.localStreamPolish.grammarEngine },
                            set: { model.setLocalGrammarEngine($0) }
                        )) {
                            ForEach(LocalGrammarEngine.allCases, id: \.self) { engine in
                                Text(engine.shortLabel).tag(engine)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        Text(model.preferences.localStreamPolish.grammarEngine.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("Restore commas & punctuation live in the voice stream", isOn: Binding(
                        get: { model.preferences.localStreamPolish.liveStreamPunctuationEnabled },
                        set: { model.setLiveStreamPunctuationEnabled($0) }
                    ))
                    .font(.callout)

                    Toggle("Use active window words as temporary vocabulary hints", isOn: Binding(
                        get: { model.preferences.localStreamPolish.activeWindowVocabularyEnabled },
                        set: { model.setActiveWindowVocabularyEnabled($0) }
                    ))
                    .font(.callout)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(CoreMLPunctuationService.modelDisplayName) · \(CoreMLPunctuationService.modelSizeLabel)")
                                .font(.caption.weight(.medium))
                            Text(model.coreMLPunctuationStatusMessage
                                ?? (model.isCoreMLPunctuationInstalled
                                    ? "Downloaded & verified (SHA-256) — restores commas, periods & question marks on ANE in ~10 ms."
                                    : "Optional on-device CoreML FP16 model (handyshed/lark-punctuation) for neural comma placement with zero word rewriting."))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if model.isDownloadingCoreMLPunctuation {
                            ProgressView(value: model.coreMLPunctuationDownloadProgress)
                                .frame(width: 90)
                        } else if model.isCoreMLPunctuationInstalled {
                            Button("Remove", role: .destructive) {
                                Task { await model.removeCoreMLPunctuationModel() }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        } else {
                            Button("Download") {
                                Task { await model.downloadCoreMLPunctuationModel() }
                            }
                            .buttonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small))
                        }
                    }
                    .padding(10)
                    .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)
                }
            }
            .id(SettingsTourStep.dictationStylesAndRules.targetAnchorID)
        }
        .tourSpotlight(active: activeTourStep == .dictationStylesAndRules, accent: tourAccentColor)
    }

    @ViewBuilder
    var nextGenVoiceIntelligenceCard: some View {
        let nextGen = model.preferences.nextGenVoice
        let activeCount = [
            nextGen.instantPasteSilentUpgradeEnabled,
            nextGen.omniSmartRouterEnabled,
            nextGen.prosodyPunctuationEnabled,
            nextGen.retroCaptureEnabled,
            nextGen.codeSpeakEnabled,
            nextGen.voiceActionMacrosEnabled,
            nextGen.emberWalkieTalkieAutoSpeakEnabled,
            nextGen.speakerVoiceprintsEnabled,
        ].filter { $0 }.count
        overviewCard("Next-Gen Voice Intelligence", systemImage: "wand.and.stars") {
            DisclosureGroup(
                isExpanded: Binding(
                    get: { nextGenVoiceExpanded || activeTourStep == .powerWorkflowsAndStudio },
                    set: { nextGenVoiceExpanded = $0 }
                )
            ) {
                nextGenVoiceIntelligenceSection
                    .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Text("Instant Paste, LFM3 Router, Retro-Capture, Code Speak, Macros & Voiceprint")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    OmniStatusPill(
                        title: "\(activeCount)/8 active",
                        tint: activeCount > 0 ? Color(themeColor: model.activeTheme.accentColor) : .secondary,
                        systemImage: "lock.shield.fill",
                        theme: model.activeTheme
                    )
                }
            }
        }
    }

    @ViewBuilder
    var dictionarySection: some View {
        SettingsDictionaryCard(model: model)
    }

    @ViewBuilder
    var nextGenVoiceIntelligenceSection: some View {
        let nextGen = model.preferences.nextGenVoice
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Next-Gen Voice Intelligence", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                OmniStatusPill(
                    title: "Local-First",
                    tint: Color(themeColor: model.activeTheme.accentColor),
                    systemImage: "lock.shield.fill",
                    theme: model.activeTheme
                )
            }

            // #1 Zero-Latency Instant Paste + Silent Upgrade
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Instant Paste + Silent AI Upgrade", isOn: Binding(
                    get: { nextGen.instantPasteSilentUpgradeEnabled },
                    set: { model.setInstantPasteSilentUpgradeEnabled($0) }
                ))
                .font(.callout)
                Text("In Professional, Concise, and Expanded styles, inserts the <15 ms local polish immediately and silently upgrades in place if AI finishes before you type.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // LFM3-Audio-2B Smart Complexity Router
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Toggle("LFM3 Smart Complexity Router (Local + Frontier)", isOn: Binding(
                        get: { nextGen.omniSmartRouterEnabled },
                        set: { model.setOmniSmartRouterEnabled($0) }
                    ))
                    .font(.callout)
                    Spacer()
                    Button("Live Data Path") {
                        model.onOpenDataPath?()
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    if model.isLfm3AudioInstalled {
                        Button("Unload LFM3 RAM") {
                            Task { await model.unloadLfm3AudioFromRAM() }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                }
                Toggle("Speak simple LFM3 replies aloud (24 kHz)", isOn: Binding(
                    get: { nextGen.omniSpeakSimpleRepliesEnabled },
                    set: { model.setOmniSpeakSimpleRepliesEnabled($0) }
                ))
                .font(.caption)
                .padding(.leading, 18)
                .disabled(!nextGen.omniSmartRouterEnabled)
                Text("Answers simple spoken/visual \"Ask AI\" queries directly on-device with LFM3 (and speaks replies via 24 kHz neural TTS), while escalating complex reasoning or coding tasks to Claude/Codex with recalled memories.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text("Long-Term Memories (SQLite FTS5): \(model.omniMemories.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") {
                        Task { await model.refreshOmniMemories() }
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    if !model.omniMemories.isEmpty {
                        Button("Clear Memories") {
                            Task { await model.clearOmniMemories() }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                }
                .padding(.top, 2)
                if !model.omniMemories.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(model.omniMemories.prefix(4)) { mem in
                            HStack(spacing: 6) {
                                Text("[\(mem.category)]")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                Text(mem.content)
                                    .font(.caption2)
                                    .lineLimit(1)
                                Spacer()
                                Button {
                                    Task { await model.deleteOmniMemory(id: mem.id) }
                                } label: {
                                    Image(systemName: "xmark.circle")
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.leading, 8)
                }
            }

            // #3 Prosody-Aware Punctuation
            VStack(alignment: .leading, spacing: 2) {
                Toggle("Prosody-aware punctuation (? / ! / …)", isOn: Binding(
                    get: { nextGen.prosodyPunctuationEnabled },
                    set: { model.setProsodyPunctuationEnabled($0) }
                ))
                .font(.callout)
                Text("Analyzes acoustic pitch rise, emphasis, and trailing cadence directly from your 16 kHz mic buffer in <1 ms.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // #4 Live Repo / Git-Aware Code Speak
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Live Repo / Git-Aware Code Speak", isOn: Binding(
                    get: { nextGen.codeSpeakEnabled },
                    set: { model.setCodeSpeakEnabled($0) }
                ))
                .font(.callout)
                if nextGen.codeSpeakEnabled {
                    Toggle("Wrap matched filenames & symbols in backticks", isOn: Binding(
                        get: { nextGen.codeSpeakWrapBackticks },
                        set: { model.setCodeSpeakWrapBackticks($0) }
                    ))
                    .font(.caption)
                    .padding(.leading, 18)
                }
                Text("Inside IDEs and terminals, indexes active git files & symbols so spoken names format like `AppDelegate.swift` and `finishDictation`.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            // #2 15-Second Time Machine Retro-Capture Ring Buffer (Opt-In)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Toggle("15-Second Time Machine Retro-Capture", isOn: Binding(
                        get: { nextGen.retroCaptureEnabled },
                        set: { model.setRetroCaptureEnabled($0) }
                    ))
                    .font(.callout)
                    Spacer()
                    InlineHotkeyRecorderPill(
                        binding: nextGen.retroCaptureHotkey,
                        theme: model.activeTheme,
                        allowClear: false
                    ) { newBinding in
                        if let newBinding {
                            model.setRetroCaptureHotkey(newBinding)
                        }
                    }
                }
                HStack(spacing: 8) {
                    Text("Opt-in, RAM-only circular buffer (never written to disk; auto-pauses during calls). Press \(nextGen.retroCaptureHotkey.displayName) to transcribe what you just said.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if nextGen.retroCaptureEnabled {
                        Spacer(minLength: 4)
                        Button("Capture Now") {
                            model.onTriggerRetroCapture?()
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                    }
                }
            }
            .padding(10)
            .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)

            // #5 Local-Only Speaker Voiceprint Memory (Opt-In)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Toggle("Local Speaker Voiceprint Memory", isOn: Binding(
                        get: { nextGen.speakerVoiceprintsEnabled },
                        set: { model.setSpeakerVoiceprintsEnabled($0) }
                    ))
                    .font(.callout)
                    Spacer()
                    OmniStatusPill(
                        title: "\(model.enrolledSpeakerVoiceprints.count) Saved",
                        tint: nextGen.speakerVoiceprintsEnabled ? .green : .secondary,
                        systemImage: "person.wave.2.fill",
                        theme: model.activeTheme
                    )
                }
                Text("Strictly opt-in & local-only (0600 file, never uploaded). Renaming a speaker in a call enrolls their voiceprint to auto-label future calls.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if !model.enrolledSpeakerVoiceprints.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(model.enrolledSpeakerVoiceprints) { profile in
                            HStack(spacing: 8) {
                                Image(systemName: "person.circle.fill")
                                    .foregroundStyle(.secondary)
                                Text(profile.displayName)
                                    .font(.caption.weight(.medium))
                                Text("(\(profile.sampleCount) sample\(profile.sampleCount == 1 ? "" : "s"))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(role: .destructive) {
                                    model.deleteSpeakerVoiceprint(id: profile.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                            }
                        }
                        HStack {
                            Spacer()
                            Button("Delete All Voiceprints", role: .destructive) {
                                model.deleteAllSpeakerVoiceprints()
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .padding(10)
            .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)

            // Target-Locked Dictation Mode (Pin Voice-to-Text to a Specific Text Box Until Enter)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Label("Target-Locked Dictation (Until Enter)", systemImage: "lock.rectangle.on.rectangle")
                        .font(.callout.weight(.medium))
                    Spacer()
                    if model.isTargetLocked {
                        OmniStatusPill(
                            title: "Locked: \(model.lockedTargetAppName ?? "Field")",
                            tint: .green,
                            systemImage: "lock.fill",
                            pulsing: true,
                            theme: model.activeTheme
                        )
                    }
                    InlineHotkeyRecorderPill(
                        binding: nextGen.targetLockHotkey,
                        theme: model.activeTheme,
                        allowClear: false
                    ) { newBinding in
                        if let newBinding {
                            model.setTargetLockHotkey(newBinding)
                        }
                    }
                }
                Text("Click any text box and press \(nextGen.targetLockHotkey.displayName) (or a configured mouse button in Personalize → Mouse Controls) to pin voice-to-text onto that box until you press Enter or Esc.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)

            // #6 Chained Voice Action Macros ("Pipeline Snippets") + Resizable Visual Flow Studio
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Toggle("Chained Voice Action Macros", isOn: Binding(
                        get: { nextGen.voiceActionMacrosEnabled },
                        set: { model.setVoiceActionMacrosEnabled($0) }
                    ))
                    .font(.callout)
                    Spacer()
                    Button {
                        VoiceFlowStudioWindowController.shared.show(
                            model: model,
                            initialMacroID: nextGen.voiceActionMacros.first?.id
                        )
                    } label: {
                        Label("Flow Studio…", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .buttonStyle(OmniProminentButtonStyle(
                        tint: Color(themeColor: activePalette.accentGraphic),
                        size: .mini
                    ))
                }
                Text("Spoken multi-step workflows that chain meeting summaries, active window context, AI, Notes, and Ember. Build or wire custom flows visually in Flow Studio, or bind a manual keyboard hotkey to any flow.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if nextGen.voiceActionMacrosEnabled {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(nextGen.voiceActionMacros) { macro in
                            HStack(spacing: 8) {
                                Toggle(isOn: Binding(
                                    get: { macro.enabled },
                                    set: { model.setVoiceActionMacroEnabled(id: macro.id, enabled: $0) }
                                )) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(macro.name)
                                            .font(.caption.weight(.medium))
                                        Text("Say “\(macro.triggers.first ?? macro.name)” · \(macro.steps.count) step\(macro.steps.count == 1 ? "" : "s")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .toggleStyle(.switch)
                                .controlSize(.mini)

                                Spacer()

                                InlineHotkeyRecorderPill(
                                    binding: macro.hotkey,
                                    theme: model.activeTheme,
                                    allowClear: true
                                ) { newBinding in
                                    model.setVoiceActionMacroHotkey(id: macro.id, binding: newBinding)
                                }

                                Button("Edit Flow") {
                                    VoiceFlowStudioWindowController.shared.show(
                                        model: model,
                                        initialMacroID: macro.id
                                    )
                                }
                                .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)

            // #7 Continuous Hands-Free Ember Walkie-Talkie Mode
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Ember Walkie-Talkie Mode", systemImage: "flame.fill")
                            .font(.callout.weight(.medium))
                        Text("Say “walkie talkie with ember” for hands-free back-and-forth voice chat with local Ember. Say “goodbye ember” to end.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    InlineHotkeyRecorderPill(
                        binding: nextGen.walkieTalkieHotkey,
                        theme: model.activeTheme,
                        allowClear: true
                    ) { newBinding in
                        model.setWalkieTalkieHotkey(newBinding)
                    }
                    Button(model.isEmberWalkieTalkieActive ? "End Loop" : "Start Loop") {
                        model.onToggleEmberWalkieTalkie?()
                    }
                    .buttonStyle(OmniProminentButtonStyle(
                        tint: model.isEmberWalkieTalkieActive ? .red : .orange,
                        size: .small
                    ))
                }

                Toggle("Speak Ember's replies aloud automatically", isOn: Binding(
                    get: { nextGen.emberWalkieTalkieAutoSpeakEnabled },
                    set: { model.setEmberWalkieTalkieAutoSpeakEnabled($0) }
                ))
                .font(.caption)
            }
            .padding(10)
            .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)

            // Guided Mic & Voice Profiler
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Mic & Voice Profiler", systemImage: "waveform.and.mic")
                            .font(.callout.weight(.medium))
                        Text("Guided 15-second calibration that measures room noise, SNR, pitch baseline, and question cadence per microphone.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.activeMicVoiceProfile == nil ? "Calibrate Mic…" : "Re-Calibrate…") {
                        showMicProfilerSheet = true
                    }
                    .buttonStyle(OmniProminentButtonStyle(
                        tint: Color(themeColor: activePalette.accentGraphic),
                        size: .small
                    ))
                }

                if let activeProfile = model.activeMicVoiceProfile {
                    HStack(spacing: 8) {
                        OmniStatusPill(
                            title: activeProfile.grade.displayName,
                            tint: activeProfile.grade == .studio || activeProfile.grade == .good ? .green : .orange,
                            systemImage: "checkmark.seal.fill",
                            theme: model.activeTheme
                        )
                        Text("\(activeProfile.microphoneName) · \(Int(activeProfile.snrDecibels.rounded())) dB SNR · \(Int(activeProfile.baselineF0Hz.rounded())) Hz")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if !nextGen.micVoiceProfiles.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(nextGen.micVoiceProfiles) { profile in
                            HStack(spacing: 8) {
                                Image(systemName: "mic.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(profile.microphoneName)
                                    .font(.caption.weight(.medium))
                                Text("\(profile.grade.displayName) · \(Int(profile.snrDecibels.rounded())) dB")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button(role: .destructive) {
                                    model.deleteMicVoiceProfile(id: profile.id)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
            .padding(10)
            .themeSurface(model.activeTheme, cornerRadius: 10, strong: false)
            .sheet(isPresented: $showMicProfilerSheet) {
                MicProfilerSheet(model: model)
            }
        }
    }
}

/// Isolated Personal Dictionary card using a local `@State` draft so typing in the
/// `TextEditor` never serializes/persists `OmniVoicePreferences` on every keystroke.
struct SettingsDictionaryCard: View {
    @Bindable var model: AppModel
    @State private var draftText: String = ""
    @State private var hasLoadedDraft = false
    @State private var commitTask: Task<Void, Never>?

    var body: some View {
        let theme = model.activeTheme
        let learned = model.preferences.dictionaryEntries.filter { $0.source == .learned }
        OmniGlassCard(theme: theme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Personal Dictionary", systemImage: "book.closed")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    let count = model.preferences.dictionaryTerms.count + learned.count
                    if count > 0 {
                        Text("\(count) terms")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                ZStack(alignment: .topLeading) {
                    TextEditor(text: $draftText)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 130)
                        .padding(6)
                        .themeSurface(theme, cornerRadius: 8, strong: false)

                    if draftText.isEmpty {
                        Text("Type custom terms here (one per line)…")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }
                }
                Text("Add names, products, acronyms, and terms OmniCadence should preserve. Use one term per line.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("Automatically learn my corrections", isOn: Binding(
                    get: { model.preferences.autoLearnCorrectionsEnabled },
                    set: { model.setAutoLearnEnabled($0) }
                ))

                if learned.isEmpty {
                    Text("Learned words appear here after OmniCadence picks up a correction (say a word, fix it, and it remembers). Undo within 5s, or remove one here anytime. ⌃⌥T teaches one manually.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(learned) { entry in
                        HStack(alignment: .center, spacing: 8) {
                            HStack(spacing: 6) {
                                Text(entry.canonical)
                                    .font(.callout.weight(.medium))
                                if !entry.aliases.isEmpty {
                                    Text("= heard as: \(entry.aliases.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            Spacer(minLength: 8)
                            Toggle("", isOn: Binding(
                                get: { entry.enabled },
                                set: {
                                    var updated = entry
                                    updated.enabled = $0
                                    model.updateDictionaryEntry(updated)
                                }
                            ))
                            .labelsHidden()
                            Button(role: .destructive) {
                                model.removeDictionaryEntry(id: entry.id)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.red.opacity(0.88))
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Remove “\(entry.canonical)” from learned dictionary")
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
        }
        .onAppear {
            draftText = model.preferences.dictionaryTerms.joined(separator: "\n")
            hasLoadedDraft = true
        }
        .onChange(of: draftText) { _, newValue in
            guard hasLoadedDraft else { return }
            commitTask?.cancel()
            commitTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                let joined = model.preferences.dictionaryTerms.joined(separator: "\n")
                if newValue != joined {
                    model.setDictionaryTermsText(newValue)
                }
            }
        }
        .onChange(of: model.preferences.dictionaryTerms) { _, newTerms in
            let joined = newTerms.joined(separator: "\n")
            if joined != draftText {
                draftText = joined
            }
        }
        .onDisappear {
            commitTask?.cancel()
            commitTask = nil
            if hasLoadedDraft {
                let joined = model.preferences.dictionaryTerms.joined(separator: "\n")
                if draftText != joined {
                    model.setDictionaryTermsText(draftText)
                }
            }
        }
    }
}
