import AppKit
import SwiftUI
import OmniVoiceCore

extension SettingsView {
    @ViewBuilder
    var integrationsSection: some View {
        let activeCategory = model.preferences.defaultAIRoute.category
        let perTask = model.preferences.nextGenVoice.perTaskAIRoutingEnabled
        let registry = model.cachedAgentRegistry
        let discoveredIDs = Set(model.discoveredAgents.map(\.id))

        overviewCard("Default AI Engine", systemImage: "sparkles") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(perTask
                        ? "Default fallback AI engine — individual tasks below can override this with their own engine."
                        : "Single AI engine used everywhere: Dictation Cleanup, Ask AI, Conversations, Editor AI, Translation, and Command Mode.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    OmniStatusPill(
                        title: perTask ? "Per-Task Routing" : model.resolvedUnifiedAILabel,
                        tint: model.isUnifiedAIRouteReady(model.preferences.defaultAIRoute) ? .green : .orange,
                        systemImage: "sparkles",
                        theme: model.activeTheme
                    )
                }

                Picker("AI Mode", selection: Binding<UnifiedAIRoute.Category>(
                    get: { model.preferences.defaultAIRoute.category },
                    set: { model.setDefaultAICategory($0) }
                )) {
                    ForEach(UnifiedAIRoute.Category.allCases) { category in
                        Text(category.displayName).tag(category)
                    }
                }
                .pickerStyle(.segmented)

