import AppKit
import SwiftUI
import OmniVoiceCore

struct SettingsView: View {
    static let preferredWidth: CGFloat = 740

    @Bindable var model: AppModel
    let showTestCaption: () -> Void
    let requestAccessibilityPermission: () -> Void
    let resetAccessibilityPermission: () -> Void
    let refreshPermissions: () -> Void
    let showConversationHistory: () -> Void
    let openConversationMode: () -> Void
    let openEditor: () -> Void
    let openAskAI: () -> Void

    @State private var selectedTab: SettingsTab = .overview
    @State private var selectedCapability: CapabilityInfo?
    @State private var hotMenuAdvancedExpanded = false
    @State private var confirmClearConversations = false
    @State private var confirmClearAIThreads = false
    @State private var showMicProfilerSheet = false
    @State private var showCustomStyleEditor = false
    @State private var editingCustomStyle: CustomDictationStyle?
    @State private var showGrammarRulesSheet = false
    @State private var activeTourStep: SettingsTourStep?
    @Namespace private var settingsTabNamespace
    @Environment(\.colorScheme) private var colorScheme

    // Apple Speech is offered only where the SpeechAnalyzer runtime exists.
    private let providerOrder = ASRProviderKind.userSelectableCases.filter {
        $0 != .appleSpeech || AppleSpeechAvailability.isSupported
    }

    var body: some View {
        VStack(spacing: 0) {
            settingsTabStrip
            Divider()
            if let tourStep = activeTourStep {
                SettingsLiveTourBanner(
                    step: tourStep,
                    theme: model.activeTheme,
                    onBack: {
                        if let prev = SettingsTourStep(rawValue: tourStep.rawValue - 1) {
                            navigateToTourStep(prev)
                        }
                    },
                    onNext: {
                        if let next = SettingsTourStep(rawValue: tourStep.rawValue + 1) {
                            navigateToTourStep(next)
                        }
                    },
                    onQuickAction: tourStep.quickActionTitle == nil ? nil : {
                        switch tourStep {
                        case .dictationStylesAndRules:
                            showGrammarRulesSheet = true
                        case .powerWorkflowsAndStudio:
                            VoiceFlowStudioWindowController.shared.show(
                                model: model,
                                initialMacroID: model.preferences.nextGenVoice.voiceActionMacros.first?.id
                            )
                        default:
                            break
                        }
                    },
                    onExit: {
                        withAnimation(.snappy(duration: 0.2)) {
                            activeTourStep = nil
                        }
                    }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                Divider().opacity(0.35)
            }
            selectedTabContent
            if !model.accessibilityTrusted {
                Divider()
                AccessibilityDragBar(
                    theme: model.activeTheme,
                    openSettings: requestAccessibilityPermission,
                    resetPermission: resetAccessibilityPermission
                )
            }
        }
        .frame(width: Self.preferredWidth)
        .frame(minHeight: 660)
        .sheet(item: $selectedCapability) { capability in
            CapabilityDetailSheet(capability: capability, theme: model.activeTheme)
        }
        .sheet(isPresented: $showCustomStyleEditor) {
            CustomStyleEditorSheet(model: model, initialStyle: editingCustomStyle)
        }
        .sheet(isPresented: $showGrammarRulesSheet) {
            GrammarRulesSheet(model: model)
        }
        .alert("Clear conversation database?", isPresented: $confirmClearConversations) {
            Button("Clear Conversations", role: .destructive) {
                Task { await model.clearConversationDatabase() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes saved conversations from the local engine database. Archived transcript files stay on disk.")
        }
        .alert("Clear AI threads?", isPresented: $confirmClearAIThreads) {
            Button("Clear AI Threads", role: .destructive) {
                model.clearAskAIThreads()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes Ask AI chat threads and attachments. Editor documents and notes are not changed.")
        }
        .themeWindowBackground(model.activeTheme)
    }

    private var settingsTabStrip: some View {
        Group {
            if #available(macOS 26.0, *) {
                GlassEffectContainer(spacing: 7) {
                    settingsTabButtons
                }
            } else {
                settingsTabButtons
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .animation(.snappy(duration: 0.28), value: selectedTab)
    }

    private var settingsTabButtons: some View {
        HStack(spacing: 6) {
            ForEach(SettingsTab.allCases) { tab in
                Button {
                    withAnimation(.snappy(duration: 0.28)) {
                        selectedTab = tab
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: selectedTab == tab ? 24 : 22, weight: .semibold))
                            .frame(width: 50, height: 30)
                            .scaleEffect(selectedTab == tab ? 1.04 : 1.0)

                        Text(tab.title)
                            .font(.system(size: 9, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.76)
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 4)
                    .frame(minWidth: tab.minimumTabWidth, maxWidth: .infinity, minHeight: 58)
                    .background {
                        selectedTabBackground(for: tab)
                            .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selectedTab == tab ? Color(themeColor: activePalette.accentText) : .secondary)
                .liquidGlassMotion(model.activeTheme, strong: selectedTab == tab)
                .help(tab.title)
            }
        }
    }

    private var activePalette: ResolvedThemePalette {
        model.activeTheme.resolvedPalette(for: colorScheme)
    }

    @ViewBuilder
    private func selectedTabBackground(for tab: SettingsTab) -> some View {
        if selectedTab == tab {
            if #available(macOS 26.0, *) {
                SettingsTabLiquidBlob(theme: model.activeTheme)
                    .frame(width: tab.minimumTabWidth + 16, height: 54)
                    .glassEffectID("settings-selected-tab", in: settingsTabNamespace)
                    .matchedGeometryEffect(id: "settings-selected-tab", in: settingsTabNamespace)
            } else {
                SettingsTabLiquidBlob(theme: model.activeTheme)
                    .frame(width: tab.minimumTabWidth + 16, height: 54)
                    .matchedGeometryEffect(id: "settings-selected-tab", in: settingsTabNamespace)
            }
        }
    }

    @ViewBuilder
    private var selectedTabContent: some View {
        switch selectedTab {
        case .overview:
            cardScrollPage {
                statusSection
                firstRunSetupSection
                accountSection
                startupPreflightSection
                storageSection
                testSection
            }
        case .dictation:
            cardScrollPage {
                dictationSection
                dictionarySection
            }
        case .appearance:
            cardScrollPage {
                ThemeStudioView(model: model)
                recordingCueSection
                hotkeySection
                    .id(SettingsTourStep.hotkeysAndMouse.targetAnchorID)
                    .tourSpotlight(active: activeTourStep == .hotkeysAndMouse, accent: tourAccentColor)
                mouseControlsSection
                    .tourSpotlight(active: activeTourStep == .hotkeysAndMouse, accent: tourAccentColor)
            }
        case .models:
            cardScrollPage {
                omniModelsSection
                serviceModeSection
                modelSection
                    .id(SettingsTourStep.modelsAndHelpIcons.targetAnchorID)
                    .tourSpotlight(active: activeTourStep == .modelsAndHelpIcons, accent: tourAccentColor)
                cleanupModelsSection
                    .tourSpotlight(active: activeTourStep == .modelsAndHelpIcons, accent: tourAccentColor)
                diarizationModelSection
                customModelSection
            }
            .task {
                await model.refreshLoadedModelMemoryState()
                await model.refreshOmniMemories()
            }
        case .translation:
            tabPage {
                translationSection
                    .id(SettingsTourStep.liveTranslation.targetAnchorID)
            }
            .tourSpotlight(active: activeTourStep == .liveTranslation, accent: tourAccentColor)
        case .integrations:
            tabPage {
                integrationsSection
                    .id(SettingsTourStep.unifiedAIAndCommandMode.targetAnchorID)
            }
            .tourSpotlight(active: activeTourStep == .unifiedAIAndCommandMode, accent: tourAccentColor)
        case .help:
            tabPage {
                quickReferenceSection
            }
        }
    }

    private func navigateToTourStep(_ step: SettingsTourStep) {
        withAnimation(.snappy(duration: 0.24)) {
            activeTourStep = step
            if let targetTab = SettingsTab(rawValue: step.tabRawValue) {
                selectedTab = targetTab
            }
        }
    }

    private var tourAccentColor: Color {
        Color(themeColor: activePalette.accentGraphic)
    }

    private func cardScrollPage<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    content()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
            }
            .scrollIndicators(.automatic)
            .onChange(of: activeTourStep) { _, newStep in
                guard let newStep else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    withAnimation(.easeInOut(duration: 0.3)) {
                        proxy.scrollTo(newStep.targetAnchorID, anchor: .top)
                    }
                }
            }
            .onAppear {
                if let step = activeTourStep {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(step.targetAnchorID, anchor: .top)
                        }
                    }
                }
            }
        }
    }

    private func tabPage<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Form {
            content()
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private func overviewCard<Content: View>(
        _ title: String,
        systemImage: String,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        OmniGlassCard(theme: model.activeTheme, cornerRadius: 14, strong: false, padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: systemImage)
                    .font(.subheadline.weight(.semibold))
                content()
            }
        }
    }

    private var accountSection: some View {
        overviewCard("Account", systemImage: "person.crop.circle") {
            AccountSettingsSection(model: model, entitlement: model.entitlement)
        }
    }

    @ViewBuilder
    private var firstRunSetupSection: some View {
        if !model.preferences.firstRunSetupCompleted {
            overviewCard("First Run Setup", systemImage: "sparkles") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("OmniCadence needs permissions and a CoreML Neural Engine or local MLX speech model before dictation feels instant.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    setupChecklistRow(
                        title: "Microphone",
                        detail: model.microphoneAuthorized
                            ? "Allowed"
                            : "Allow microphone capture so OmniCadence can hear dictation.",
                        state: model.microphoneAuthorized ? .passed : .failed
                    )

                    setupChecklistRow(
                        title: "Accessibility",
                        detail: model.accessibilityTrusted
                            ? "Allowed"
                            : "Allow Accessibility so OmniCadence can insert text at the cursor.",
                        state: model.accessibilityTrusted ? .passed : .failed
                    )

                    setupChecklistRow(
                        title: "Speech Model",
                        detail: firstRunSpeechModelDetail,
                        state: firstRunSpeechModelState
                    )

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button("Refresh Checks") {
                                refreshPermissions()
                                Task {
                                    await model.refreshEngineStatus()
                                    await model.refreshStartupChecks()
                                }
                            }

                            if !model.microphoneAuthorized {
                                Button("Fix Microphone") {
                                    openMicrophoneSettings()
                                }
                            }

                            if !model.accessibilityTrusted {
                                Button("Fix Accessibility") {
                                    requestAccessibilityPermission()
                                }
                            }
                        }

                        HStack {
                            Button(modelDownloadButtonTitle) {
                                selectedTab = .models
                                Task {
                                    await model.downloadSelectedModel()
                                    await model.refreshStartupChecks()
                                }
                            }
                            .disabled(isModelActionRunning || selectedModelStatus == nil)

                            Button("Show Caption") {
                                showTestCaption()
                            }

                            Button("Finish Setup") {
                                model.completeFirstRunSetup()
                            }
                        }
                    }
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private var statusSection: some View {
        SettingsOverviewView(
            model: model,
            selectedProviderStatus: selectedProviderStatus,
            streamChunkText: streamChunkText,
            streamBytesText: byteCount(model.streamingDiagnostics.bytesSent),
            showTestCaption: showTestCaption,
            requestAccessibilityPermission: requestAccessibilityPermission,
            resetAccessibilityPermission: resetAccessibilityPermission,
            refreshPermissions: refreshPermissions,
            showConversationHistory: showConversationHistory,
            openConversationMode: openConversationMode,
            openEditor: openEditor,
            openAskAI: openAskAI
        ) {
            selectedProviderRecoveryCard
        }
    }

    @ViewBuilder
    private var startupPreflightSection: some View {
        overviewCard("Startup Preflight", systemImage: "checklist") {
            if model.startupChecks.isEmpty {
                Text("No startup check has run yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.startupChecks) { check in
                    startupCheckRow(check)
                }
            }

            HStack {
                Button("Refresh Checks") {
                    refreshPermissions()
                    Task {
                        await model.refreshStartupChecks()
                    }
                }

                if startupChecksContainAction(.accessibility) {
                    Button("Fix Accessibility") {
                        requestAccessibilityPermission()
                        Task {
                            await model.refreshStartupChecks()
                        }
                    }

                    Button("Reset Accessibility") {
                        resetAccessibilityPermission()
                        Task {
                            await model.refreshStartupChecks()
                        }
                    }
                }

                if startupChecksContainAction(.microphone) {
                    Button("Fix Microphone") {
                        openMicrophoneSettings()
                        Task {
                            await model.refreshStartupChecks()
                        }
                    }
                }

                if startupChecksContainAction(.engine) {
                    Button("Restart Engine") {
                        Task {
                            await model.restartEngine()
                        }
                    }
                }

                if startupChecksContainAction(.model) {
                    Button("Download Model") {
                        Task {
                            await model.downloadSelectedModel()
                            await model.refreshStartupChecks()
                        }
                    }
                }

                if startupChecksContainAction(.diarizationModel) {
                    Button("Download Diarization") {
                        selectedTab = .models
                        Task {
                            await model.downloadSelectedDiarizationModel()
                            await model.refreshStartupChecks()
                        }
                    }
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private var storageSection: some View {
        overviewCard("Storage", systemImage: "externaldrive") {
            Toggle("Archive Conversations", isOn: automaticallyArchiveConversationsBinding)

            LabeledContent("Folder", value: model.conversationArchiveRootURL.path)

            HStack {
                Button("Choose Folder") {
                    chooseDirectory(title: "Choose OmniCadence Archive Folder", onSelect: model.setConversationArchiveFolderPath)
                }

                Button("Use Documents") {
                    model.setConversationArchiveFolderPath(ConversationArchive.defaultRootURL().path)
                }

                Button("Reveal") {
                    try? FileManager.default.createDirectory(
                        at: model.conversationArchiveRootURL,
                        withIntermediateDirectories: true
                    )
                    NSWorkspace.shared.activateFileViewerSelecting([model.conversationArchiveRootURL])
                }

                Button("Sync Archive") {
                    Task { await model.syncConversationArchiveToDatabase() }
                }
                .help("Import archived conversation JSON files into the local engine database.")
            }

            HStack {
                Button("Clear Conversations", role: .destructive) {
                    confirmClearConversations = true
                }
                .disabled(model.isConversationRecording)
                .help("Remove saved conversations from the local engine database while leaving archive files on disk.")

                Button("Clear AI Threads", role: .destructive) {
                    confirmClearAIThreads = true
                }
                .disabled(model.askAIThreads.isEmpty)
                .help("Remove Ask AI chat threads without deleting editor documents or notes.")
            }

            .controlSize(.small)
            .buttonStyle(.bordered)

            Text("Conversation transcripts are mirrored here as Markdown and JSON. OmniCadence keeps its internal engine database in Application Support.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func startupCheckRow(_ check: StartupCheckItem) -> some View {
        setupChecklistRow(title: check.title, detail: check.detail, state: check.state)
    }

    private func setupChecklistRow(
        title: String,
        detail: String,
        state: StartupCheckState
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: startupCheckIcon(for: state))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(startupCheckColor(for: state))
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 10)

            Text(state.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(startupCheckColor(for: state))
        }
        .padding(.vertical, 4)
    }

    private func startupChecksContainAction(_ action: StartupCheckAction) -> Bool {
        model.startupChecks.contains { $0.action == action }
    }

    private func openMicrophoneSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func startupCheckIcon(for state: StartupCheckState) -> String {
        switch state {
        case .checking: "clock"
        case .passed: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    private func startupCheckColor(for state: StartupCheckState) -> Color {
        switch state {
        case .checking: .secondary
        case .passed: .green
        case .warning: .orange
        case .failed: .red
        }
    }

    @ViewBuilder
    private var dictationSection: some View {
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
                            let registry = AgentRegistry(custom: model.preferences.customAgents)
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

                Divider().opacity(0.35)

                nextGenVoiceIntelligenceSection
                    .id(SettingsTourStep.powerWorkflowsAndStudio.targetAnchorID)
                    .padding(activeTourStep == .powerWorkflowsAndStudio ? 8 : 0)
                    .tourSpotlight(active: activeTourStep == .powerWorkflowsAndStudio, accent: tourAccentColor)
            }
            .id(SettingsTourStep.dictationStylesAndRules.targetAnchorID)
        }
        .tourSpotlight(active: activeTourStep == .dictationStylesAndRules, accent: tourAccentColor)
    }

    @ViewBuilder
    private var selectedProviderRecoveryCard: some View {
        if let issue = model.selectedProviderIssue {
            VStack(alignment: .leading, spacing: 8) {
                Text(issue.title)
                    .font(.callout.weight(.semibold))
                Text(issue.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                providerRecoveryActions
            }
            .padding(10)
            .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
        }
    }

    private func speechModelCard(_ recommendation: SpeechModelRecommendation) -> some View {
        let isNativeCoreML = recommendation == .parakeetCoreMLANE
        let status = isNativeCoreML ? nil : model.modelStatus(forProviderID: recommendation.providerID)
        let providerInfo = isNativeCoreML ? nil : model.providerInfo(for: recommendation.providerKind)
        let isSelected = model.preferences.asrProvider == recommendation.providerKind
        let isRunning = isModelActionRunning(providerID: recommendation.providerID)
        let coreMLCached = isNativeCoreML && CoreMLParakeetTranscriber().isModelCached
        let cardState: (label: String, color: Color) = isNativeCoreML
            ? (isSelected ? ("Selected (ANE)", .green) : (coreMLCached ? ("Ready (ANE)", .green) : ("Auto-downloads", .secondary)))
            : speechModelCardState(
                status: status,
                providerInfo: providerInfo,
                isSelected: isSelected
            )
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(status?.label ?? recommendation.displayName)
                            .font(.callout.weight(.semibold))
                        Text(status?.recommendation ?? recommendation.badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color(themeColor: model.activeTheme.accentColor))
                        OmniHelpPopoverButton(
                            title: status?.label ?? recommendation.displayName,
                            shortTip: "What this speech model does",
                            detail: speechModelHelpDetail(for: recommendation),
                            bullets: speechModelHelpBullets(for: recommendation)
                        )
                    }
                    Text(status?.detail ?? recommendation.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Text(cardState.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(cardState.color)
            }

            if let status {
                HStack(spacing: 12) {
                    if let size = status.size {
                        Label(size, systemImage: "externaldrive")
                    }
                    if let precision = status.precision {
                        Label(precision, systemImage: "gauge.with.dots.needle.67percent")
                    }
                    if status.requiresHFAuth {
                        Label("HF gated", systemImage: "lock")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            speechModelCapabilityBadges(recommendation)

            if let message = modelMessage(providerID: recommendation.providerID, status: status) {
                Text(message)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if let providerInfo, !providerInfo.available, status?.installed == true {
                Text(providerInfo.reason ?? "\(providerInfo.label) runtime is unavailable.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if isRunning {
                HStack(spacing: 8) {
                    if let progress = model.localDownloadProgress[recommendation.providerID], progress > 0.03, progress < 1.0 {
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(model.localDownloadMessages[recommendation.providerID] ?? "Downloading...")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            } else if let localMsg = model.localDownloadMessages[recommendation.providerID], !localMsg.isEmpty {
                Text(localMsg)
                    .font(.caption2)
                    .foregroundStyle(localMsg.lowercased().contains("failed") ? .orange : .secondary)
                    .textSelection(.enabled)
            }

            HStack {
                Button(isSelected ? "Selected" : "Use") {
                    model.setASRProvider(recommendation.providerKind)
                }
                .disabled(isSelected)

                if isNativeCoreML {
                    Button(isRunning ? "Preparing..." : (coreMLCached ? "Re-verify ANE Model" : "Prepare ANE Model")) {
                        Task {
                            await model.downloadModel(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning)
                } else {
                    Button("Check") {
                        Task {
                            await model.checkModelUpdate(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning)

                    Button(isRunning ? "Downloading..." : modelButtonTitle(status: status)) {
                        Task {
                            await model.downloadModel(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning)

                    Button("Delete") {
                        Task {
                            await model.deleteModel(providerID: recommendation.providerID)
                        }
                    }
                    .disabled(isRunning || status?.installed != true)
                }
            }
            .font(.caption)
        }
        .padding(10)
        .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
    }

    @ViewBuilder
    private func speechModelCapabilityBadges(_ recommendation: SpeechModelRecommendation) -> some View {
        let badges: [(String, Color)] = {
            switch recommendation {
            case .lfm3Omni2B:
                var items: [(String, Color)] = [("Ears", .blue), ("Eyes Q8", .teal), ("Mouth 24kHz", .pink), ("ONNX", .green)]
                if model.isOmniModelLoadedInRAM && model.omniLoadedProviderID == "lfm3-omni-2b" {
                    items.append(("In RAM", .green))
                }
                return items
            case .lfm3Audio2B:
                var items: [(String, Color)] = [("Ears", .blue), ("Mouth 24kHz", .pink), ("ONNX", .green)]
                if model.isOmniModelLoadedInRAM && model.omniLoadedProviderID == "lfm3-audio-2b" {
                    items.append(("In RAM ~3.1 GB", .green))
                }
                return items
            case .parakeetCoreMLANE:
                var items: [(String, Color)] = [("Ears", .blue), ("CoreML ANE", .orange)]
                if model.isParakeetLoadedInRAM {
                    items.append(("In RAM", .orange))
                }
                return items
            case .parakeetTDTMLX, .whisperLargeV3TurboMLX6Bit, .qwen3ASR17BMLX4Bit:
                return [("Ears", .blue), ("MLX / Python", .secondary)]
            case .canaryQwen25B:
                return [("Ears", .blue), ("Python", .secondary)]
            }
        }()

        HStack(spacing: 5) {
            ForEach(badges, id: \.0) { title, tint in
                Text(title)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(tint.opacity(0.14)))
                    .foregroundStyle(tint)
            }
        }
    }

    @ViewBuilder
    private var providerRecoveryActions: some View {
        HStack {
            Button("Open Models") {
                selectedTab = .models
            }

            if selectedModelStatus?.installed != true {
                Button("Download Model") {
                    selectedTab = .models
                    Task {
                        await model.downloadSelectedModel()
                    }
                }
                .disabled(isModelActionRunning || selectedModelStatus == nil)
            } else {
                Text("The model is installed; resolve the runtime requirement before using this provider.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if model.selectedProviderRuntimeInstallAvailable {
                Button("Install Runtime") {
                    selectedTab = .models
                    Task {
                        await model.installSelectedProviderRuntime()
                    }
                }
                .disabled(isModelActionRunning)
            }
        }
    }

    @ViewBuilder
    private var hotkeySection: some View {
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
    private var mouseControlsSection: some View {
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
                        let resolvedDir = ScrawlBundleStore.resolvedCapturesDirectory(
                            configuredPath: model.preferences.nextGenVoice.scrawlCapturesDirectory
                        )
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
    private func hotMenuActionRow(_ direction: HotMenuDirection) -> some View {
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
    private var recordingCueSection: some View {
        SettingsRecordingCuesCard(model: model)
    }

    @ViewBuilder
    private var omniModelsSection: some View {
        let omniInstalled = model.isLfm3OmniInstalled
        let audioInstalled = model.isLfm3AudioOnlyInstalled
        let omniSelected = model.preferences.asrProvider == .lfm3Omni2B
        let audioSelected = model.preferences.asrProvider == .lfm3Audio2B
        let parakeetSelected = model.preferences.asrProvider == .parakeetCoreMLANE
        let accent = Color(themeColor: activePalette.accentGraphic)

        overviewCard("Multimodal Stack · Ears, Eyes, Mouth & ONNX", systemImage: "brain.head.profile") {
            VStack(alignment: .leading, spacing: 12) {
                // Summary comparing what is currently running vs LFM3-Omni-2B
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: omniInstalled ? "eye.fill" : (audioInstalled ? "ear.and.waveform" : "waveform.circle"))
                        .font(.title3)
                        .foregroundStyle(omniInstalled ? .green : (audioInstalled ? accent : .orange))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(activeMultimodalHeadline(omniInstalled: omniInstalled, audioInstalled: audioInstalled, parakeetSelected: parakeetSelected))
                            .font(.callout.weight(.semibold))
                        Text(activeMultimodalSummary(omniInstalled: omniInstalled, audioInstalled: audioInstalled, omniSelected: omniSelected, audioSelected: audioSelected))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button {
                        Task {
                            await model.refreshLoadedModelMemoryState()
                            await model.refreshOmniMemories()
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    .help("Refresh loaded model RAM status")
                }

                // Equal 5-pillar capability row: Ears, Eyes, Mouth, Memories, ONNX
                HStack(spacing: 8) {
                    omniCapabilityTile(
                        title: "Ears",
                        detail: model.preferences.asrProvider.isLfm3OmniFamily ? "LFM3 Audio" : (parakeetSelected ? "Parakeet ANE" : model.preferences.asrProvider.displayName),
                        icon: "ear",
                        active: audioInstalled || omniInstalled || CoreMLParakeetTranscriber.shared.isModelCached,
                        tint: .blue
                    )
                    omniCapabilityTile(
                        title: "Eyes",
                        detail: omniInstalled
                            ? (model.isOmniVisionLoadedInRAM ? "Vision Warm" : "Q8 Lazy")
                            : "Needs Omni-2B",
                        icon: "eye",
                        active: omniInstalled,
                        tint: .teal
                    )
                    omniCapabilityTile(
                        title: "Mouth",
                        detail: (audioInstalled || omniInstalled) ? "24 kHz ONNX" : "System TTS",
                        icon: "speaker.wave.2",
                        active: audioInstalled || omniInstalled,
                        tint: .pink
                    )
                    omniCapabilityTile(
                        title: "Memories",
                        detail: "\(model.omniMemories.count) saved",
                        icon: "tray.full",
                        active: true,
                        tint: .purple
                    )
                    omniCapabilityTile(
                        title: "ONNX",
                        detail: model.isOmniModelLoadedInRAM ? "Loaded (~3.1 GB)" : ((audioInstalled || omniInstalled) ? "Ready (Idle)" : "Not installed"),
                        icon: "cpu",
                        active: model.isOmniModelLoadedInRAM,
                        tint: .green
                    )
                }

                // Live Memory Residency bar with direct Unload controls
                VStack(alignment: .leading, spacing: 6) {
                    Text("LOADED IN RAM RIGHT NOW")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        memoryResidentPill(
                            name: "LFM3 ONNX",
                            loaded: model.isOmniModelLoadedInRAM,
                            detail: model.isOmniModelLoadedInRAM
                                ? (model.isOmniVisionLoadedInRAM ? "~3.3 GB (with Vision)" : "~3.1 GB")
                                : "0 MB (Idle)",
                            tint: .green
                        ) {
                            Task { await model.unloadLfm3AudioFromRAM() }
                        }

                        memoryResidentPill(
                            name: "Parakeet ANE",
                            loaded: model.isParakeetLoadedInRAM,
                            detail: model.isParakeetLoadedInRAM ? "~250 MB resident" : "0 MB (Unloaded)",
                            tint: .orange
                        ) {
                            Task { await model.unloadParakeetFromRAM() }
                        }

                        memoryResidentPill(
                            name: "Qwen MLX",
                            loaded: model.isMLXCleanupLoadedInRAM,
                            detail: model.isMLXCleanupLoadedInRAM ? "Loaded (GPU/Unified)" : "0 MB (Idle)",
                            tint: .indigo
                        ) {
                            Task { await model.unloadMLXCleanupFromRAM() }
                        }
                    }
                }
                .padding(9)
                .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

                // Direct comparison between LFM3-Audio-2B and LFM3-Omni-2B
                HStack(alignment: .top, spacing: 10) {
                    omniBundleComparisonCard(
                        recommendation: .lfm3Audio2B,
                        caps: [("Ears", true), ("Mouth 24kHz", true), ("ONNX", true), ("Eyes Vision", false)],
                        note: "audio_encoder + decoder_q4 (768-d) + depth/codec TTS (~2.5 GB disk)."
                    )
                    omniBundleComparisonCard(
                        recommendation: .lfm3Omni2B,
                        caps: [("Ears", true), ("Eyes Vision Q8", true), ("Mouth 24kHz", true), ("ONNX", true)],
                        note: "Adds lazy vision_encoder_q8 + 2048-d multimodal backbone (~2.9 GB disk)."
                    )
                }
            }
        }
    }

    private func activeMultimodalHeadline(omniInstalled: Bool, audioInstalled: Bool, parakeetSelected: Bool) -> String {
        if model.preferences.asrProvider == .lfm3Omni2B && omniInstalled {
            return "Active: LFM3-Omni-2B (Full Eyes + Ears + Mouth · ONNX)"
        }
        if model.preferences.asrProvider == .lfm3Audio2B && audioInstalled {
            return omniInstalled
                ? "Active: LFM3-Audio-2B (LFM3-Omni-2B also installed — switch anytime)"
                : "Active: LFM3-Audio-2B (Ears + Mouth · ONNX — no Eyes yet)"
        }
        if parakeetSelected {
            return audioInstalled || omniInstalled
                ? "Active Ears: Parakeet ANE · Tier-1 Brain/Mouth: \(omniInstalled ? "LFM3-Omni-2B" : "LFM3-Audio-2B")"
                : "Active: Parakeet TDT CoreML (Apple Neural Engine)"
        }
        return "Active: \(model.preferences.asrProvider.displayName)"
    }

    private func activeMultimodalSummary(omniInstalled: Bool, audioInstalled: Bool, omniSelected: Bool, audioSelected: Bool) -> String {
        if audioInstalled && !omniInstalled {
            return "What you're running right now (LFM3-Audio-2B, 2.5 GB) includes Ears, 24 kHz Mouth, SQLite Memories, and ONNX Q4 decoding—without vision_encoder_q8. Download LFM3-Omni-2B (~2.9 GB) to enable Eyes (screenshots & visual questions)."
        }
        if omniInstalled && !omniSelected {
            return "LFM3-Omni-2B is installed on disk with Eyes + Ears + 24 kHz Mouth. Click Use on LFM3-Omni-2B below to route dictation + Ask AI through one unified ONNX model."
        }
        if omniSelected && omniInstalled {
            return "One ONNX bundle handles Ears (16 kHz audio), lazy Eyes (vision_encoder_q8 only loads when an image is attached), SQLite FTS5 Memories, and 24 kHz neural Mouth."
        }
        if !audioInstalled && !omniInstalled {
            return "Download LFM3-Audio-2B or LFM3-Omni-2B to run the all-in-one Rust ONNX pipeline with zero Python."
        }
        return "Select LFM3-Audio-2B or LFM3-Omni-2B to run dictation, memories, routing, and 24 kHz TTS on a single ONNX stack."
    }

    private func omniCapabilityTile(title: String, detail: String, icon: String, active: Bool, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? tint : .secondary)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(active ? .primary : .secondary)
            }
            Text(detail)
                .font(.caption2)
                .foregroundStyle(active ? .secondary : .tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(active ? tint.opacity(0.11) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(active ? tint.opacity(0.32) : Color.secondary.opacity(0.16), lineWidth: 1)
        )
    }

    private func memoryResidentPill(
        name: String,
        loaded: Bool,
        detail: String,
        tint: Color,
        onUnload: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(loaded ? tint : Color.secondary.opacity(0.35))
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.caption2.weight(.semibold))
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 2)
            if loaded {
                Button("Unload") {
                    onUnload()
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(loaded ? tint.opacity(0.08) : Color.secondary.opacity(0.04))
        )
    }

    private func omniBundleComparisonCard(
        recommendation: SpeechModelRecommendation,
        caps: [(String, Bool)],
        note: String
    ) -> some View {
        let status = model.modelStatus(forProviderID: recommendation.providerID)
        let isInstalled = status?.installed == true
        let isSelected = model.preferences.asrProvider == recommendation.providerKind
        let isRunning = isModelActionRunning(providerID: recommendation.providerID)

        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(recommendation == .lfm3Omni2B ? "LFM3-Omni-2B" : "LFM3-Audio-2B")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text(isSelected ? "Active" : (isInstalled ? "Installed" : "Not Installed"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isSelected ? .green : (isInstalled ? .blue : .secondary))
            }

            HStack(spacing: 4) {
                ForEach(caps, id: \.0) { label, supported in
                    Text(label)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(supported ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.08))
                        )
                        .foregroundStyle(supported ? .primary : .tertiary)
                }
            }

            Text(note)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isRunning {
                Text(model.localDownloadMessages[recommendation.providerID] ?? "Downloading...")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if let localMsg = model.localDownloadMessages[recommendation.providerID], !localMsg.isEmpty {
                Text(localMsg)
                    .font(.caption2)
                    .foregroundStyle(localMsg.lowercased().contains("failed") || localMsg.lowercased().contains("http") ? .orange : .secondary)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                Button(isSelected ? "Selected" : "Use") {
                    model.setASRProvider(recommendation.providerKind)
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                .disabled(isSelected)

                Button(isRunning ? "Downloading..." : (isInstalled ? "Redownload" : "Download")) {
                    Task { await model.downloadModel(providerID: recommendation.providerID) }
                }
                .buttonStyle(isInstalled ? AnyButtonStyle(OmniSecondaryButtonStyle(size: .small)) : AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small)))
                .disabled(isRunning)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
    }

    @ViewBuilder
    private var serviceModeSection: some View {
        SettingsServiceModeCard(model: model)
    }

    private var modelSection: some View {
        overviewCard("Speech Recognition Models", systemImage: "waveform") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Picker("Active ASR Provider", selection: providerBinding) {
                        ForEach(providerOrder, id: \.self) { provider in
                            Text(model.label(for: provider)).tag(provider)
                        }
                    }
                    OmniHelpPopoverButton(
                        title: "Speech Recognition (ASR) Models",
                        shortTip: "Converts your microphone audio to text on-device",
                        detail: "Speech models transcribe your voice locally on your Mac. Parakeet TDT CoreML runs directly on the Apple Neural Engine (~66 MB RAM, zero Python required) and is the fastest daily driver.",
                        bullets: [
                            "Green \"Selected (ANE)\" or \"Installed\" means the model is ready right now.",
                            "You only need one Speech model installed — switch anytime if you want multilingual Whisper/Qwen3."
                        ]
                    )
                }

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(SpeechModelRecommendation.allCases) { recommendation in
                        speechModelCard(recommendation)
                    }
                }

                // Active model inspection details — truthful for both CoreML ANE and managed HuggingFace models
                if model.preferences.asrProvider == .parakeetCoreMLANE {
                    let coreMLReady = CoreMLParakeetTranscriber().isModelCached
                    Divider().opacity(0.35)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Active Model Details (Apple Neural Engine)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            OmniStatusPill(
                                title: coreMLReady ? "Installed & Ready" : "Auto-Downloads on First Use",
                                tint: coreMLReady ? .green : .orange,
                                systemImage: coreMLReady ? "checkmark.circle.fill" : "arrow.down.circle",
                                theme: model.activeTheme
                            )
                        }
                        LabeledContent("Runtime", value: "In-Process Apple Neural Engine (Zero Python)")
                        LabeledContent("Repository", value: "FluidInference/parakeet-tdt-0.6b-v3-coreml")
                        LabeledContent("Cache Location", value: CoreMLParakeetTranscriber.cacheDirectoryPath)
                        LabeledContent("Installed", value: coreMLReady ? "Yes (Verified on-device)" : "Not cached yet")

                        HStack {
                            Button(isModelActionRunning(providerID: ASRProviderKind.parakeetCoreMLANE.rawValue) ? "Verifying…" : (coreMLReady ? "Re-verify ANE Model" : "Download ANE Model")) {
                                Task {
                                    await model.downloadModel(providerID: ASRProviderKind.parakeetCoreMLANE.rawValue)
                                }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isModelActionRunning(providerID: ASRProviderKind.parakeetCoreMLANE.rawValue))
                        }
                    }
                } else if model.preferences.asrProvider == .appleSpeech {
                    Divider().opacity(0.35)
                    LabeledContent("Runtime", value: "Built-in macOS SpeechAnalyzer (On-Device)")
                    LabeledContent("Installed", value: "Yes (System Built-In)")
                } else {
                    if let info = model.providerInfo(for: model.preferences.asrProvider) {
                        LabeledContent("Runtime", value: info.available ? "Available" : (info.reason ?? "Unavailable"))
                    }

                    if let modelStatus = selectedModelStatus {
                        Divider().opacity(0.35)
                        LabeledContent("Hugging Face", value: modelStatus.repoID)
                        LabeledContent("Local Path", value: modelStatus.localPath)
                        LabeledContent("Installed", value: modelStatus.installed ? "Yes" : "No")
                        LabeledContent("Revision", value: modelStatus.installedRevision?.prefix(12).description ?? "Not installed")
                        LabeledContent("Update", value: modelUpdateText(forProviderID: model.preferences.asrProvider.rawValue))

                        HStack {
                            Button("Check Update") {
                                Task { await model.checkSelectedModelUpdate() }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isModelActionRunning)

                            Button(modelDownloadButtonTitle) {
                                Task { await model.downloadSelectedModel() }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isModelActionRunning)
                        }

                        if let message = selectedModelMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        if model.selectedProviderIssue != nil {
                            providerRecoveryActions
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var cleanupModelsSection: some View {
        overviewCard("Smart AI Cleanup & Translation Models (Apple Silicon MLX)", systemImage: "sparkles") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Optional on-device language models that power local AI tone cleanup and zero-config Live Translation with zero API keys.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    OmniHelpPopoverButton(
                        title: "Apple Silicon MLX Language Models",
                        shortTip: "Powers private on-device AI cleanup & Live Translation",
                        detail: "These local Qwen3 models run directly on Apple Silicon unified memory via MLX-Swift. Installing Qwen3 1.7B (~968 MB) unlocks both instant on-device Live Translation and offline Smart AI Cleanup.",
                        bullets: [
                            "Not required if you use Pure mode or an AI Agent (Claude, Codex, Gemini) in Settings → AI.",
                            "Qwen3 1.7B is fastest (~100 ms); Qwen3 4B gives richer rewrites for Professional/Expanded styles."
                        ]
                    )
                }

                ForEach(CleanupModelRecommendation.allCases) { option in
                    let status = model.modelStatus(forProviderID: option.providerID)
                    let isInstalled = model.installedMLXModelIDs.contains(option.providerID) || status?.installed == true
                    let isSelected = model.preferences.llmCleanupLocalModelID == option.providerID
                    let isRunning = isModelActionRunning(providerID: option.providerID)
                    let rightStatusText = isInstalled
                        ? (isSelected ? "Selected · Installed" : "Installed")
                        : (isSelected ? "Selected · Not Installed" : "Not Installed")
                    let rightStatusColor: Color = isInstalled ? .green : (isSelected ? .orange : .secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(status?.label ?? option.displayName)
                                        .font(.callout.weight(.semibold))
                                    OmniStatusPill(
                                        title: status?.size ?? option.badge,
                                        tint: Color(themeColor: model.activeTheme.accentColor),
                                        theme: model.activeTheme
                                    )
                                    OmniHelpPopoverButton(
                                        title: status?.label ?? option.displayName,
                                        shortTip: "Details for \(option.displayName)",
                                        detail: option.detail,
                                        bullets: [
                                            "Runs 100% locally via Apple Silicon MLX (no cloud uploads).",
                                            "Powers both Smart AI Cleanup (Local MLX) and zero-config Live Translation."
                                        ]
                                    )
                                }
                                Text(option.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(rightStatusText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(rightStatusColor)
                        }

                        if isRunning {
                            HStack(spacing: 8) {
                                if let progress = model.localDownloadProgress[option.providerID], progress > 0.03, progress < 1.0 {
                                    ProgressView(value: progress)
                                        .progressViewStyle(.linear)
                                } else {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                                Text(model.localDownloadMessages[option.providerID] ?? "Downloading...")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        } else if let msg = model.localDownloadMessages[option.providerID] ?? status?.downloadMessage, !msg.isEmpty {
                            Text(msg)
                                .font(.caption2)
                                .foregroundStyle(msg.lowercased().contains("failed") ? .orange : .secondary)
                                .textSelection(.enabled)
                        }

                        HStack(spacing: 8) {
                            Button(isSelected ? "Selected" : "Use Preset") {
                                model.setLLMCleanupLocalModelID(option.providerID)
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isSelected)

                            Button("Check Update") {
                                Task { await model.checkModelUpdate(providerID: option.providerID) }
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .disabled(isRunning)

                            Button(isRunning ? "Downloading..." : (isInstalled ? "Redownload" : "Download")) {
                                Task { await model.downloadModel(providerID: option.providerID) }
                            }
                            .buttonStyle(isInstalled ? AnyButtonStyle(OmniSecondaryButtonStyle(size: .small)) : AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small)))
                            .disabled(isRunning)

                            if isInstalled {
                                Button("Delete", role: .destructive) {
                                    Task { await model.deleteModel(providerID: option.providerID) }
                                }
                                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                                .disabled(isRunning)
                            }
                        }
                    }
                    .padding(10)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                }
            }
        }
    }

    @ViewBuilder
    private var diarizationModelSection: some View {
        let diarInstalled = selectedDiarizationModelStatus?.installed == true
        overviewCard("Conversation Diarization", systemImage: "person.2.wave.2") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Toggle("Speaker Diarization", isOn: conversationDiarizationEnabledBinding)
                    OmniHelpPopoverButton(
                        title: "Speaker Diarization",
                        shortTip: "Separates who said what during meetings & calls",
                        detail: "Speaker Diarization analyzes meeting audio locally to label turns as Speaker 1, Speaker 2, etc. Combined with Local Speaker Voiceprint Memory, OmniCadence can automatically recognize returning teammates.",
                        bullets: [
                            "FP16 uses less RAM and runs faster on Apple Silicon.",
                            "FP32 offers maximum accuracy for noisy multi-speaker rooms."
                        ]
                    )
                    Spacer()
                    Text(!model.conversationDiarizationEnabled ? "Disabled" : (diarInstalled ? "Installed" : "Not Installed"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(!model.conversationDiarizationEnabled ? Color.secondary : (diarInstalled ? Color.green : Color.orange))
                }

                Picker("Precision", selection: conversationDiarizationPrecisionBinding) {
                    ForEach(DiarizationPrecision.allCases, id: \.self) { precision in
                        Text("\(precision.displayName) - \(precision.detail)").tag(precision)
                    }
                }
                .disabled(!model.conversationDiarizationEnabled)

                LabeledContent("Session Provider", value: conversationDiarizationRuntimeText)

                if let info = selectedDiarizationProviderInfo {
                    LabeledContent("Runtime", value: info.available ? "Available" : (info.reason ?? "Unavailable"))
                }

                if let modelStatus = selectedDiarizationModelStatus {
                    LabeledContent("Hugging Face", value: modelStatus.repoID)
                    LabeledContent("Local Path", value: modelStatus.localPath)
                    LabeledContent("Installed", value: modelStatus.installed ? "Yes" : "No")
                    LabeledContent("Revision", value: modelStatus.installedRevision?.prefix(12).description ?? "Not installed")
                    LabeledContent("Update", value: modelUpdateText(forProviderID: model.conversationDiarizationPrecision.providerID))
                } else {
                    Text("On-device MLX Sortformer speaker diarization model — click Download below to install for local multi-speaker labeling.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if isDiarizationModelActionRunning {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(selectedDiarizationModelMessage ?? "Downloading diarization model…")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                } else if let message = selectedDiarizationModelMessage, !message.isEmpty {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                HStack(spacing: 8) {
                    Button("Check Update") {
                        Task { await model.checkSelectedDiarizationModelUpdate() }
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    .disabled(isDiarizationModelActionRunning)

                    Button(isDiarizationModelActionRunning ? "Downloading…" : (diarInstalled ? "Redownload" : "Download")) {
                        Task {
                            model.setConversationDiarizationEnabled(true)
                            await model.downloadSelectedDiarizationModel()
                        }
                    }
                    .buttonStyle(diarInstalled
                        ? AnyButtonStyle(OmniSecondaryButtonStyle(size: .small))
                        : AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .small)))
                    .disabled(isDiarizationModelActionRunning)

                    if diarInstalled {
                        Button("Delete", role: .destructive) {
                            Task { await model.deleteModel(providerID: model.conversationDiarizationPrecision.providerID) }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                        .disabled(isDiarizationModelActionRunning)
                    }
                }

                if let issue = model.selectedDiarizationProviderIssue {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(issue.title)
                            .font(.callout.weight(.semibold))
                        Text(issue.detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .padding(10)
                    .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)
                }
            }
        }
    }

    @ViewBuilder
    private var customModelSection: some View {
        let hasOverride = !model.preferences.customSpeechModelPath.isEmpty || !model.preferences.customTranslationModelPath.isEmpty
        overviewCard("External Local Models", systemImage: "folder") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Advanced: point OmniCadence to manually downloaded model directories.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    OmniHelpPopoverButton(
                        title: "External Local Model Folders",
                        shortTip: "Optional manual folder overrides for power users",
                        detail: "Leave these blank for normal use — OmniCadence manages its own model downloads automatically. Only set a custom folder if you want to test an external MLX/CoreML model checkpoint stored elsewhere on disk."
                    )
                    Spacer()
                    Text(hasOverride ? "Override Active" : "Managed Defaults")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(hasOverride ? Color.cyan : Color.secondary)
                }

                TextField("Custom Speech Model", text: customSpeechModelPathBinding)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Choose Speech Model") {
                        chooseDirectory(title: "Choose Speech Model Folder", onSelect: model.setCustomSpeechModelPath)
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    Button("Clear Speech Model") {
                        model.setCustomSpeechModelPath("")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }

                TextField("Custom Translation Model Folder", text: customTranslationModelPathBinding)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Choose Local Translation Folder") {
                        chooseDirectory(title: "Choose Translation Model Folder", onSelect: model.setCustomTranslationModelPath)
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    Button("Clear Translation Model") {
                        model.setCustomTranslationModelPath("")
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }
            }
        }
    }

    private func speechModelHelpDetail(for recommendation: SpeechModelRecommendation) -> String {
        switch recommendation {
        case .parakeetCoreMLANE:
            return "Runs NVIDIA Parakeet TDT v3 natively on the Apple Neural Engine via CoreML. Zero Python required, ~66 MB active RAM, sub-100 ms dictation."
        case .lfm3Omni2B:
            return "LiquidAI LFM3-Omni-2B via Rust ONNX Runtime. Adds lazy-loaded Vision (screenshots & images) on top of 16 kHz Ears, SQLite Memories, and 24 kHz Mouth (~2.9 GB)."
        case .lfm3Audio2B:
            return "LiquidAI LFM3-Audio-2B via Rust ONNX Runtime. Handles ASR, grammar & spelling cleanup, live translation, and optional 24 kHz spoken replies in one local model."
        case .parakeetTDTMLX:
            return "Apple Silicon MLX port of Parakeet TDT. Great accuracy and speed if you prefer the Python/MLX stack."
        case .whisperLargeV3TurboMLX6Bit:
            return "OpenAI Whisper Large v3 Turbo quantized for MLX. Best choice when dictating in non-English or mixed languages across 99 languages."
        case .qwen3ASR17BMLX4Bit:
            return "Qwen3-ASR 1.7B 4-bit via MLX. Strong multilingual & dialect transcription accuracy on Apple Silicon."
        case .canaryQwen25B:
            return "NVIDIA NeMo Canary-Qwen 2.5B English accuracy model. Heavier RAM footprint and requires the Canary runtime."
        }
    }

    private func speechModelHelpBullets(for recommendation: SpeechModelRecommendation) -> [String] {
        switch recommendation {
        case .parakeetCoreMLANE:
            return ["Recommended default for almost everyone.", "Auto-caches in Application Support/FluidAudio."]
        case .lfm3Omni2B:
            return ["Eyes + Ears + Mouth + SQLite Memories (~2.9 GB).", "Lazy-loads vision encoder only when screenshots/images are sent."]
        case .lfm3Audio2B:
            return ["100% Rust ONNX Runtime (zero Python).", "Combines ASR, cleanup, live translation, and Smart Complexity Router."]
        case .whisperLargeV3TurboMLX6Bit, .qwen3ASR17BMLX4Bit:
            return ["Great for 99-language / non-English dictation.", "Requires downloading weights in Models."]
        default:
            return ["Click Download to install locally, then click Use to switch."]
        }
    }

    @ViewBuilder
    private var translationSection: some View {
        let readiness = model.translationReadinessStatus
        Section("Live Translation") {
            // Clear Engine Readiness Banner (Red warning + direct Download Model button when missing; Green ready badge when available)
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: readiness.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .font(.title3)
                    .foregroundStyle(readiness.isReady ? .green : .red)

                VStack(alignment: .leading, spacing: 2) {
                    Text(readiness.isReady ? "Translation Ready · \(readiness.engineLabel)" : "Live Translation Engine Not Installed")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(readiness.isReady ? Color.primary : Color.red)
                    Text(readiness.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                if !readiness.isReady {
                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            selectedTab = .models
                        }
                    } label: {
                        Label("Download Model…", systemImage: "arrow.down.circle.fill")
                    }
                    .buttonStyle(OmniProminentButtonStyle(tint: .red, size: .small))
                } else {
                    HStack(spacing: 6) {
                        OmniStatusPill(
                            title: "\(readiness.languageCount) Languages Ready",
                            tint: .green,
                            systemImage: "globe",
                            theme: model.activeTheme
                        )
                        OmniHelpPopoverButton(
                            title: "All \(readiness.languageCount) Ready Languages",
                            shortTip: "See every language supported by \(readiness.engineLabel)",
                            detail: "\(readiness.engineLabel) supports all \(readiness.languageCount) languages in the Translate To picker — plus you can speak any language name inline (e.g. “in Spanish, …” or “translate to Korean, …”).",
                            bullets: [
                                model.translationTargetLanguageOptions.map { "\($0.name) (\($0.code))" }.joined(separator: ", ")
                            ]
                        )
                    }
                }
            }
            .padding(12)
            .background(
                (readiness.isReady ? Color.green : Color.red).opacity(readiness.isReady ? 0.10 : 0.14),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke((readiness.isReady ? Color.green : Color.red).opacity(0.45), lineWidth: 1)
            }

            Toggle("Translate dictated speech", isOn: liveTranslationEnabledBinding)

            Text("When enabled, every dictation is automatically translated into the target language below. You can also leave this Off and say \u{201C}in Spanish, …\u{201D} or \u{201C}translate to Japanese, …\u{201D} inline anytime.")
                .font(.caption)
                .foregroundStyle(.secondary)

            // Quick 1-click language chip bar matching the floating Crystal Quick Bar
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Quick Target Language (click to toggle on/off)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    OmniHelpPopoverButton(
                        title: "Available Languages",
                        shortTip: "Click a flag to turn Live Translation on for that language",
                        detail: "With Apple Silicon MLX Qwen3 or any configured AI Engine, all \(max(model.translationTargetLanguageOptions.count, 8))+ languages in the \"Translate To\" dropdown are available immediately — clicking a flag chip activates that language right away, and clicking it again turns Live Translation off."
                    )
                }

                HStack(spacing: 6) {
                    ForEach(["es", "fr", "ja", "de", "zh", "it", "pt", "ko"], id: \.self) { code in
                        let info = InlineTranslationParser.languageInfo(forCode: code)
                        let selected = model.preferences.liveTranslationEnabled
                            && model.preferences.translationTargetLanguage.lowercased() == code
                        Button {
                            model.selectQuickTranslationLanguage(selected ? nil : code)
                        } label: {
                            Text(info.map { "\($0.flag) \($0.code.uppercased())" } ?? code.uppercased())
                                .font(.caption.weight(selected ? .bold : .medium))
                        }
                        .buttonStyle(selected
                            ? AnyButtonStyle(OmniProminentButtonStyle(tint: Color(themeColor: activePalette.accentGraphic), size: .mini))
                            : AnyButtonStyle(OmniSecondaryButtonStyle(size: .mini)))
                    }
                }
            }

            Picker("Translate To", selection: translationTargetLanguageBinding) {
                ForEach(model.translationTargetLanguageOptions) { language in
                    Text(model.translationLanguageLabel(for: language.code, in: model.translationTargetLanguageOptions))
                        .tag(language.code)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Quick Bar Languages")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    ForEach(0..<OmniVoicePreferences.translationQuickTargetLanguageSlotCount, id: \.self) { slot in
                        GridRow {
                            Text("\(slot + 1)")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 16, alignment: .leading)

                            Picker("Quick Language \(slot + 1)", selection: translationQuickTargetLanguageBinding(slot: slot)) {
                                Text("Not used").tag("")
                                ForEach(model.translationTargetLanguageOptions) { language in
                                    Text(model.translationLanguageLabel(for: language.code, in: model.translationTargetLanguageOptions))
                                        .tag(language.code)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 260)
                        }
                    }
                }

                Text("Open the Crystal Quick Bar with your Hot Menu shortcut to switch languages in one click.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

            DisclosureGroup("TranslateGemma & Hugging Face (Advanced)") {
                VStack(alignment: .leading, spacing: 10) {
                    if TranslationProviderKind.userSelectableCases.count > 1 {
                        Picker("Provider", selection: translationProviderBinding) {
                            ForEach(TranslationProviderKind.userSelectableCases) { provider in
                                Text(provider.displayName).tag(provider)
                            }
                        }
                    } else {
                        LabeledContent("Provider", value: TranslationProviderKind.translateGemmaMLX.displayName)
                    }

                    if let info = selectedTranslationProviderInfo {
                        LabeledContent("Runtime", value: info.available ? "Available" : (info.reason ?? "Unavailable"))
                    }

                    Picker("Model", selection: translationModelProviderIDBinding) {
                        ForEach(TranslationModelRecommendation.allCases) { recommendation in
                            Text(model.modelStatus(forProviderID: recommendation.providerID)?.label ?? recommendation.displayName)
                                .tag(recommendation.providerID)
                        }
                    }

                    if let translationModelStatus = selectedTranslationModelStatus {
                        LabeledContent("Repository", value: translationModelStatus.repoID)
                        LabeledContent("Installed", value: translationModelStatus.installed ? "Yes" : "No")
                        LabeledContent("Update", value: modelUpdateText(forProviderID: model.selectedTranslationModelProviderID()))

                        if let message = selectedTranslationModelMessage {
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }

                        HStack {
                            Button("Open Agreement") { model.openSelectedTranslationModelAgreement() }
                            Button("HF Tokens") { model.openHuggingFaceTokenSettings() }
                            Button("Check Update") { Task { await model.checkSelectedTranslationModelUpdate() } }
                            Button(translationModelDownloadButtonTitle) {
                                Task { await model.downloadSelectedTranslationModel() }
                            }
                            .disabled(isTranslationModelActionRunning)
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("Hugging Face Access Token")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                model.openHuggingFaceTokenSettings()
                            } label: {
                                Label("Open Hugging Face API Console", systemImage: "arrow.up.right.square")
                            }
                            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                            .help("Opens https://huggingface.co/settings/tokens in your browser to create or copy an API token")
                        }

                        Text("Sign in to Hugging Face, create a Read token in the API Console, and paste it below. Gated models like TranslateGemma also require accepting the model agreement once.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        SecureField("hf_… (Hugging Face Token)", text: $model.huggingFaceTokenDraft)
                            .textFieldStyle(.roundedBorder)

                        HStack {
                            Button("Load Saved Token") { model.loadHuggingFaceTokenFromKeychain() }
                            Button("Save Token") { model.saveHuggingFaceTokenToKeychain() }
                            Button("Validate Access") { Task { await model.validateHuggingFaceAccess() } }
                            Button("Clear") { model.clearHuggingFaceToken() }
                        }
                        .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                    }

                    if let status = model.huggingFaceAuthStatus {
                        LabeledContent("Hugging Face", value: statusSummary(status))
                        Text(status.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker("Spoken Language", selection: translationSourceLanguageBinding) {
                        ForEach(model.translationSourceLanguageOptions) { language in
                            Text(model.translationLanguageLabel(for: language.code, in: model.translationSourceLanguageOptions))
                                .tag(language.code)
                        }
                    }
                    .disabled(model.translationCapabilities?.sourceLanguageLocked ?? true)

                    LabeledContent("Override Folder", value: model.preferences.customTranslationModelPath.isEmpty ? "Using managed download" : model.preferences.customTranslationModelPath)
                    HStack {
                        Button("Choose Local Folder") {
                            chooseDirectory(title: "Choose Translation Model Folder", onSelect: model.setCustomTranslationModelPath)
                        }
                        Button("Clear Override") {
                            model.setCustomTranslationModelPath("")
                        }
                    }
                    .buttonStyle(OmniSecondaryButtonStyle(size: .small))
                }
                .padding(.top, 6)
            }

            HStack(spacing: 8) {
                Button("Test Translation") {
                    Task { await model.runTranslationTest() }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                Button("Validate Languages") {
                    Task { await model.runTranslationLanguageValidation() }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                Button("Refresh Providers") {
                    Task { await model.refreshProviderAndModelStatus() }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }

            if !model.translationTestResult.isEmpty {
                Text(model.translationTestResult)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder
    private var integrationsSection: some View {
        let activeCategory = model.preferences.defaultAIRoute.category
        let perTask = model.preferences.nextGenVoice.perTaskAIRoutingEnabled
        let registry = AgentRegistry(custom: model.preferences.customAgents)
        let discoveredIDs = Set(model.discoveredAgents.map(\.id))

        Section("Default AI Engine") {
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
        Section("Command Mode (Built-in Native Computer-Use)") {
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

        Section("Ember Integration") {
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

        Section("Voice Patterns") {
            Text("Bind a spoken keyword to a provider. Say \u{201C}ask <keyword> …\u{201D} to route your question to its provider; the answer appears in a bubble you can insert at the cursor.")
                .font(.caption)
                .foregroundStyle(.secondary)

            ForEach(model.preferences.askKeywordBindings) { binding in
                KeywordBindingRow(
                    binding: binding,
                    options: providerOptions,
                    onChange: { model.updateKeywordBinding($0) },
                    onRemove: { model.removeKeywordBinding(id: binding.id) }
                )
            }

            Button {
                model.addKeywordBinding(AskKeywordBinding(
                    id: UUID().uuidString,
                    keyword: "",
                    target: providerOptions.first?.target ?? AskTarget(kind: .agent, id: "claude")))
            } label: {
                Label("Add keyword", systemImage: "plus.circle")
            }
            .buttonStyle(OmniSecondaryButtonStyle(size: .small))
        }

        Section("Smart Dictation & Voice Snippets") {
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

        Section("Integration Files") {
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
    private func perTaskRoutePicker(
        label: String,
        route: UnifiedAIRoute?,
        onChange: @escaping (UnifiedAIRoute?) -> Void
    ) -> some View {
        let registry = AgentRegistry(custom: model.preferences.customAgents)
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
    private var apiAndOAuthConfigurationsSections: some View {
        Section("API Configurations") {
            apiConfigurationsBody
        }
        Section("OAuth Configurations") {
            oauthConfigurationsBody
        }
    }

    @ViewBuilder
    private var apiConfigurationsBody: some View {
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
    private var oauthConfigurationsBody: some View {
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
    private var agentConfigurationsSection: some View {
        Section("Agent Configurations") {
            agentConfigurationsBody
        }
    }

    @ViewBuilder
    private var agentConfigurationsBody: some View {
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

    private var providerOptions: [ProviderOption] {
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

    private var visibleTextLLMProviders: [TextLLMProviderKind] {
        TextLLMProviderKind.allCases.filter { provider in
            model.preferences.textLLMConfiguration(for: provider).isVisibleInSettings
        }
    }

    private var addableTextLLMProviders: [TextLLMProviderKind] {
        TextLLMProviderKind.allCases.filter { provider in
            !visibleTextLLMProviders.contains(provider)
        }
    }

    private func addProviderLabel(for provider: TextLLMProviderKind) -> String {
        provider == TextLLMProviderKind.custom ? "Custom OpenAI-Compatible API" : provider.displayName
    }

    @ViewBuilder
    private func textLLMProviderCard(_ provider: TextLLMProviderKind) -> some View {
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
    private func textLLMHeadersEditor(_ provider: TextLLMProviderKind) -> some View {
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

    private func openProjectResource(_ relativePath: String) {
        if let url = projectResourceURL(relativePath) {
            NSWorkspace.shared.open(url)
        } else {
            NSSound.beep()
        }
    }

    private func projectResourceURL(_ relativePath: String) -> URL? {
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

    @ViewBuilder
    private var dictionarySection: some View {
        overviewCard("Personal Dictionary", systemImage: "book.closed") {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topLeading) {
                    TextEditor(text: dictionaryTermsBinding)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 130)
                        .padding(6)
                        .themeSurface(model.activeTheme, cornerRadius: 8, strong: false)

                    if model.preferences.dictionaryTerms.isEmpty {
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

                Toggle("Automatically learn my corrections", isOn: autoLearnBinding)

                let learned = model.preferences.dictionaryEntries.filter { $0.source == .learned }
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
                            Toggle("", isOn: learnedEnabledBinding(entry)).labelsHidden()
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
    }

    private var autoLearnBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.autoLearnCorrectionsEnabled },
            set: { model.setAutoLearnEnabled($0) }
        )
    }

    private func learnedEnabledBinding(_ entry: DictionaryEntry) -> Binding<Bool> {
        Binding(
            get: { entry.enabled },
            set: {
                var updated = entry
                updated.enabled = $0
                model.updateDictionaryEntry(updated)
            }
        )
    }

    @ViewBuilder
    private var quickReferenceSection: some View {
        Section {
            OmniVoiceHelpGuide(
                theme: model.activeTheme,
                onSelect: { capability in
                    selectedCapability = capability
                }
            )
        } header: {
            HStack {
                Text("Help & Guides")
                Spacer()
                Button {
                    navigateToTourStep(.dictationStylesAndRules)
                } label: {
                    Label("Take a Tour", systemImage: "map.fill")
                }
                .buttonStyle(OmniProminentButtonStyle(
                    tint: Color(themeColor: activePalette.accentGraphic),
                    size: .small
                ))
            }
        }
    }

    @ViewBuilder
    private var testSection: some View {
        overviewCard("Test", systemImage: "checkmark.seal") {
            HStack {
                Button("Run Cleanup Test") {
                    Task {
                        await model.runCleanupTest()
                    }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                Button("Run Translation Test") {
                    Task {
                        await model.runTranslationTest()
                    }
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))

                Button("Show Caption") {
                    showTestCaption()
                }
                .buttonStyle(OmniSecondaryButtonStyle(size: .small))
            }

            Text(model.lastTestResult)
                .font(.callout)
                .textSelection(.enabled)
                .lineLimit(3)
        }
    }

    private var providerBinding: Binding<ASRProviderKind> {
        Binding(
            get: { model.preferences.asrProvider.normalizedForUserSelection },
            set: { model.setASRProvider($0) }
        )
    }

    private var styleBinding: Binding<StyleProfile> {
        Binding(
            get: { model.preferences.style },
            set: { model.setStyle($0) }
        )
    }

    private var llmCleanupEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.llmCleanupEnabled },
            set: { model.setLLMCleanupEnabled($0) }
        )
    }

    private var llmCleanupBackendBinding: Binding<CleanupLLMBackend> {
        Binding(
            get: { model.preferences.llmCleanupBackend },
            set: { model.setLLMCleanupBackend($0) }
        )
    }

    private var llmCleanupLocalModelBinding: Binding<String> {
        Binding(
            get: { model.preferences.llmCleanupLocalModelID },
            set: { model.setLLMCleanupLocalModelID($0) }
        )
    }

    private var llmCleanupProviderBinding: Binding<TextLLMProviderKind?> {
        Binding(
            get: { model.preferences.llmCleanupProvider },
            set: { model.setLLMCleanupProvider($0) }
        )
    }

    private var microphoneBinding: Binding<String?> {
        Binding(
            get: { model.preferences.microphoneID },
            set: { model.setMicrophoneID($0) }
        )
    }

    private var dictionaryTermsBinding: Binding<String> {
        Binding(
            get: { model.preferences.dictionaryTerms.joined(separator: "\n") },
            set: { model.setDictionaryTermsText($0) }
        )
    }

    private var muteBackgroundAudioWhileDictatingBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.muteBackgroundAudioWhileDictating },
            set: { model.setMuteBackgroundAudioWhileDictating($0) }
        )
    }

    private var mousePushToTalkEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.mousePushToTalkEnabled },
            set: { model.setMousePushToTalkEnabled($0) }
        )
    }

    private var transcriptCacheMouseEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.transcriptCacheMouseEnabled },
            set: { model.setTranscriptCacheMouseEnabled($0) }
        )
    }

    @ViewBuilder
    private var nextGenVoiceIntelligenceSection: some View {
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

    private func hotMenuActionBinding(for direction: HotMenuDirection, slot: Int) -> Binding<HotMenuAction> {
        Binding(
            get: {
                let actions = model.preferences.hotMenuActions(for: direction)
                guard actions.indices.contains(slot) else {
                    return .none
                }
                return actions[slot]
            },
            set: { model.setHotMenuAction($0, for: direction, slot: slot) }
        )
    }

    private var customSpeechModelPathBinding: Binding<String> {
        Binding(
            get: { model.preferences.customSpeechModelPath },
            set: { model.setCustomSpeechModelPath($0) }
        )
    }

    private var customTranslationModelPathBinding: Binding<String> {
        Binding(
            get: { model.preferences.customTranslationModelPath },
            set: { model.setCustomTranslationModelPath($0) }
        )
    }

    private var conversationDiarizationEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.conversationDiarizationEnabled },
            set: { model.setConversationDiarizationEnabled($0) }
        )
    }

    private var conversationDiarizationPrecisionBinding: Binding<DiarizationPrecision> {
        Binding(
            get: { model.conversationDiarizationPrecision },
            set: { model.setConversationDiarizationPrecision($0) }
        )
    }

    private var automaticallyArchiveConversationsBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.automaticallyArchiveConversations },
            set: { model.setAutomaticallyArchiveConversations($0) }
        )
    }

    private var liveTranslationEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.liveTranslationEnabled },
            set: { model.setLiveTranslationEnabled($0) }
        )
    }

    private var liveDraftInsertionEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.liveDraftInsertionEnabled },
            set: { model.setLiveDraftInsertionEnabled($0) }
        )
    }

    private var translationProviderBinding: Binding<TranslationProviderKind> {
        Binding(
            get: { model.preferences.translationProvider.normalizedForUserSelection },
            set: { model.setTranslationProvider($0) }
        )
    }

    private var translationModelProviderIDBinding: Binding<String> {
        Binding(
            get: { model.selectedTranslationModelProviderID() },
            set: { model.setTranslationModelProviderID($0) }
        )
    }

    private var translationSourceLanguageBinding: Binding<String> {
        Binding(
            get: { model.preferences.translationSourceLanguage },
            set: { model.setTranslationSourceLanguage($0) }
        )
    }

    private var translationTargetLanguageBinding: Binding<String> {
        Binding(
            get: { model.preferences.translationTargetLanguage },
            set: { model.setTranslationTargetLanguage($0) }
        )
    }

    private func translationQuickTargetLanguageBinding(slot: Int) -> Binding<String> {
        Binding(
            get: {
                let languages = model.preferences.translationQuickTargetLanguages
                if languages.indices.contains(slot) {
                    return languages[slot]
                }
                let defaults = OmniVoicePreferences.defaultTranslationQuickTargetLanguages
                if defaults.indices.contains(slot) {
                    return defaults[slot]
                }
                return ""
            },
            set: { model.setTranslationQuickTargetLanguage($0, slot: slot) }
        )
    }

    private func textLLMCustomNameBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).customName },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.customName = newValue }
            }
        )
    }

    private func textLLMBaseURLBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).baseURL },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.baseURL = newValue }
            }
        )
    }

    private func textLLMModelBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).model },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.model = newValue }
            }
        )
    }

    private func textLLMAPIKeyBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).apiKey },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.apiKey = newValue }
            }
        )
    }

    private func textLLMOAuthClientIDBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).oauthClientID },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.oauthClientID = newValue }
            }
        )
    }

    private func textLLMOAuthAccessTokenBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).oauthAccessToken },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.oauthAccessToken = newValue }
            }
        )
    }

    private func textLLMHeaderEnabledBinding(_ provider: TextLLMProviderKind, headerID: UUID) -> Binding<Bool> {
        Binding(
            get: {
                model.preferences.textLLMConfiguration(for: provider)
                    .headers
                    .first { $0.id == headerID }?
                    .enabled ?? true
            },
            set: { newValue in
                updateTextLLMHeader(provider, headerID: headerID) { $0.enabled = newValue }
            }
        )
    }

    private func textLLMHeaderNameBinding(_ provider: TextLLMProviderKind, headerID: UUID) -> Binding<String> {
        Binding(
            get: {
                model.preferences.textLLMConfiguration(for: provider)
                    .headers
                    .first { $0.id == headerID }?
                    .name ?? ""
            },
            set: { newValue in
                updateTextLLMHeader(provider, headerID: headerID) { $0.name = newValue }
            }
        )
    }

    private func textLLMHeaderValueBinding(_ provider: TextLLMProviderKind, headerID: UUID) -> Binding<String> {
        Binding(
            get: {
                model.preferences.textLLMConfiguration(for: provider)
                    .headers
                    .first { $0.id == headerID }?
                    .value ?? ""
            },
            set: { newValue in
                updateTextLLMHeader(provider, headerID: headerID) { $0.value = newValue }
            }
        )
    }

    private func addTextLLMHeader(_ provider: TextLLMProviderKind) {
        updateTextLLMConfiguration(provider) { $0.headers.append(TextLLMHeader()) }
    }

    private func removeTextLLMHeader(_ provider: TextLLMProviderKind, headerID: UUID) {
        updateTextLLMConfiguration(provider) { configuration in
            configuration.headers.removeAll { $0.id == headerID }
        }
    }

    private func updateTextLLMHeader(
        _ provider: TextLLMProviderKind,
        headerID: UUID,
        update: (inout TextLLMHeader) -> Void
    ) {
        updateTextLLMConfiguration(provider) { configuration in
            guard let index = configuration.headers.firstIndex(where: { $0.id == headerID }) else {
                return
            }
            update(&configuration.headers[index])
        }
    }

    private func updateTextLLMConfiguration(
        _ provider: TextLLMProviderKind,
        update: (inout TextLLMProviderConfiguration) -> Void
    ) {
        var configuration = model.preferences.textLLMConfiguration(for: provider)
        update(&configuration)
        model.setTextLLMConfiguration(configuration)
    }

    private var selectedProviderStatus: String {
        let label = model.label(for: model.preferences.asrProvider)
        guard let provider = model.providerInfo(for: model.preferences.asrProvider) else {
            return label
        }

        if provider.available {
            return label
        }

        return "\(label) unavailable"
    }

    private var firstRunSpeechModelState: StartupCheckState {
        if let provider = model.providerInfo(for: model.preferences.asrProvider), !provider.available {
            return .failed
        }

        guard let status = selectedModelStatus else {
            return .warning
        }

        return status.installed ? .passed : .failed
    }

    private var firstRunSpeechModelDetail: String {
        let label = model.label(for: model.preferences.asrProvider)

        if let provider = model.providerInfo(for: model.preferences.asrProvider), !provider.available {
            return provider.reason ?? "\(label) is unavailable."
        }

        guard let status = selectedModelStatus else {
            return "\(label) model status has not loaded yet."
        }

        if status.installed {
            return "\(status.label) is installed and ready."
        }

        return "\(status.label) needs to be downloaded before local dictation."
    }

    private var selectedModelStatus: EngineModelStatus? {
        model.modelStatus(for: model.preferences.asrProvider)
    }

    private var selectedDiarizationProviderInfo: EngineProviderInfo? {
        model.diarizationProviderInfo(for: model.preferences.conversationDiarizationProvider)
    }

    private var selectedTranslationProviderInfo: TranslationProviderInfo? {
        model.translationProviderInfo(for: model.preferences.translationProvider)
    }

    private var selectedTranslationModelStatus: EngineModelStatus? {
        return model.modelStatus(forProviderID: model.selectedTranslationModelProviderID())
    }

    private var selectedDiarizationModelStatus: EngineModelStatus? {
        model.modelStatus(forProviderID: model.conversationDiarizationPrecision.providerID)
    }

    private var conversationDiarizationRuntimeText: String {
        let preferred = model.preferences.conversationDiarizationProvider
        let effective = model.effectiveConversationDiarizationProviderID()
        if preferred == effective {
            return model.diarizationLabel(for: effective)
        }
        return "Falls back to \(model.diarizationLabel(for: effective))"
    }

    private func modelUpdateText(forProviderID providerID: String) -> String {
        guard let update = model.modelUpdateInfo, update.providerID == providerID else {
            return "Not checked"
        }

        return update.updateAvailable ? "Available" : "Current"
    }

    private func statusSummary(_ status: HuggingFaceAuthStatus) -> String {
        if status.connected, status.accessGranted == true {
            if let username = status.username, !username.isEmpty {
                return "Connected as \(username)"
            }
            return "Connected"
        }

        if status.connected {
            return "Connected, access needed"
        }

        return "Not connected"
    }

    private var selectedModelMessage: String? {
        modelMessage(providerID: model.preferences.asrProvider.rawValue, status: selectedModelStatus)
    }

    private func speechModelCardState(
        status: EngineModelStatus?,
        providerInfo: EngineProviderInfo?,
        isSelected: Bool
    ) -> (label: String, color: Color) {
        if status?.installed != true {
            return ("Not installed", .secondary)
        }

        if let providerInfo, !providerInfo.available {
            return ("Runtime missing", .orange)
        }

        return (isSelected ? "Selected" : "Ready", .green)
    }

    private func modelMessage(providerID: String, status: EngineModelStatus?) -> String? {
        if let download = model.modelDownloadStatus,
           download.providerID == providerID {
            return download.message ?? download.state
        }

        guard let status, !status.missingFiles.isEmpty else {
            return nil
        }

        return "Missing: \(status.missingFiles.joined(separator: ", "))"
    }

    private var selectedDiarizationModelMessage: String? {
        if let download = model.modelDownloadStatus,
           download.providerID == model.conversationDiarizationPrecision.providerID {
            return download.message ?? download.state
        }

        guard let status = selectedDiarizationModelStatus, !status.missingFiles.isEmpty else {
            return nil
        }

        return "Missing: \(status.missingFiles.joined(separator: ", "))"
    }

    private var selectedTranslationModelMessage: String? {
        let providerID = model.selectedTranslationModelProviderID()

        if let download = model.modelDownloadStatus,
           download.providerID == providerID {
            return download.message ?? download.state
        }

        guard let status = selectedTranslationModelStatus, !status.missingFiles.isEmpty else {
            return nil
        }

        return "Missing: \(status.missingFiles.joined(separator: ", "))"
    }

    private var modelDownloadButtonTitle: String {
        modelButtonTitle(status: selectedModelStatus)
    }

    private func modelButtonTitle(status: EngineModelStatus?) -> String {
        guard let status else { return "Download" }
        return status.installed ? "Update Model" : "Download Model"
    }

    private var translationModelDownloadButtonTitle: String {
        guard let status = selectedTranslationModelStatus else { return "Download" }
        return status.installed ? "Update Model" : "Download Model"
    }

    private var diarizationModelDownloadButtonTitle: String {
        guard let status = selectedDiarizationModelStatus else { return "Download" }
        return status.installed ? "Update Model" : "Download Model"
    }

    private var isModelActionRunning: Bool {
        isModelActionRunning(providerID: model.preferences.asrProvider.rawValue)
    }

    private func isModelActionRunning(providerID: String) -> Bool {
        if model.activeLocalDownloads.contains(providerID) {
            return true
        }
        guard let download = model.modelDownloadStatus,
              download.providerID == providerID else {
            return false
        }
        return download.state == "queued" || download.state == "downloading"
    }

    private var isTranslationModelActionRunning: Bool {
        guard let download = model.modelDownloadStatus else {
            return false
        }
        return download.providerID == model.selectedTranslationModelProviderID()
            && (download.state == "queued" || download.state == "downloading")
    }

    private var isDiarizationModelActionRunning: Bool {
        guard let download = model.modelDownloadStatus,
              download.providerID == model.conversationDiarizationPrecision.providerID else {
            return false
        }
        return download.state == "queued" || download.state == "downloading"
    }

    private var streamChunkText: String {
        "\(model.streamingDiagnostics.chunksSent) sent, \(model.streamingDiagnostics.droppedChunks) dropped, \(model.streamingDiagnostics.partialsReceived) partials"
    }

    private func byteCount(_ value: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(value), countStyle: .memory)
    }

    private func chooseDirectory(title: String, onSelect: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            onSelect(url.path)
        }
    }
}