                switch model.preferences.defaultAIRoute {
                case .auto:
                    Text("Auto picks the first ready engine: a configured API/OAuth provider, then an installed AI Agent CLI, then Built-in Local MLX.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                case .agent(let agentID):
                    let selectedDescriptor = registry.all.first(where: { $0.id == agentID })
                    let acpCleanupState = model.acpState(for: agentID, purpose: .cleanup)
                    let acpInteractiveState = model.acpState(for: agentID, purpose: .interactive)
                    HStack(spacing: 8) {
                        Picker("Default AI Agent", selection: Binding<String>(
                            get: { agentID },
                            set: { model.setDefaultAIRoute(.agent(agentID: $0)) }
                        )) {
                            ForEach(registry.all, id: \.id) { agent in
                                let badge = discoveredIDs.contains(agent.id) ? " ✓" : ""
                                let acpTag: String = {
                                    switch agent.warmTransport {
                                    case .acpStdio: return " · ACP"
                                    case .claudeStreamJSON: return " · Warm"
                                    case nil: return ""
                                    }
                                }()
                                Text("\(agent.displayName) (\(agent.binaryName))\(acpTag)\(badge)").tag(agent.id)
                            }
                        }

                        if let transport = selectedDescriptor?.warmTransport {
                            let ready = acpCleanupState.isReady || acpInteractiveState.isReady
                            let warming = acpCleanupState.isWarming || acpInteractiveState.isWarming
                            let readyTitle = transport == .acpStdio ? "ACP Warm" : "Warm Pool"
                            let warmingTitle = transport == .acpStdio ? "Warming ACP…" : "Warming Pool…"
                            if ready {
                                OmniStatusPill(title: readyTitle, tint: .green, systemImage: "bolt.fill", theme: model.activeTheme)
                            } else if warming {
                                OmniStatusPill(title: warmingTitle, tint: .cyan, systemImage: "flame", theme: model.activeTheme)
                            }
                        }

                        Button(model.isScanningAgents ? "Scanning…" : "Rescan") {
                            Task { await model.discoverSystemAgents() }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                        .disabled(model.isScanningAgents)
                    }
                    Text("Uses your installed CLI subscription everywhere an LLM is needed — API/OAuth setup isn't required.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                case .textLLM(let provider):
                    Picker("Default API / OAuth Provider", selection: Binding<TextLLMProviderKind>(
                        get: { provider },
                        set: { model.setDefaultAIRoute(.textLLM(provider: $0)) }
                    )) {
                        ForEach(TextLLMProviderKind.allCases, id: \.self) { kind in
                            let cfg = model.preferences.textLLMConfiguration(for: kind)
                            let badge = cfg.isConfigured ? " ✓" : ""
                            Text("\(cfg.displayName)\(badge)").tag(kind)
                        }
                    }

                    if !model.preferences.textLLMConfiguration(for: provider).isConfigured {
                        Text("\(model.preferences.textLLMConfiguration(for: provider).displayName) needs an API key, OAuth sign-in, or local endpoint configured in API / OAuth below.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                case .localMLX:
                    HStack(spacing: 8) {
                        Picker("Local MLX Model", selection: llmCleanupLocalModelBinding) {
                            ForEach(CleanupModelRecommendation.allCases) { option in
                                Text("\(option.displayName) (\(option.badge))").tag(option.providerID)
                            }
                        }
                        Button("Manage in Models") {
                            withAnimation(.snappy(duration: 0.22)) {
                                selectedTab = .models
                            }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                    Text("Runs 100% on-device on Apple Silicon with zero network calls or API keys.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.35)

                Toggle("Use different AI engines per task (e.g. Computer Use vs. Ask AI)", isOn: Binding(
                    get: { model.preferences.nextGenVoice.perTaskAIRoutingEnabled },
                    set: { model.setPerTaskAIRoutingEnabled($0) }
                ))
                .font(.callout)

                if perTask {
                    VStack(alignment: .leading, spacing: 8) {
                        perTaskRoutePicker(
                            label: "Dictation Cleanup",
                            route: model.preferences.nextGenVoice.cleanupAIRouteOverride,
                            onChange: model.setCleanupAIRouteOverride
                        )
                        perTaskRoutePicker(
                            label: "Ask AI (Voice & Chat)",
                            route: model.preferences.nextGenVoice.askAIRouteOverride,
                            onChange: model.setAskAIRouteOverride
                        )
                        perTaskRoutePicker(
                            label: "Command Mode (Computer Use)",
                            route: model.preferences.nextGenVoice.commandModeAIRouteOverride,
                            onChange: model.setCommandModeAIRouteOverride
                        )
                        perTaskRoutePicker(
                            label: "Live Translation",
                            route: model.preferences.nextGenVoice.translationAIRouteOverride,
                            onChange: model.setTranslationAIRouteOverride
                        )
                    }
                    .padding(10)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                }
            }
        }

        // Command Mode promoted right below Default AI Engine where it matters!
        overviewCard("Command Mode (Built-in Native Computer-Use)", systemImage: "macwindow.on.rectangle") {
            HStack(spacing: 8) {
                Text("Backing Planner LLM")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                OmniStatusPill(
                    title: model.resolvedCommandModePlannerLabel,
                    tint: model.isUnifiedAIRouteReady(model.effectiveCommandModeAIRoute) ? .green : .orange,
                    systemImage: "cpu",
                    theme: model.activeTheme
                )
            }

            Text("Simple commands run instantly via native rules; multi-step requests run a closed-loop verify-and-replan cycle over the live Accessibility tree (with automatic vision screenshot fallback when UI labels are sparse).")
                .font(.caption)
                .foregroundStyle(.secondary)

            if model.isCommandModePlannerUsingLocalMLX,
               let recommended = model.recommendedCommandModeFastRoute {
                HStack(spacing: 8) {
                    Image(systemName: "lightbulb.fill")
                        .foregroundStyle(.yellow)
                        .font(.caption)
                    Text("Tip: Small local MLX models can struggle with multi-step JSON UI plans. Assign a fast cloud or CLI planner for much higher accuracy.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Button("Use \(model.concreteAIRouteLabel(recommended))") {
                        model.applyRecommendedCommandModePlanner()
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
            }

            HStack(spacing: 8) {
                Button {
                    model.onToggleCommandMode?()
                } label: {
                    Label(
                        model.isCommandModeActive ? "Exit Command Mode" : "Start Command Mode",
                        systemImage: model.isCommandModeActive ? "xmark.circle.fill" : "command.square.fill"
                    )
                }
                .buttonStyle(OmniProminentButtonStyle(
                    tint: model.isCommandModeActive ? .red : Color(themeColor: activePalette.accentGraphic),
                    size: .small
                ))

                if model.isCommandModeActive {
                    OmniStatusPill(title: "Active", tint: .green, systemImage: "waveform", theme: model.activeTheme)
                }

                Spacer()

                InlineHotkeyRecorderPill(
                    binding: model.preferences.nextGenVoice.commandModeHotkey,
                    theme: model.activeTheme,
                    allowClear: true
                ) { newBinding in
                    model.setCommandModeHotkey(newBinding)
                }
            }

            Picker("Window Corner", selection: Binding(
                get: { model.preferences.commandModeCorner },
                set: { model.setCommandModeCorner($0) }
            )) {
                ForEach(CommandModeCorner.allCases, id: \.self) { corner in
                    Text(corner.displayName).tag(corner)
                }
            }
        }

        // Mode-aware configuration panels: show the active engine's config cleanly, tuck inactive ones out of the way!
        if activeCategory == .agent || activeCategory == .auto || perTask {
            agentConfigurationsSection
        } else {
            Section {
                DisclosureGroup("Voice-Triggered CLI Agents (`ask claude`, `ask codex`…) · \(model.discoveredAgents.count) detected") {
                    VStack(alignment: .leading, spacing: 10) {
                        agentConfigurationsBody
                    }
                    .padding(.top, 8)
                }
            }
        }

        if activeCategory == .textLLM || activeCategory == .auto || perTask {
            apiAndOAuthConfigurationsSections
        } else {
            Section {
                DisclosureGroup("API & OAuth Providers (Not required while using \(activeCategory.displayName))") {
                    VStack(alignment: .leading, spacing: 12) {
                        apiConfigurationsBody
                        Divider().opacity(0.35)
                        oauthConfigurationsBody
                    }
                    .padding(.top, 8)
                }
            }
        }

        overviewCard("Ember Integration", systemImage: "flame.fill") {
            let emberEnv = model.emberInfernoEnvironment
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if emberEnv.localEngineRunning {
                        let ver = emberEnv.localEngineVersion.map { " v\($0)" } ?? ""
                        OmniStatusPill(title: "Ember Engine Online\(ver)", tint: .green, systemImage: "flame.fill", theme: model.activeTheme)
                    } else if emberEnv.emberAppPath != nil {
                        OmniStatusPill(title: "Ember.app Installed", tint: .cyan, systemImage: "checkmark.circle.fill", theme: model.activeTheme)
                    } else if model.preferences.emberDelegation.isConfigured {
                        OmniStatusPill(title: "Remote Server Configured", tint: .green, systemImage: "network", theme: model.activeTheme)
                    } else {
                        OmniStatusPill(title: "Ember Not Detected", tint: .secondary, systemImage: "magnifyingglass", theme: model.activeTheme)
                    }

                    if emberEnv.cloudConnected {
                        OmniStatusPill(
                            title: emberEnv.discoveredCloudHost.map { "Cloud · \($0)" } ?? "Cloud Linked",
                            tint: .green,
                            systemImage: "cloud.fill",
                            theme: model.activeTheme
                        )
                    }

                    if emberEnv.omniVoiceLinked {
                        OmniStatusPill(title: "Voice Bridge Linked", tint: .mint, systemImage: "waveform.circle.fill", theme: model.activeTheme)
                    }

                    Spacer()

                    Button {
                        Task { await model.refreshEmberInfernoEnvironment() }
                    } label: {
                        Label("Re-discover", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                    Button("Open Ember") { model.openEmberOrFuegoDesktop() }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }

                VStack(alignment: .leading, spacing: 4) {
                    if emberEnv.localEngineRunning {
                        let surfacesText = emberEnv.connectedSurfaceLabels.isEmpty
                            ? ""
                            : " · Surfaces: \(emberEnv.connectedSurfaceLabels.joined(separator: ", "))"
                        Text("Auto-discovered via \(emberEnv.discoverySource) at \(emberEnv.localEngineURL)\(surfacesText). No manual URL, Company ID, or token needed.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if emberEnv.emberAppPath != nil {
                        Text("Ember.app is installed locally — OmniCadence will auto-start and connect to its local engine on demand.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Install Ember.app on this Mac for zero-config auto-discovery (checks EMBER_ENGINE_URL, discovery.json, localhost:8780, and Bonjour _ember._tcp), or configure a remote Ember server below.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

                Toggle("Override Ask AI to delegate to Ember", isOn: Binding(
                    get: { model.preferences.emberDelegation.enabled },
                    set: { model.setEmberDelegationEnabled($0) }
                ))

                Text("When Off, your Default AI Engine handles Ask AI while saying \u{201C}ember\u{201D} or \u{201C}talk to ember\u{201D} still summons Ember directly. Turn this On only if you want \u{201C}ask ai …\u{201D} and Ask AI Workspace routed to Ember instead.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                DisclosureGroup("Remote Server Fallback (Only if Ember.app isn't installed locally)") {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Ember Server URL", text: Binding(
                            get: { model.preferences.emberDelegation.serverURL },
                            set: { model.setEmberServerURL($0) }
                        ), prompt: Text(EmberDelegationConfiguration.placeholderServerURL))
                        .textFieldStyle(.roundedBorder)

                        HStack(spacing: 8) {
                            TextField("Company ID", text: Binding(
                                get: { model.preferences.emberDelegation.companyID },
                                set: { model.setEmberCompanyID($0) }
                            ), prompt: Text("Company ID"))
                            .textFieldStyle(.roundedBorder)

                            TextField("Ember Agent ID", text: Binding(
                                get: { model.preferences.emberDelegation.agentID },
                                set: { model.setEmberAgentID($0) }
                            ), prompt: Text("Agent ID"))
                            .textFieldStyle(.roundedBorder)
                        }

                        SecureField("Ember API / Session Token (saved in Keychain)", text: Binding(
                            get: { model.emberAPIToken },
                            set: { model.setEmberAPIToken($0) }
                        ))
                        .textFieldStyle(.roundedBorder)

                        HStack(spacing: 8) {
                            Button {
                                Task { await model.testEmberConnection() }
                            } label: {
                                if model.isTestingEmberConnection {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Label("Test Ember Connection", systemImage: "network")
                                }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(model.isTestingEmberConnection || !model.isEmberBackendReady)

                            if let status = model.emberConnectionStatus {
                                Text(status)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.top, 8)
                }
            }
            .task {
                await model.refreshEmberInfernoEnvironment()
            }
        }

        overviewCard("Ember Voice & Persona", systemImage: "person.wave.2.fill") {
            let persona = model.emberVoicePersona
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    OmniStatusPill(
                        title: model.emberVoiceSyncStatus,
                        tint: model.emberVoiceSyncedWithEmber ? .green : .orange,
                        systemImage: model.emberVoiceSyncedWithEmber ? "arrow.triangle.2.circlepath.circle.fill" : "internaldrive.fill",
                        theme: model.activeTheme
                    )

                    Spacer()

                    Button {
                        Task { await model.loadAndSyncEmberVoicePersona() }
                    } label: {
                        if model.isSyncingEmberVoicePersona {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    .disabled(model.isSyncingEmberVoicePersona)

                    Button {
                        Task { await model.previewEmberVoicePersona() }
                    } label: {
                        Label("Preview Voice", systemImage: "speaker.wave.2.fill")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                    Button("Stop") {
                        OmniVoiceSpeaker.shared.stopSpeaking()
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }

                Text("Ember owns her voice identity & speaking style across devices. OmniCadence executes her 24 kHz LFM3 voice locally and keeps a synced SQLite replica so she sounds identical offline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                // Quick Presets
                HStack(spacing: 6) {
                    Text("Preset:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ForEach(EmberVoicePreset.allCases.filter { $0 != .custom }) { preset in
                        let isSelected = persona.presetKind == preset
                        Button(preset.displayName) {
                            Task { await model.applyEmberVoicePreset(preset) }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                        )
                    }
                }

                // Voice + Accent/Locale
                HStack(spacing: 12) {
                    Picker("Voice", selection: Binding<String>(
                        get: { model.emberVoicePersona.voice },
                        set: { newVoice in
                            var next = model.emberVoicePersona
                            next.voice = newVoice
                            Task { await model.saveEmberVoicePersona(next) }
                        }
                    )) {
                        Text("Female").tag("female")
                        Text("Male").tag("male")
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 210)

                    Picker("Accent / Language", selection: Binding<String>(
                        get: { model.emberVoicePersona.locale },
                        set: { newLocale in
                            var next = model.emberVoicePersona
                            next.locale = newLocale
                            Task { await model.saveEmberVoicePersona(next) }
                        }
                    )) {
                        Text("American English (en-US)").tag("en-US")
                        Text("British English (en-GB)").tag("en-GB")
                        Text("Spanish (es)").tag("es")
                        Text("French (fr)").tag("fr")
                        Text("German (de)").tag("de")
                        Text("Japanese (ja)").tag("ja")
                        Text("Portuguese (pt)").tag("pt")
                    }
                    .frame(maxWidth: 240)
                }

                // Expressiveness (Audio Temperature) & Stability (Repetition Penalty)
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Expressiveness")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.2f", model.emberVoicePersona.audioTemperature))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding<Double>(
                                get: { model.emberVoicePersona.audioTemperature },
                                set: { val in
                                    model.emberVoicePersona.audioTemperature = val
                                    model.emberVoicePersona.preset = EmberVoicePreset.custom.rawValue
                                }
                            ),
                            in: 0.20...1.15,
                            step: 0.05,
                            onEditingChanged: { editing in
                                if !editing {
                                    Task { await model.saveEmberVoicePersona(model.emberVoicePersona) }
                                }
                            }
                        )
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Clarity / Stability")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.2f", model.emberVoicePersona.audioRepetitionPenalty))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding<Double>(
                                get: { model.emberVoicePersona.audioRepetitionPenalty },
                                set: { val in
                                    model.emberVoicePersona.audioRepetitionPenalty = val
                                    model.emberVoicePersona.preset = EmberVoicePreset.custom.rawValue
                                }
                            ),
                            in: 1.00...1.45,
                            step: 0.02,
                            onEditingChanged: { editing in
                                if !editing {
                                    Task { await model.saveEmberVoicePersona(model.emberVoicePersona) }
                                }
                            }
                        )
                    }
                }

                Stepper(
                    "Max spoken reply length: \(model.emberVoicePersona.maxSpokenSentences) sentence\(model.emberVoicePersona.maxSpokenSentences == 1 ? "" : "s")",
                    value: Binding<Int>(
                        get: { model.emberVoicePersona.maxSpokenSentences },
                        set: { newVal in
                            var next = model.emberVoicePersona
                            next.maxSpokenSentences = newVal
                            next.preset = EmberVoicePreset.custom.rawValue
                            Task { await model.saveEmberVoicePersona(next) }
                        }
                    ),
                    in: 1...6
                )
                .font(.caption)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("How She Talks (Speaking Style & Personality Prompt)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Save Persona") {
                            var next = model.emberVoicePersona
                            next.preset = EmberVoicePreset.custom.rawValue
                            Task { await model.saveEmberVoicePersona(next) }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                    TextEditor(text: Binding<String>(
                        get: { model.emberVoicePersona.speakingStylePrompt },
                        set: { model.emberVoicePersona.speakingStylePrompt = $0 }
                    ))
                    .font(.callout)
                    .frame(minHeight: 62, maxHeight: 84)
                    .padding(6)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(Color(nsColor: .textBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                }
            }
        }

        overviewCard("Voice Patterns", systemImage: "text.badge.star") {
            let options = providerOptions
            Text("Bind a spoken keyword to a provider. Say \u{201C}ask <keyword> …\u{201D} to route your question to its provider; the answer appears in a bubble you can insert at the cursor.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(model.preferences.askKeywordBindings) { binding in
                KeywordBindingRow(
                    binding: binding,
                    options: options,
                    onChange: { model.updateKeywordBinding($0) },
                    onRemove: { model.removeKeywordBinding(id: binding.id) }
                )
            }

            Button {
                model.addKeywordBinding(AskKeywordBinding(
                    id: UUID().uuidString,
                    keyword: "",
                    target: options.first?.target ?? AskTarget(kind: .agent, id: "claude")))
            } label: {
                Label("Add keyword", systemImage: "plus.circle")
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
        }

        overviewCard("Smart Dictation & Voice Snippets", systemImage: "wand.and.stars") {
            Toggle("Highlight & Transform (Voice Edit Mode)", isOn: Binding(
                get: { model.preferences.voiceEditSelectionEnabled },
                set: { model.setVoiceEditSelectionEnabled($0) }
            ))
            Toggle("Auto-Tone & Code-Aware Formatting Per App", isOn: Binding(
                get: { model.preferences.autoTonePerAppEnabled },
                set: { model.setAutoTonePerAppEnabled($0) }
            ))
            Toggle("Clipboard-Aware Ask AI Context", isOn: Binding(
                get: { model.preferences.clipboardAskContextEnabled },
                set: { model.setClipboardAskContextEnabled($0) }
            ))

            ForEach(model.preferences.voiceSnippets) { snippet in
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("“\(snippet.trigger)”")
                            .font(.callout.weight(.medium))
                        Text(snippet.expansion)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("Remove") { model.removeVoiceSnippet(id: snippet.id) }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .mini))
                }
            }

            DisclosureGroup("Add voice snippet (supports {{date}}, {{time}}, {{clipboard}})") {
                AddVoiceSnippetForm { trigger, expansion in
                    model.addVoiceSnippet(trigger: trigger, expansion: expansion)
                }
            }
        }

        overviewCard("Integration Files", systemImage: "doc.text") {
            HStack {
                Button("Open Raycast Folder") {
                    openProjectResource("integrations/raycast")
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                Button("Open Integration Notes") {
                    openProjectResource("docs/INTEGRATIONS.md")
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }
        }
    }

    @ViewBuilder
    func perTaskRoutePicker(
        label: String,
        route: UnifiedAIRoute?,
        onChange: @escaping (UnifiedAIRoute?) -> Void
    ) -> some View {
        let registry = model.cachedAgentRegistry
        HStack {
            Text(label)
                .font(.caption.weight(.medium))
            Spacer()
            Picker(label, selection: Binding<String>(
                get: { route?.pickerID ?? "inherit" },
                set: { selected in
                    if selected == "inherit" {
                        onChange(nil)
                    } else {
                        onChange(UnifiedAIRoute(pickerID: selected))
                    }
                }
            )) {
                Text("Use Default (\(model.resolvedUnifiedAILabel))").tag("inherit")
                Text("Local MLX (On-Device)").tag("local_mlx")
                ForEach(registry.all, id: \.id) { agent in
                    Text("Agent: \(agent.displayName)").tag("agent:\(agent.id)")
                }
                ForEach(visibleTextLLMProviders) { provider in
                    Text("API/OAuth: \(model.preferences.textLLMConfiguration(for: provider).displayName)").tag("llm:\(provider.rawValue)")
                }
            }
            .labelsHidden()
            .frame(maxWidth: 260)
        }
    }

    @ViewBuilder
    var apiAndOAuthConfigurationsSections: some View {
        overviewCard("API Configurations", systemImage: "key.fill") {
            apiConfigurationsBody
        }
        overviewCard("OAuth Configurations", systemImage: "person.badge.key.fill") {
            oauthConfigurationsBody
        }
    }

    @ViewBuilder
    var apiConfigurationsBody: some View {
        HStack {
            Text("Cloud or local OpenAI/Anthropic endpoints authenticated with an API key.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            if !addableTextLLMProviders.isEmpty {
                Menu {
                    ForEach(addableTextLLMProviders) { provider in
                        Button {
                            model.addTextLLMProvider(provider)
                        } label: {
                            Label(addProviderLabel(for: provider), systemImage: provider.systemImage)
                        }
                    }
                } label: {
                    Label("Add Provider", systemImage: "plus.circle")
                }
            }
        }

        let apiProviders = visibleTextLLMProviders.filter {
            model.preferences.textLLMConfiguration(for: $0).authMode == .apiKey
        }
        if apiProviders.isEmpty {
            Text("No API-key providers yet. Use Add Provider to add one.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 10) {
                ForEach(apiProviders) { provider in
                    textLLMProviderCard(provider)
                }
            }
        }

        if !model.apiProviderTestResult.isEmpty {
            Text(model.apiProviderTestResult)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    @ViewBuilder
    var oauthConfigurationsBody: some View {
        Text("Providers that sign in with OAuth (e.g. Claude Pro/Max, Codex, GitHub Copilot). Add a provider above, then set its Auth Mode to OAuth.")
            .font(.caption)
            .foregroundStyle(.secondary)

        let oauthProviders = visibleTextLLMProviders.filter {
            model.preferences.textLLMConfiguration(for: $0).authMode == .oauth
        }
        if oauthProviders.isEmpty {
            Text("No OAuth providers configured.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 10) {
                ForEach(oauthProviders) { provider in
                    textLLMProviderCard(provider)
                }
            }
        }
    }

    @ViewBuilder
    var agentConfigurationsSection: some View {
        overviewCard("Agent Configurations", systemImage: "terminal") {
            agentConfigurationsBody
        }
    }

    @ViewBuilder
    var agentConfigurationsBody: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Detected automatically on launch from your system PATH and added to Voice Patterns so you can say \u{201C}ask <agent> …\u{201D} or select one below.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 8)

            Button {
                Task { await model.discoverSystemAgents() }
            } label: {
                if model.isScanningAgents {
                    ProgressView().controlSize(.small)
                } else {
                    Label("Rescan", systemImage: "arrow.clockwise")
                }
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            .disabled(model.isScanningAgents)
        }

        if model.isScanningAgents && model.discoveredAgents.isEmpty {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Scanning system for installed AI agents…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if model.discoveredAgents.isEmpty {
            Text("No local AI agent CLIs detected on PATH yet. Install a CLI like Claude, Gemini, Codex, or Antigravity and click Rescan.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            ForEach(model.discoveredAgents) { agent in
                let isDefaultAI = model.preferences.defaultAIRoute == .agent(agentID: agent.id)
                let displayPath = agent.resolvedPath.replacingOccurrences(
                    of: NSHomeDirectory(),
                    with: "~"
                )
                HStack(alignment: .center, spacing: 10) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(agent.displayName)
                                .font(.body.weight(.medium))
                            Text("ask \(agent.primaryKeyword)")
                                .font(.caption2.monospaced())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        Text(displayPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    if isDefaultAI {
                        Label("Default AI", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    } else {
                        Button("Set as Default AI") {
                            model.selectAgentForDefaultAsk(agent)
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }
                }
            }
        }

        ForEach(model.preferences.customAgents) { agent in
            let isDefaultAI = model.preferences.defaultAIRoute == .agent(agentID: agent.id)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(agent.displayName)
                    Text("say \u{201C}ask \(agent.keyword)\u{201D} · \(agent.binaryPath)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isDefaultAI {
                    Label("Default AI", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Button("Set as Default AI") {
                        model.setDefaultAIRoute(.agent(agentID: agent.id))
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }
                Button("Remove") { model.removeCustomAgent(id: agent.id) }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }
        }

        DisclosureGroup("Add a custom agent") {
            AddCustomAgentForm { model.addCustomAgent($0) }
        }
    }

    var providerOptions: [ProviderOption] {
        var options: [ProviderOption] = []
        var seenTargets = Set<AskTarget>()

        for provider in visibleTextLLMProviders {
            let config = model.preferences.textLLMConfiguration(for: provider)
            let suffix = config.authMode == .oauth ? "OAuth" : "API"
            let target = AskTarget(kind: .textLLM, id: provider.rawValue)
            if seenTargets.insert(target).inserted {
                options.append(ProviderOption(
                    label: "\(config.displayName) · \(suffix)",
                    target: target))
            }
        }
        // Detected local system agents come first and are ready to select immediately.
        for agent in model.discoveredAgents {
            let target = AskTarget(kind: .agent, id: agent.id)
            if seenTargets.insert(target).inserted {
                options.append(ProviderOption(
                    label: "\(agent.displayName) · agent",
                    target: target))
            }
        }
        // Preserve any already-bound built-in agent so its Picker tag always resolves.
        let boundAgentIDs = Set(model.preferences.askKeywordBindings.compactMap {
            $0.target.kind == .agent ? $0.target.id : nil
        })
        for agent in AgentRegistry.defaultBuiltIns where boundAgentIDs.contains(agent.id) {
            let target = AskTarget(kind: .agent, id: agent.id)
            if seenTargets.insert(target).inserted {
                options.append(ProviderOption(
                    label: "\(agent.displayName) · agent",
                    target: target))
            }
        }
        for agent in model.preferences.customAgents {
            let target = AskTarget(kind: .agent, id: agent.id)
            if seenTargets.insert(target).inserted {
                options.append(ProviderOption(
                    label: "\(agent.displayName) · agent",
                    target: target))
            }
        }
        return options
    }

    var visibleTextLLMProviders: [TextLLMProviderKind] {
        TextLLMProviderKind.allCases.filter { provider in
            model.preferences.textLLMConfiguration(for: provider).isVisibleInSettings
        }
    }

    var addableTextLLMProviders: [TextLLMProviderKind] {
        let visible = Set(visibleTextLLMProviders)
        return TextLLMProviderKind.allCases.filter { !visible.contains($0) }
    }

    func addProviderLabel(for provider: TextLLMProviderKind) -> String {
        provider == TextLLMProviderKind.custom ? "Custom OpenAI-Compatible API" : provider.displayName
    }

    @ViewBuilder
    func textLLMProviderCard(_ provider: TextLLMProviderKind) -> some View {
        let configuration = model.preferences.textLLMConfiguration(for: provider)
        let modelOptions = model.textLLMModelOptions[provider] ?? []
        let discoveryStatus = model.textLLMModelDiscoveryStatus[provider]
        let authStatus = model.textLLMOAuthStatus[provider]

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Label(configuration.displayName, systemImage: provider.systemImage)
                    .font(.headline)

                Spacer()

                Button(role: .destructive) {
                    model.removeTextLLMProvider(provider)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .labelStyle(.iconOnly)
                .help("Remove provider")
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Connection")
                        .foregroundStyle(.secondary)

                    Text(provider.defaultTransport.displayName)
                        .foregroundStyle(.primary)
                }

                if provider == .custom {
                    GridRow {
                        Text("Name")
                            .foregroundStyle(.secondary)

                        TextField("Custom provider name", text: textLLMCustomNameBinding(provider))
                            .textFieldStyle(.roundedBorder)
                    }
                }

                if provider != .githubCopilot {
                    GridRow {
                        Text("Base URL")
                            .foregroundStyle(.secondary)

                        TextField(provider.defaultBaseURL.isEmpty ? "https://host/v1" : provider.defaultBaseURL, text: textLLMBaseURLBinding(provider))
                            .textFieldStyle(.roundedBorder)
                    }
                }

                GridRow {
                    Text("Model")
                        .foregroundStyle(.secondary)

                    if modelOptions.isEmpty {
                        TextField("Refresh models to populate", text: textLLMModelBinding(provider))
                            .textFieldStyle(.roundedBorder)
                    } else {
                        Picker("Model", selection: textLLMModelBinding(provider)) {
                            Text("Select Model").tag("")
                            ForEach(modelOptions, id: \.self) { modelID in
                                Text(modelID).tag(modelID)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 320)
                    }
                }

                if provider.requiresOAuth {
                    GridRow {
                        Text("Access Token")
                            .foregroundStyle(.secondary)

                        SecureField(provider == .codex ? "Codex user auth token" : "GitHub device auth token", text: textLLMOAuthAccessTokenBinding(provider))
                            .textFieldStyle(.roundedBorder)
                    }
                } else {
                    GridRow {
                        Text("API Key")
                            .foregroundStyle(.secondary)

                        SecureField("Stored locally in OmniCadence preferences", text: textLLMAPIKeyBinding(provider))
                            .textFieldStyle(.roundedBorder)
                    }
                }
            }
            .disabled(!configuration.enabled)

            if configuration.transport == .openAICompatible {
                textLLMHeadersEditor(provider)
                    .disabled(!configuration.enabled)
            }

            if provider == .githubCopilot {
                DisclosureGroup("Advanced OAuth App") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Device Sync uses OmniCadence's built-in GitHub Copilot device client. Override this only for development or a registered OmniCadence OAuth app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        TextField("Optional OAuth client override", text: textLLMOAuthClientIDBinding(provider))
                            .textFieldStyle(.roundedBorder)
                    }
                    .padding(.top, 4)
                }
                .disabled(!configuration.enabled)
            }

            HStack {
                Spacer()

                if provider.requiresOAuth {
                    Button(provider == .githubCopilot ? "Device Sync" : "Authorize") {
                        Task {
                            await model.authorizeTextLLMProvider(provider)
                        }
                    }
                }

                Button("Refresh Models") {
                    Task {
                        await model.refreshTextLLMModels(provider)
                    }
                }

                Button("Test") {
                    Task {
                        await model.testTextLLMProvider(provider)
                    }
                }
                .disabled(!configuration.isConfigured)
            }

            if let discoveryStatus {
                Text(discoveryStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if let authStatus {
                Text(authStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
        .themeSurface(model.activeTheme, cornerRadius: 8, strong: false, interactive: false)
    }

    @ViewBuilder
    func textLLMHeadersEditor(_ provider: TextLLMProviderKind) -> some View {
        let headers = model.preferences.textLLMConfiguration(for: provider).headers

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Headers")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    addTextLLMHeader(provider)
                } label: {
                    Label("Add Header", systemImage: "plus")
                }
                .controlSize(.small)
            }

            if headers.isEmpty {
                Text("Optional request headers for OpenAI-compatible providers such as Kimi, OpenRouter, or local gateways.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(headers) { header in
                    HStack(spacing: 8) {
                        Toggle("", isOn: textLLMHeaderEnabledBinding(provider, headerID: header.id))
                            .labelsHidden()
                            .frame(width: 22)

                        TextField("Header", text: textLLMHeaderNameBinding(provider, headerID: header.id))
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 120)

                        SecureField("Value", text: textLLMHeaderValueBinding(provider, headerID: header.id))
                            .textFieldStyle(.roundedBorder)

                        Button {
                            removeTextLLMHeader(provider, headerID: header.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    func openProjectResource(_ relativePath: String) {
        if let url = projectResourceURL(relativePath) {
            NSWorkspace.shared.open(url)
        } else {
            NSSound.beep()
        }
    }

    func projectResourceURL(_ relativePath: String) -> URL? {
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let candidates = [
            sourceRoot,
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        ]

        for root in candidates {
            let candidate = root.appending(path: relativePath)
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

}

/// Form to register a custom Ask AI agent: a voice keyword + a CLI binary path, with
/// an Advanced disclosure for the exact invocation. The prompt is always passed as a
/// discrete argument (or stdin), never interpolated into a shell string.
/// One selectable provider in the keyword-binding picker. `id` is stable across renders
/// so SwiftUI keeps option identity; `target` is what gets persisted onto the binding.
struct ProviderOption: Identifiable, Hashable {
    let label: String
    let target: AskTarget
    var id: String { "\(target.kind.rawValue):\(target.id)" }
}

/// Editor row: a free-form keyword field + a provider picker, both writing the whole
/// `AskKeywordBinding` back through `onChange`.
struct KeywordBindingRow: View {
    let binding: AskKeywordBinding
    let options: [ProviderOption]
    let onChange: (AskKeywordBinding) -> Void
    let onRemove: () -> Void

    @State private var keyword: String

    init(binding: AskKeywordBinding,
         options: [ProviderOption],
         onChange: @escaping (AskKeywordBinding) -> Void,
         onRemove: @escaping () -> Void) {
        self.binding = binding
        self.options = options
        self.onChange = onChange
        self.onRemove = onRemove
        _keyword = State(initialValue: binding.keyword)
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField("keyword", text: $keyword)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 160)
                .onSubmit(commitKeyword)

            Picker("", selection: targetSelection) {
                ForEach(options) { option in
                    Text(option.label).tag(option.target)
                }
            }
            .labelsHidden()

            Spacer()

            Button(role: .destructive, action: onRemove) {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Remove keyword")
        }
    }

    private var targetSelection: Binding<AskTarget> {
        Binding(
            get: { binding.target },
            set: { onChange(AskKeywordBinding(id: binding.id, keyword: keyword, target: $0)) }
        )
    }

    private func commitKeyword() {
        onChange(AskKeywordBinding(id: binding.id, keyword: keyword, target: binding.target))
    }
}

struct AddVoiceSnippetForm: View {
    var onAdd: (String, String) -> Void
    @State private var trigger = ""
    @State private var expansion = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Spoken trigger (e.g. my calendar link)", text: $trigger)
            TextField("Expansion (supports {{date}}, {{time}}, {{clipboard}})", text: $expansion)
            Button("Add snippet") {
                onAdd(trigger, expansion)
                trigger = ""
                expansion = ""
            }
            .disabled(trigger.trimmingCharacters(in: .whitespaces).isEmpty || expansion.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .textFieldStyle(.roundedBorder)
        .padding(.vertical, 4)
    }
}

struct AddCustomAgentForm: View {
    var onAdd: (AgentConfiguration) -> Void

    @State private var name = ""
    @State private var keyword = ""
    @State private var binaryPath = ""
    @State private var argsTemplate = "{prompt}"
    @State private var usesStdin = false

    private var canAdd: Bool {
        !name.trimmingCharacters(in: .whitespaces).isEmpty
            && !binaryPath.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name (e.g. GLM)", text: $name)
            TextField("Voice keyword (defaults to the name)", text: $keyword)
            HStack {
                TextField("CLI path (e.g. /Users/you/.glm/bin/glm)", text: $binaryPath)
                Button("Browse…") { browse() }
            }
            DisclosureGroup("Advanced") {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Command arguments — use {prompt}", text: $argsTemplate)
                    Toggle("Send the prompt on stdin instead of an argument", isOn: $usesStdin)
                        .font(.caption)
                }
            }
            Button("Add agent") { add() }
                .disabled(!canAdd)
        }
        .textFieldStyle(.roundedBorder)
        .padding(.vertical, 4)
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the agent CLI binary"
        if panel.runModal() == .OK, let url = panel.url {
            binaryPath = url.path
        }
    }

    private func add() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let resolvedKeyword = keyword.trimmingCharacters(in: .whitespaces).isEmpty
            ? trimmedName : keyword
        let tokens = argsTemplate.split(separator: " ").map(String.init)
        let argsForMode = usesStdin ? tokens.filter { $0 != "{prompt}" }
                                    : (tokens.isEmpty ? ["{prompt}"] : tokens)
        let agent = AgentConfiguration(
            id: UUID().uuidString,
            displayName: trimmedName,
            keyword: resolvedKeyword.lowercased(),
            binaryPath: binaryPath.trimmingCharacters(in: .whitespaces),
            argsTemplate: argsForMode,
            usesStdin: usesStdin,
            streamFormat: .plainText
        )
        onAdd(agent)
        name = ""; keyword = ""; binaryPath = ""; argsTemplate = "{prompt}"; usesStdin = false
    }
}