/// Account + subscription section. Observes the `EntitlementService` directly so the
/// status label updates as the entitlement refreshes.
private struct AccountSettingsSection: View {
    @Bindable var model: AppModel
    @ObservedObject var entitlement: EntitlementService

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.accountEmail ?? "Not signed in")
                        .font(.body)
                    Text(statusLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if model.accountEmail == nil {
                    Button("Sign In") { model.onRequestSignIn?() }
                } else {
                    Button("Sign Out") { model.onRequestSignOut?() }
                }
            }

            HStack {
                Button("Upgrade") { model.onUpgrade?() }
                    .disabled(entitlement.status == .active)
                Button("Manage Billing") { model.onManageBilling?() }
                    .disabled(model.accountEmail == nil)
            }
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
    }

    private var statusLabel: String {
        switch entitlement.status {
        case .active:
            return "Subscribed"
        case .trialing(let endsAt):
            let days = Int(ceil(endsAt.timeIntervalSinceNow / 86_400))
            if days <= 0 {
                return "Trial ending today"
            }
            return "Trial — \(days) day\(days == 1 ? "" : "s") left"
        case .expired:
            return "Subscription expired"
        case .none:
            return "Local dictation is free. Premium features require a subscription."
        }
    }
}

private enum SettingsTab: String, CaseIterable, Hashable, Identifiable {
    case overview
    case dictation
    case appearance
    case models
    case translation
    case integrations
    case help

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview:
            "Overview"
        case .dictation:
            "Dictation"
        case .appearance:
            "Personalize"
        case .models:
            "Models"
        case .translation:
            "Translate"
        case .integrations:
            "AI"
        case .help:
            "Help"
        }
    }

    var systemImage: String {
        switch self {
        case .overview:
            "gauge.with.dots.needle.bottom.50percent"
        case .dictation:
            "mic"
        case .appearance:
            "sparkles"
        case .models:
            "shippingbox"
        case .translation:
            "globe"
        case .integrations:
            "sparkle.magnifyingglass"
        case .help:
            "questionmark.circle"
        }
    }

    var minimumTabWidth: CGFloat {
        switch self {
        case .overview:
            68
        case .dictation:
            66
        case .appearance:
            70
        case .models:
            58
        case .translation:
            66
        case .integrations:
            52
        case .help:
            52
        }
    }
}

private struct SettingsTabLiquidBlob: View {
    let theme: OmniVoiceTheme

    var body: some View {
        let accent = Color(themeColor: theme.accentColor)
        let secondary = Color(themeColor: theme.secondaryAccentColor)
        let tint = Color(themeColor: theme.surfaceTint)
        let radius = theme.look.cardRadius(forRequested: 12)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        if theme.look == .omniGlass {
            ZStack(alignment: .leading) {
                shape
                    .fill(.ultraThinMaterial)
                    .opacity(0.70)
                shape
                    .fill(Color.primary.opacity(0.08))
                shape
                    .stroke(Color.primary.opacity(0.18), lineWidth: 1.0)
                Circle()
                    .fill(accent)
                    .frame(width: 5, height: 5)
                    .padding(.leading, 6)
            }
        } else if theme.look == .liquidGlass || theme.look == .softClay {
            ZStack {
                shape
                    .fill(.ultraThinMaterial)
                    .opacity(0.50)

                shape
                    .fill(tint.opacity(0.16))
                    .blur(radius: 4)

                Circle()
                    .fill(accent.opacity(0.26))
                    .frame(width: 36, height: 36)
                    .blur(radius: 11)
                    .offset(x: -16, y: -7)

                Circle()
                    .fill(secondary.opacity(0.20))
                    .frame(width: 31, height: 31)
                    .blur(radius: 10)
                    .offset(x: 16, y: 7)

                shape
                    .stroke(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.26),
                                accent.opacity(0.34),
                                secondary.opacity(0.22)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                    .blur(radius: 0.25)
            }
            .compositingGroup()
            .shadow(color: accent.opacity(0.16), radius: 9, x: 0, y: 4)
        } else {
            shape
                .fill(accent.opacity(theme.look == .brutalistInk ? 0.14 : 0.12))
                .overlay {
                    shape.stroke(accent.opacity(theme.look == .brutalistInk ? 0.90 : 0.55), lineWidth: theme.look.strokeWidth)
                }
        }
    }
}

private extension HotMenuDirection {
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

private struct CapabilityCatalogView: View {
    let theme: OmniVoiceTheme
    let onSelect: (CapabilityInfo) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10)], spacing: 10) {
            ForEach(CapabilityInfo.allCases) { capability in
                Button {
                    onSelect(capability)
                } label: {
                    CapabilityCard(capability: capability, theme: theme)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct OmniVoiceHelpGuide: View {
    let theme: OmniVoiceTheme
    let onSelect: (CapabilityInfo) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HelpHeroCard(theme: theme)

            VStack(alignment: .leading, spacing: 8) {
                Text("Capability Reference")
                    .font(.headline)

                CapabilityCatalogView(theme: theme, onSelect: onSelect)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Things You Can Say")
                    .font(.headline)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                    HelpPhraseCard(
                        icon: "text.quote",
                        phrase: "No wait, Thursday at 3 PM.",
                        detail: "Instantly replaces the mistaken clause instead of appending every word you spoke.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "list.bullet",
                        phrase: "Make bullet points. One, build. Two, ship.",
                        detail: "Formats spoken numbered or bulleted lists automatically with zero LLM wait.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "globe",
                        phrase: "In Spanish, see you at five.",
                        detail: "Translates a single utterance inline without toggling global Live Translation.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "sparkle.magnifyingglass",
                        phrase: "Ask Claude, summarize my clipboard.",
                        detail: "Routes spoken prompts directly to any installed CLI agent, API, or Local MLX.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "command.square",
                        phrase: "Go into command mode.",
                        detail: "Controls macOS windows, clicks, and apps hands-free with native Accessibility.",
                        theme: theme
                    )
                    HelpPhraseCard(
                        icon: "point.3.connected.trianglepath.dotted",
                        phrase: "File a bug / Quick note this.",
                        detail: "Runs multi-step Voice Action Macros built in Voice Flow Studio.",
                        theme: theme
                    )
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Use It Like This")
                    .font(.headline)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 10)], spacing: 10) {
                    ForEach(HelpWorkflow.allCases) { workflow in
                        HelpWorkflowCard(workflow: workflow, theme: theme)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct HelpHeroCard: View {
    let theme: OmniVoiceTheme
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .stroke(Color(themeColor: theme.accentColor).opacity(0.14), lineWidth: 1.4)
                        .frame(width: CGFloat(52 + index * 20), height: CGFloat(52 + index * 20))
                        .scaleEffect(animate && !reduceMotion ? 1.06 : 0.94)
                        .opacity(animate && !reduceMotion ? 0.34 : 0.54)
                        .animation(.easeOut(duration: 0.6 + Double(index) * 0.12), value: animate)
                }

                Image(systemName: "waveform.and.mic")
                    .font(.system(size: 30, weight: .semibold))
                    .themeAccentForeground(theme)
                    .frame(width: 70, height: 70)
                    .whisperBlobSurface(
                        accent: Color(themeColor: theme.accentColor),
                        secondary: Color(themeColor: theme.secondaryAccentColor),
                        tint: Color(themeColor: theme.surfaceTint),
                        fillOpacity: 0.10,
                        edgeOpacity: 0.20,
                        glowOpacity: 0.14,
                        edgeBlurRadius: 1.8,
                        edgeBleed: 4,
                        interactive: true
                    )
            }
            .frame(width: 112, height: 96)

            VStack(alignment: .leading, spacing: 7) {
                Text("Speak once. Use it anywhere.")
                    .font(.title3.weight(.bold))

                Text("OmniCadence listens on your Apple Neural Engine, shows live captions, polishes punctuation & grammar locally in <15 ms, and lands crisp text right at your cursor.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HelpSignalStrip(theme: theme, animate: animate && !reduceMotion)
                    .frame(height: 28)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themeSurface(theme, cornerRadius: 14, strong: true, interactive: false)
        .onAppear {
            animate = true
        }
    }
}

private struct HelpSignalStrip: View {
    let theme: OmniVoiceTheme
    let animate: Bool

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<18, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(themeColor: theme.accentColor).opacity(0.88),
                                Color(themeColor: theme.secondaryAccentColor).opacity(0.40)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 5, height: barHeight(index))
                    .opacity(index % 3 == 0 ? 0.74 : 0.96)
                    .animation(.easeOut(duration: 0.45 + Double(index % 5) * 0.06), value: animate)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func barHeight(_ index: Int) -> CGFloat {
        let base: CGFloat = [9, 14, 20, 12, 24, 16, 11, 22, 15][index % 9]
        return animate ? base : max(8, base * 0.58)
    }
}

private struct HelpWorkflowCard: View {
    let workflow: HelpWorkflow
    let theme: OmniVoiceTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: workflow.systemImage)
                    .font(.system(size: 18, weight: .semibold))
                    .themeAccentForeground(theme)
                    .frame(width: 30, height: 30)
                    .themePillSurface(theme, interactive: false)

                VStack(alignment: .leading, spacing: 2) {
                    Text(workflow.title)
                        .font(.callout.weight(.semibold))
                    Text(workflow.kicker)
                        .font(.caption2.weight(.semibold))
                        .themeAccentForeground(theme)
                        .textCase(.uppercase)
                }

                Spacer(minLength: 0)
            }

            Text(workflow.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(workflow.example)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(themeColor: theme.surfaceTint).opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 154, alignment: .topLeading)
        .themeSurface(theme, cornerRadius: 10, strong: false)
    }
}

private struct HelpPhraseCard: View {
    let icon: String
    let phrase: String
    let detail: String
    let theme: OmniVoiceTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .themeAccentForeground(theme)
                    .frame(width: 30, height: 30)
                    .themePillSurface(theme, interactive: false)

                Text("Say This")
                    .font(.caption2.weight(.semibold))
                    .themeAccentForeground(theme)
                    .textCase(.uppercase)

                Spacer(minLength: 0)
            }

            Text(phrase)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
                .minimumScaleFactor(0.82)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(themeColor: theme.surfaceTint).opacity(0.10), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
        .themeSurface(theme, cornerRadius: 10, strong: false)
    }
}

private enum HelpWorkflow: String, CaseIterable, Identifiable {
    case dictate
    case translate
    case converse
    case write
    case askAI

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictate:
            "Dictate"
        case .translate:
            "Translate"
        case .converse:
            "Conversation"
        case .write:
            "Editor"
        case .askAI:
            "Ask AI"
        }
    }

    var kicker: String {
        switch self {
        case .dictate:
            "Cursor first"
        case .translate:
            "Local model"
        case .converse:
            "Speaker turns"
        case .write:
            "Notes to docs"
        case .askAI:
            "Context aware"
        }
    }

    var detail: String {
        switch self {
        case .dictate:
            "Hold the dictation hotkey, talk naturally, release to insert polished text at the cursor."
        case .translate:
            "Enable live translation, pick a target language, and OmniCadence captions the translated result."
        case .converse:
            "Record a meeting, split speaker turns when diarization is enabled, then ask questions about the transcript."
        case .write:
            "Capture rough notes by subject, then send the whole subject into the editor as writing context."
        case .askAI:
            "Add conversations, notes, files, images, or audio to a chat and choose the provider/model per session."
        }
    }

    var example: String {
        switch self {
        case .dictate:
            "No wait, make that..."
        case .translate:
            "Translate to French"
        case .converse:
            "What action items did Mike take?"
        case .write:
            "Write a letter using this subject"
        case .askAI:
            "Read this and draft a reply"
        }
    }

    var systemImage: String {
        switch self {
        case .dictate:
            "mic"
        case .translate:
            "globe"
        case .converse:
            "person.2.wave.2"
        case .write:
            "doc.richtext"
        case .askAI:
            "sparkle.magnifyingglass"
        }
    }
}

private enum CapabilityDemoKind {
    case dictationFlow
    case captionStream
    case correctionRewrite
    case quoteTransform
    case punctuationLayout
    case commandBranch
    case literalFreeze
    case dictionaryPreserve
    case modelPipeline
    case translationFlow
    case aiRoute
    case conversationStack
}

private struct CapabilityDemoVisual: View {
    let capability: CapabilityInfo
    let theme: OmniVoiceTheme
    let compact: Bool
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var active: Bool {
        animate && !reduceMotion
    }

    var body: some View {
        ZStack {
            demoBackdrop

            switch capability.demoKind {
            case .dictationFlow:
                dictationFlow
            case .captionStream:
                captionStream
            case .correctionRewrite:
                correctionRewrite
            case .quoteTransform:
                quoteTransform
            case .punctuationLayout:
                punctuationLayout
            case .commandBranch:
                commandBranch
            case .literalFreeze:
                literalFreeze
            case .dictionaryPreserve:
                dictionaryPreserve
            case .modelPipeline:
                modelPipeline
            case .translationFlow:
                translationFlow
            case .aiRoute:
                aiRoute
            case .conversationStack:
                conversationStack
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: compact ? 8 : 12, style: .continuous))
        .onAppear {
            animate = true
        }
    }

    private var demoBackdrop: some View {
        ZStack {
            RoundedRectangle(cornerRadius: compact ? 8 : 12, style: .continuous)
                .fill(Color(themeColor: theme.surfaceTint).opacity(0.12))

            RadialGradient(
                colors: [
                    Color(themeColor: theme.accentColor).opacity(active ? 0.18 : 0.09),
                    .clear
                ],
                center: active ? .topTrailing : .bottomLeading,
                startRadius: 4,
                endRadius: compact ? 64 : 140
            )
            .animation(.easeOut(duration: 0.45), value: active)

            RadialGradient(
                colors: [
                    Color(themeColor: theme.secondaryAccentColor).opacity(active ? 0.14 : 0.07),
                    .clear
                ],
                center: active ? .bottomLeading : .topTrailing,
                startRadius: 4,
                endRadius: compact ? 58 : 120
            )
            .animation(.easeOut(duration: 0.55), value: active)
        }
    }

    private var dictationFlow: some View {
        HStack(spacing: compact ? 8 : 18) {
            demoIcon("mic.fill")
            flowLine
            demoTextPill(active ? "clean text" : "raw speech")
                .offset(x: active ? 0 : -8)
                .opacity(active ? 1 : 0.72)
            flowLine
            demoIcon("cursorarrow.click.2")
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var captionStream: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { index in
                    Capsule()
                        .fill(Color(themeColor: theme.accentColor).opacity(index < (active ? 7 : 4) ? 0.82 : 0.24))
                        .frame(width: compact ? CGFloat(14 + index % 3 * 5) : CGFloat(24 + index % 3 * 8), height: compact ? 5 : 7)
                        .animation(.easeOut(duration: 0.45 + Double(index) * 0.04), value: animate)
                }
            }
            demoTextPill(active ? "captioning live..." : "listening...")
                .frame(maxWidth: compact ? 150 : 260, alignment: .leading)
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var correctionRewrite: some View {
        VStack(alignment: .leading, spacing: compact ? 7 : 12) {
            ZStack(alignment: .leading) {
                Text("store")
                    .font(.system(size: compact ? 13 : 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                Rectangle()
                    .fill(Color.red.opacity(0.70))
                    .frame(width: active ? (compact ? 42 : 74) : 4, height: 2)
                    .offset(y: 1)
                    .animation(.easeOut(duration: 0.48), value: animate)
            }
            HStack(spacing: 7) {
                Image(systemName: "arrow.turn.down.right")
                    .themeAccentForeground(theme)
                Text("house")
                    .font(.system(size: compact ? 15 : 28, weight: .bold, design: .rounded))
                    .themeAccentForeground(theme)
                    .scaleEffect(active ? 1 : 0.92)
                    .animation(.spring(response: 0.42, dampingFraction: 0.72), value: animate)
            }
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var quoteTransform: some View {
        HStack(spacing: compact ? 7 : 14) {
            Text(active ? "“" : "quote")
                .font(.system(size: compact ? 18 : 40, weight: .bold, design: .serif))
                .themeAccentForeground(theme)
            demoTextPill("hello Jane")
            Text(active ? "”" : "close")
                .font(.system(size: compact ? 18 : 40, weight: .bold, design: .serif))
                .themeSecondaryAccentForeground(theme)
        }
        .padding(.horizontal, compact ? 8 : 18)
        .animation(.snappy(duration: 0.42), value: animate)
    }

    private var punctuationLayout: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 9) {
            demoLine(width: compact ? 120 : 250)
            demoLine(width: active ? (compact ? 70 : 140) : (compact ? 115 : 230))
            if !compact {
                Spacer(minLength: 3)
            }
            demoLine(width: active ? (compact ? 128 : 260) : (compact ? 46 : 94))
                .offset(y: active ? (compact ? 6 : 12) : 0)
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.easeInOut(duration: 0.62), value: animate)
    }

    private var commandBranch: some View {
        HStack(spacing: compact ? 8 : 18) {
            demoTextPill("Command")
            flowLine
            VStack(spacing: compact ? 5 : 9) {
                demoIcon("safari")
                if !compact {
                    Text("open app")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .offset(y: active ? -6 : 6)
            .animation(.spring(response: 0.52, dampingFraction: 0.76), value: animate)
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var literalFreeze: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack(spacing: 7) {
                Image(systemName: "lock.fill")
                    .themeAccentForeground(theme)
                Text("literal")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            demoTextPill(compact ? "/Users/michael/..." : "/Users/michael/project && npm run build")
                .font(.caption.monospaced())
                .overlay(alignment: .trailing) {
                    Image(systemName: "checkmark.seal.fill")
                        .themeAccentForeground(theme)
                        .offset(x: compact ? 8 : 10)
                        .opacity(active ? 1 : 0.35)
                }
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dictionaryPreserve: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            demoTextPill("parakeet tdt")
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Image(systemName: "text.book.closed.fill")
                    .themeAccentForeground(theme)
                Text("Parakeet TDT")
                    .font(.system(size: compact ? 13 : 22, weight: .bold, design: .rounded))
                    .themeAccentForeground(theme)
                    .padding(.horizontal, compact ? 8 : 12)
                    .padding(.vertical, compact ? 4 : 7)
                    .background(Color(themeColor: theme.accentColor).opacity(0.15), in: Capsule())
            }
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var modelPipeline: some View {
        HStack(spacing: compact ? 5 : 12) {
            pipelineNode("HF", icon: "arrow.down.circle")
            flowLine
            pipelineNode("MLX", icon: "cpu")
            flowLine
            pipelineNode("Ready", icon: "checkmark.circle.fill")
        }
        .padding(.horizontal, compact ? 7 : 16)
    }

    private var translationFlow: some View {
        HStack(spacing: compact ? 6 : 14) {
            demoTextPill("Hello")
            Image(systemName: "globe")
                .font(.system(size: compact ? 17 : 34, weight: .semibold))
                .themeAccentForeground(theme)
                .rotationEffect(.degrees(active ? 8 : -8))
                .animation(.easeOut(duration: 0.45), value: animate)
            demoTextPill(active ? "Hola" : "...")
                .themeAccentForeground(theme)
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var aiRoute: some View {
        HStack(spacing: compact ? 7 : 14) {
            demoIcon("text.bubble")
            flowLine
            demoIcon("sparkles")
                .scaleEffect(active ? 1.06 : 0.96)
                .animation(.spring(response: 0.45, dampingFraction: 0.75), value: animate)
            flowLine
            demoTextPill("answer")
        }
        .padding(.horizontal, compact ? 8 : 18)
    }

    private var conversationStack: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 8) {
            speakerRow("S1", width: compact ? 118 : 250, color: Color(themeColor: theme.accentColor))
            speakerRow("S2", width: compact ? 92 : 200, color: Color(themeColor: theme.secondaryAccentColor))
                .padding(.leading, compact ? 18 : 38)
            speakerRow("S1", width: compact ? 104 : 230, color: Color(themeColor: theme.accentColor))
        }
        .padding(compact ? 8 : 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .offset(y: active ? 0 : 5)
        .animation(.easeOut(duration: 0.55), value: animate)
    }

    private var flowLine: some View {
        Capsule()
            .fill(Color(themeColor: theme.accentColor).opacity(0.42))
            .frame(width: compact ? 18 : 46, height: 2)
            .overlay(alignment: .trailing) {
                Circle()
                    .fill(Color(themeColor: theme.accentColor))
                    .frame(width: compact ? 4 : 6, height: compact ? 4 : 6)
                    .offset(x: active ? 4 : -14)
                    .animation(.easeOut(duration: 0.45), value: animate)
            }
    }

    private func demoIcon(_ systemName: String) -> some View {
        Image(systemName: systemName)
            .font(.system(size: compact ? 17 : 30, weight: .semibold))
            .themeAccentForeground(theme)
            .frame(width: compact ? 34 : 58, height: compact ? 34 : 58)
            .background(Color(themeColor: theme.surfaceTint).opacity(0.16), in: Circle())
            .overlay {
                Circle()
                    .stroke(Color(themeColor: theme.accentColor).opacity(0.22), lineWidth: 1)
            }
    }

    private func demoTextPill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: compact ? 11 : 18, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.70)
            .padding(.horizontal, compact ? 8 : 13)
            .padding(.vertical, compact ? 5 : 8)
            .background(.thinMaterial, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .stroke(Color(themeColor: theme.accentColor).opacity(0.20), lineWidth: 1)
            }
    }

    private func demoLine(width: CGFloat) -> some View {
        Capsule()
            .fill(Color(themeColor: theme.accentColor).opacity(0.45))
            .frame(width: width, height: compact ? 6 : 9)
    }

    private func pipelineNode(_ label: String, icon: String) -> some View {
        VStack(spacing: compact ? 3 : 7) {
            Image(systemName: icon)
                .font(.system(size: compact ? 14 : 23, weight: .semibold))
            Text(label)
                .font(compact ? .caption2.weight(.semibold) : .caption.weight(.semibold))
                .lineLimit(1)
        }
        .themeAccentForeground(theme)
        .frame(width: compact ? 48 : 78, height: compact ? 48 : 78)
        .background(Color(themeColor: theme.surfaceTint).opacity(0.14), in: RoundedRectangle(cornerRadius: compact ? 8 : 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: compact ? 8 : 14, style: .continuous)
                .stroke(Color(themeColor: theme.accentColor).opacity(active ? 0.38 : 0.18), lineWidth: 1)
        }
    }

    private func speakerRow(_ speaker: String, width: CGFloat, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(speaker)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
                .frame(width: compact ? 24 : 34)
            Capsule()
                .fill(color.opacity(0.62))
                .frame(width: active ? width : width * 0.68, height: compact ? 8 : 12)
        }
    }
}

private struct CapabilityCard: View {
    let capability: CapabilityInfo
    let theme: OmniVoiceTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: capability.systemImage)
                    .themeAccentForeground(theme)
                    .frame(width: 18)
                Text(capability.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            CapabilityDemoVisual(capability: capability, theme: theme, compact: true)
                .frame(height: 70)

            Text(capability.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: 164, alignment: .topLeading)
        .padding(10)
        .themeSurface(theme, cornerRadius: 8, strong: false)
    }
}

private struct CapabilityDetailSheet: View {
    let capability: CapabilityInfo
    let theme: OmniVoiceTheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: capability.systemImage)
                            .font(.title2)
                            .themeAccentForeground(theme)
                            .frame(width: 34, height: 34)
                            .themePillSurface(theme, interactive: false)

                        VStack(alignment: .leading, spacing: 4) {
                            Text(capability.title)
                                .font(.title3.weight(.bold))
                            Text(capability.summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer()
                    }

                    CapabilityDemoVisual(capability: capability, theme: theme, compact: false)
                        .frame(height: 170)
                        .padding(12)
                        .themeSurface(theme, cornerRadius: 14, strong: true, interactive: false)

                    CapabilityDetailBlock(
                        title: "What It Does",
                        text: capability.whatItDoes,
                        systemImage: "sparkles",
                        theme: theme
                    )

                    CapabilityDetailBlock(
                        title: "Say This",
                        lines: capability.sayThis,
                        systemImage: "quote.bubble",
                        theme: theme
                    )

                    CapabilityDetailBlock(
                        title: "What Happens",
                        text: capability.whatHappens,
                        systemImage: "arrow.down.forward.and.arrow.up.backward",
                        theme: theme
                    )
                }
                .padding(20)
            }

            Divider()

            HStack {
                Spacer()
                Button("Close") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 620, height: 640)
        .themeWindowBackground(theme)
    }
}

private struct CapabilityDetailBlock: View {
    let title: String
    let text: String?
    let lines: [String]
    let systemImage: String
    let theme: OmniVoiceTheme

    init(title: String, text: String, systemImage: String, theme: OmniVoiceTheme) {
        self.title = title
        self.text = text
        self.lines = []
        self.systemImage = systemImage
        self.theme = theme
    }

    init(title: String, lines: [String], systemImage: String, theme: OmniVoiceTheme) {
        self.title = title
        self.text = nil
        self.lines = lines
        self.systemImage = systemImage
        self.theme = theme
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(.semibold))
                .themeAccentForeground(theme)

            if let text {
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .background(Color(themeColor: theme.surfaceTint).opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themeSurface(theme, cornerRadius: 10, strong: false, interactive: false)
    }
}

private enum CapabilityInfo: String, CaseIterable, Identifiable {
    case dictation
    case liveCaptions
    case corrections
    case quotes
    case punctuation
    case commandMode
    case literalMode
    case personalDictionary
    case modelControl
    case translation
    case aiHandoff
    case conversationHistory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictation:
            "Pure & Custom Styles"
        case .liveCaptions:
            "Target-Lock & Live Captions"
        case .corrections:
            "Self-Corrections & Rules"
        case .quotes:
            "Quotes & Smart Lists"
        case .punctuation:
            "Local Punctuation & Grammar"
        case .commandMode:
            "Command Mode (Computer-Use)"
        case .literalMode:
            "Code Speak & Literal Mode"
        case .personalDictionary:
            "Personal Dictionary & Auto-Learn"
        case .modelControl:
            "Neural Engine & MLX Models"
        case .translation:
            "Zero-Config Translation"
        case .aiHandoff:
            "Ask AI & Voice Flow Studio"
        case .conversationHistory:
            "Calls, Voiceprints & Cache"
        }
    }

    var summary: String {
        switch self {
        case .dictation:
            "Hold hotkey for zero-lag Pure dictation, or build Custom Styles in Dictation."
        case .liveCaptions:
            "Stream live captions or pin voice-to-text to one text box until Enter (⌃⌥L)."
        case .corrections:
            "Spoken self-corrections plus 971 Harper, macOS, and profanity rules."
        case .quotes:
            "Speak quote markers, numbered lists, or bullet points naturally."
        case .punctuation:
            "Instant <15 ms punctuation, prosody (? / !), and customizable rules."
        case .commandMode:
            "Control macOS windows, clicks, and apps natively by voice."
        case .literalMode:
            "Git-aware Code Speak formats filenames & symbols like AppDelegate.swift."
        case .personalDictionary:
            "Auto-learns your manual edits while ignoring URLs and preserving acronyms."
        case .modelControl:
            "Parakeet CoreML on Apple Neural Engine plus optional MLX cleanup models."
        case .translation:
            "Translate via Apple Silicon MLX or your AI Engine, or inline (“in Spanish, …”)."
        case .aiHandoff:
            "Ask installed CLI agents, route per-task AI, or build visual Voice Flows."
        case .conversationHistory:
            "15s Time Machine retro-capture, Transcript Cache, and speaker voiceprints."
        }
    }

    var systemImage: String {
        switch self {
        case .dictation:
            "mic"
        case .liveCaptions:
            "captions.bubble"
        case .corrections:
            "text.badge.checkmark"
        case .quotes:
            "quote.bubble"
        case .punctuation:
            "textformat"
        case .commandMode:
            "command"
        case .literalMode:
            "curlybraces"
        case .personalDictionary:
            "text.book.closed"
        case .modelControl:
            "shippingbox"
        case .translation:
            "globe"
        case .aiHandoff:
            "sparkle.magnifyingglass"
        case .conversationHistory:
            "bubble.left.and.text.bubble.right"
        }
    }

    var examples: [String] {
        switch self {
        case .dictation:
            [
                "Hold the dictation hotkey, speak, then release.",
                "The cleaned text lands wherever the cursor was when dictation started.",
            ]
        case .liveCaptions:
            [
                "Watch the caption overlay while speaking to confirm the engine is hearing you.",
                "Drag the caption overlay to choose its normal position.",
            ]
        case .corrections:
            [
                "I'm going to the store. No wait, I'm going to the house.",
                "Scratch that. We should move the meeting to Thursday.",
            ]
        case .quotes:
            [
                "Open quote hello Jane close quote.",
                "Say quote, then the phrase, then close quote.",
            ]
        case .punctuation:
            [
                "New paragraph",
                "Comma, period, question mark, exclamation mark, new line.",
            ]
        case .commandMode:
            [
                "Command, open Safari.",
                "Command, undo last dictation.",
                "Command, show commands.",
            ]
        case .literalMode:
            [
                "Pure dictation slash users slash michael slash desktop.",
                "Code Speak inside IDEs formats AppDelegate.swift and finishDictation automatically.",
            ]
        case .personalDictionary:
            [
                "Add OmniCadence, MLX, Parakeet TDT, or client names one per line.",
                "Manual edits you make right after dictation are learned automatically (⌃⌥T teaches one manually).",
            ]
        case .modelControl:
            [
                "Parakeet TDT CoreML runs directly on the Apple Neural Engine (~66 MB RAM, zero Python).",
                "Click any ? icon in Models for a plain-English explanation of what each model does.",
            ]
        case .translation:
            [
                "Say “in Spanish, see you at five” for instant inline translation anytime.",
                "Or enable Live Translation via Apple Silicon MLX Qwen3 or your configured AI Engine.",
            ]
        case .aiHandoff:
            [
                "Say “Ask Claude, summarize my clipboard” or “File a bug”.",
                "Open Voice Flow Studio to drag nodes, wire custom flows, and bind hotkeys.",
            ]
        case .conversationHistory:
            [
                "Press ⌃⌥R for 15-Second Time Machine Retro-Capture or open the Transcript Cache drawer.",
                "Rename a speaker in a call to enroll their local voiceprint automatically.",
            ]
        }
    }

    var sayThis: [String] {
        examples
    }

    var demoKind: CapabilityDemoKind {
        switch self {
        case .dictation:
            .dictationFlow
        case .liveCaptions:
            .captionStream
        case .corrections:
            .correctionRewrite
        case .quotes:
            .quoteTransform
        case .punctuation:
            .punctuationLayout
        case .commandMode:
            .commandBranch
        case .literalMode:
            .literalFreeze
        case .personalDictionary:
            .dictionaryPreserve
        case .modelControl:
            .modelPipeline
        case .translation:
            .translationFlow
        case .aiHandoff:
            .aiRoute
        case .conversationHistory:
            .conversationStack
        }
    }

    var whatItDoes: String {
        switch self {
        case .dictation:
            "Turns a held hotkey into a local speech-to-text session, cleans the result, and inserts the final text into the foreground app."
        case .liveCaptions:
            "Shows a lightweight caption overlay while audio is being processed, so you can see that OmniCadence is hearing you before final insertion."
        case .corrections:
            "Detects self-correction phrases and rewrites the previous clause instead of blindly appending every word you spoke."
        case .quotes:
            "Converts spoken quote markers into punctuation so dictated messages, prompts, and snippets read naturally."
        case .punctuation:
            "Maps spoken punctuation and layout commands into commas, periods, line breaks, and paragraph breaks."
        case .commandMode:
            "Routes command phrases into app actions rather than text insertion, keeping dictation and control separate."
        case .literalMode:
            "Keeps exact wording, file paths, commands, and code-like fragments from being over-polished by cleanup."
        case .personalDictionary:
            "Injects names, products, acronyms, and preferred casing into cleanup so recurring terms survive dictation."
        case .modelControl:
            "Keeps the local model stack visible: what is selected, what is installed, and what can be downloaded or updated."
        case .translation:
            "Runs dictated English through the local translation model and shows the active target language in the caption flow."
        case .aiHandoff:
            "Hands a spoken prompt to the selected AI provider/model, then inserts or displays the answer where the workflow needs it."
        case .conversationHistory:
            "Stores conversation transcripts so they can be copied, opened in the editor, or attached to Ask AI as context."
        }
    }

    var whatHappens: String {
        switch self {
        case .dictation:
            "The raw transcript stays local, cleanup runs, and the cursor ends at the end of the inserted text."
        case .liveCaptions:
            "The overlay appears during capture, updates while you speak, then fades back after the final text is handled."
        case .corrections:
            "The mistaken phrase is removed from the final text and the replacement phrase becomes the sentence."
        case .quotes:
            "The spoken markers disappear and the final text contains typographic quote characters around the intended phrase."
        case .punctuation:
            "The words that name punctuation are transformed into formatting, giving you readable prose without manual cleanup."
        case .commandMode:
            "OmniCadence performs the action, reports status, and avoids dumping the command words into the active text field."
        case .literalMode:
            "Cleanup backs off and preserves spacing, symbols, casing, and command-shaped text as closely as possible."
        case .personalDictionary:
            "Matched terms are favored during cleanup, which reduces recurring fixes for client names, model names, and product names."
        case .modelControl:
            "The app checks local availability, downloads or updates models when requested, and reports model health in Settings."
        case .translation:
            "Captions and final output use the selected target language while the app keeps the source/target state visible."
        case .aiHandoff:
            "The request is sent with any configured context, files, conversations, or transcripts, then the response lands in the AI flow."
        case .conversationHistory:
            "Speaker turns and transcripts remain available after recording so later writing and AI work can reuse the context."
        }
    }
}

private struct ThemePreview: View {
    let theme: OmniVoiceTheme

    var body: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color(themeColor: theme.accentColor))
                .frame(width: 22, height: 22)
                .overlay {
                    Circle()
                        .stroke(Color(themeColor: theme.secondaryAccentColor).opacity(0.75), lineWidth: 2)
                }

            VStack(alignment: .leading, spacing: 3) {
                Text(theme.name)
                    .font(.headline)
                Text(theme.waveformMode.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .themeSurface(theme, cornerRadius: 8, strong: true)
    }
}

/// Form to register a custom Ask AI agent: a voice keyword + a CLI binary path, with
/// an Advanced disclosure for the exact invocation. The prompt is always passed as a
/// discrete argument (or stdin), never interpolated into a shell string.
/// One selectable provider in the keyword-binding picker. `id` is stable across renders
/// so SwiftUI keeps option identity; `target` is what gets persisted onto the binding.
private struct ProviderOption: Identifiable, Hashable {
    let label: String
    let target: AskTarget
    var id: String { "\(target.kind.rawValue):\(target.id)" }
}

/// Editor row: a free-form keyword field + a provider picker, both writing the whole
/// `AskKeywordBinding` back through `onChange`.
private struct KeywordBindingRow: View {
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

private struct AddVoiceSnippetForm: View {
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

private struct AddCustomAgentForm: View {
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
