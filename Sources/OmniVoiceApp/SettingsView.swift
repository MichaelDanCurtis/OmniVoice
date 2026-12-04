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

    @State var selectedTab: SettingsTab = .overview
    @State var selectedCapability: CapabilityInfo?
    @State var hotMenuAdvancedExpanded = false
    @State var confirmClearConversations = false
    @State var confirmClearAIThreads = false
    @State var showMicProfilerSheet = false
    @State var showCustomStyleEditor = false
    @State var editingCustomStyle: CustomDictationStyle?
    @State var showGrammarRulesSheet = false
    @State var activeTourStep: SettingsTourStep?
    @State var customModelsExpanded = false
    @State var nextGenVoiceExpanded = false
    @Namespace private var settingsTabNamespace
    @Environment(\.colorScheme) private var colorScheme

    // Apple Speech is offered only where the SpeechAnalyzer runtime exists.
    let providerOrder = ASRProviderKind.userSelectableCases.filter {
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

    var settingsTabStrip: some View {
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

    var settingsTabButtons: some View {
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

    var activePalette: ResolvedThemePalette {
        model.activeTheme.resolvedPalette(for: colorScheme)
    }

    @ViewBuilder
    func selectedTabBackground(for tab: SettingsTab) -> some View {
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
    var selectedTabContent: some View {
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
                nextGenVoiceIntelligenceCard
                    .id(SettingsTourStep.powerWorkflowsAndStudio.targetAnchorID)
                    .tourSpotlight(active: activeTourStep == .powerWorkflowsAndStudio, accent: tourAccentColor)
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
            cardScrollPage {
                translationSection
                    .id(SettingsTourStep.liveTranslation.targetAnchorID)
                    .tourSpotlight(active: activeTourStep == .liveTranslation, accent: tourAccentColor)
            }
        case .integrations:
            cardScrollPage {
                integrationsSection
                    .id(SettingsTourStep.unifiedAIAndCommandMode.targetAnchorID)
                    .tourSpotlight(active: activeTourStep == .unifiedAIAndCommandMode, accent: tourAccentColor)
            }
        case .help:
            cardScrollPage {
                quickReferenceSection
            }
        }
    }

    func navigateToTourStep(_ step: SettingsTourStep) {
        withAnimation(.snappy(duration: 0.24)) {
            activeTourStep = step
            if let targetTab = SettingsTab(rawValue: step.tabRawValue) {
                selectedTab = targetTab
            }
        }
    }

    var tourAccentColor: Color {
        Color(themeColor: activePalette.accentGraphic)
    }

    func cardScrollPage<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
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

    func overviewCard<Content: View>(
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


    var providerBinding: Binding<ASRProviderKind> {
        Binding(
            get: { model.preferences.asrProvider.normalizedForUserSelection },
            set: { model.setASRProvider($0) }
        )
    }

    var styleBinding: Binding<StyleProfile> {
        Binding(
            get: { model.preferences.style },
            set: { model.setStyle($0) }
        )
    }

    var llmCleanupEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.llmCleanupEnabled },
            set: { model.setLLMCleanupEnabled($0) }
        )
    }

    var llmCleanupBackendBinding: Binding<CleanupLLMBackend> {
        Binding(
            get: { model.preferences.llmCleanupBackend },
            set: { model.setLLMCleanupBackend($0) }
        )
    }

    var llmCleanupLocalModelBinding: Binding<String> {
        Binding(
            get: { model.preferences.llmCleanupLocalModelID },
            set: { model.setLLMCleanupLocalModelID($0) }
        )
    }

    var llmCleanupProviderBinding: Binding<TextLLMProviderKind?> {
        Binding(
            get: { model.preferences.llmCleanupProvider },
            set: { model.setLLMCleanupProvider($0) }
        )
    }

    var microphoneBinding: Binding<String?> {
        Binding(
            get: { model.preferences.microphoneID },
            set: { model.setMicrophoneID($0) }
        )
    }

    var muteBackgroundAudioWhileDictatingBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.muteBackgroundAudioWhileDictating },
            set: { model.setMuteBackgroundAudioWhileDictating($0) }
        )
    }

    var mousePushToTalkEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.mousePushToTalkEnabled },
            set: { model.setMousePushToTalkEnabled($0) }
        )
    }

    var transcriptCacheMouseEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.transcriptCacheMouseEnabled },
            set: { model.setTranscriptCacheMouseEnabled($0) }
        )
    }


    func hotMenuActionBinding(for direction: HotMenuDirection, slot: Int) -> Binding<HotMenuAction> {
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

    var customSpeechModelPathBinding: Binding<String> {
        Binding(
            get: { model.preferences.customSpeechModelPath },
            set: { model.setCustomSpeechModelPath($0) }
        )
    }

    var customTranslationModelPathBinding: Binding<String> {
        Binding(
            get: { model.preferences.customTranslationModelPath },
            set: { model.setCustomTranslationModelPath($0) }
        )
    }

    var conversationDiarizationEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.conversationDiarizationEnabled },
            set: { model.setConversationDiarizationEnabled($0) }
        )
    }

    var conversationDiarizationPrecisionBinding: Binding<DiarizationPrecision> {
        Binding(
            get: { model.conversationDiarizationPrecision },
            set: { model.setConversationDiarizationPrecision($0) }
        )
    }

    var automaticallyArchiveConversationsBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.automaticallyArchiveConversations },
            set: { model.setAutomaticallyArchiveConversations($0) }
        )
    }

    var liveTranslationEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.liveTranslationEnabled },
            set: { model.setLiveTranslationEnabled($0) }
        )
    }

    var liveDraftInsertionEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.preferences.liveDraftInsertionEnabled },
            set: { model.setLiveDraftInsertionEnabled($0) }
        )
    }

    var translationProviderBinding: Binding<TranslationProviderKind> {
        Binding(
            get: { model.preferences.translationProvider.normalizedForUserSelection },
            set: { model.setTranslationProvider($0) }
        )
    }

    var translationModelProviderIDBinding: Binding<String> {
        Binding(
            get: { model.selectedTranslationModelProviderID() },
            set: { model.setTranslationModelProviderID($0) }
        )
    }

    var translationSourceLanguageBinding: Binding<String> {
        Binding(
            get: { model.preferences.translationSourceLanguage },
            set: { model.setTranslationSourceLanguage($0) }
        )
    }

    var translationTargetLanguageBinding: Binding<String> {
        Binding(
            get: { model.preferences.translationTargetLanguage },
            set: { model.setTranslationTargetLanguage($0) }
        )
    }

    func translationQuickTargetLanguageBinding(slot: Int) -> Binding<String> {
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

    func textLLMCustomNameBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).customName },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.customName = newValue }
            }
        )
    }

    func textLLMBaseURLBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).baseURL },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.baseURL = newValue }
            }
        )
    }

    func textLLMModelBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).model },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.model = newValue }
            }
        )
    }

    func textLLMAPIKeyBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).apiKey },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.apiKey = newValue }
            }
        )
    }

    func textLLMOAuthClientIDBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).oauthClientID },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.oauthClientID = newValue }
            }
        )
    }

    func textLLMOAuthAccessTokenBinding(_ provider: TextLLMProviderKind) -> Binding<String> {
        Binding(
            get: { model.preferences.textLLMConfiguration(for: provider).oauthAccessToken },
            set: { newValue in
                updateTextLLMConfiguration(provider) { $0.oauthAccessToken = newValue }
            }
        )
    }

    func textLLMHeaderEnabledBinding(_ provider: TextLLMProviderKind, headerID: UUID) -> Binding<Bool> {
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

    func textLLMHeaderNameBinding(_ provider: TextLLMProviderKind, headerID: UUID) -> Binding<String> {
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

    func textLLMHeaderValueBinding(_ provider: TextLLMProviderKind, headerID: UUID) -> Binding<String> {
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

    func addTextLLMHeader(_ provider: TextLLMProviderKind) {
        updateTextLLMConfiguration(provider) { $0.headers.append(TextLLMHeader()) }
    }

    func removeTextLLMHeader(_ provider: TextLLMProviderKind, headerID: UUID) {
        updateTextLLMConfiguration(provider) { configuration in
            configuration.headers.removeAll { $0.id == headerID }
        }
    }

    func updateTextLLMHeader(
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

    func updateTextLLMConfiguration(
        _ provider: TextLLMProviderKind,
        update: (inout TextLLMProviderConfiguration) -> Void
    ) {
        var configuration = model.preferences.textLLMConfiguration(for: provider)
        update(&configuration)
        model.setTextLLMConfiguration(configuration)
    }

    var selectedProviderStatus: String {
        let label = model.label(for: model.preferences.asrProvider)
        guard let provider = model.providerInfo(for: model.preferences.asrProvider) else {
            return label
        }

        if provider.available {
            return label
        }

        return "\(label) unavailable"
    }

    var firstRunSpeechModelState: StartupCheckState {
        if let provider = model.providerInfo(for: model.preferences.asrProvider), !provider.available {
            return .failed
        }

        guard let status = selectedModelStatus else {
            return .warning
        }

        return status.installed ? .passed : .failed
    }

    var firstRunSpeechModelDetail: String {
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

    var selectedModelStatus: EngineModelStatus? {
        model.modelStatus(for: model.preferences.asrProvider)
    }

    var selectedDiarizationProviderInfo: EngineProviderInfo? {
        model.diarizationProviderInfo(for: model.preferences.conversationDiarizationProvider)
    }

    var selectedTranslationProviderInfo: TranslationProviderInfo? {
        model.translationProviderInfo(for: model.preferences.translationProvider)
    }

    var selectedTranslationModelStatus: EngineModelStatus? {
        return model.modelStatus(forProviderID: model.selectedTranslationModelProviderID())
    }

    var selectedDiarizationModelStatus: EngineModelStatus? {
        model.modelStatus(forProviderID: model.conversationDiarizationPrecision.providerID)
    }

    var conversationDiarizationRuntimeText: String {
        let preferred = model.preferences.conversationDiarizationProvider
        let effective = model.effectiveConversationDiarizationProviderID()
        if preferred == effective {
            return model.diarizationLabel(for: effective)
        }
        return "Falls back to \(model.diarizationLabel(for: effective))"
    }

    func modelUpdateText(forProviderID providerID: String) -> String {
        guard let update = model.modelUpdateInfo, update.providerID == providerID else {
            return "Not checked"
        }

        return update.updateAvailable ? "Available" : "Current"
    }

    func statusSummary(_ status: HuggingFaceAuthStatus) -> String {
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

    var selectedModelMessage: String? {
        modelMessage(providerID: model.preferences.asrProvider.rawValue, status: selectedModelStatus)
    }

    func speechModelCardState(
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

    func modelMessage(providerID: String, status: EngineModelStatus?) -> String? {
        if let download = model.modelDownloadStatus,
           download.providerID == providerID {
            return download.message ?? download.state
        }

        guard let status, !status.missingFiles.isEmpty else {
            return nil
        }

        return "Missing: \(status.missingFiles.joined(separator: ", "))"
    }

    var selectedDiarizationModelMessage: String? {
        if let download = model.modelDownloadStatus,
           download.providerID == model.conversationDiarizationPrecision.providerID {
            return download.message ?? download.state
        }

        guard let status = selectedDiarizationModelStatus, !status.missingFiles.isEmpty else {
            return nil
        }

        return "Missing: \(status.missingFiles.joined(separator: ", "))"
    }

    var selectedTranslationModelMessage: String? {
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

    var modelDownloadButtonTitle: String {
        modelButtonTitle(status: selectedModelStatus)
    }

    func modelButtonTitle(status: EngineModelStatus?) -> String {
        guard let status else { return "Download" }
        return status.installed ? "Update Model" : "Download Model"
    }

    var translationModelDownloadButtonTitle: String {
        guard let status = selectedTranslationModelStatus else { return "Download" }
        return status.installed ? "Update Model" : "Download Model"
    }


    var isModelActionRunning: Bool {
        isModelActionRunning(providerID: model.preferences.asrProvider.rawValue)
    }

    func isModelActionRunning(providerID: String) -> Bool {
        if model.activeLocalDownloads.contains(providerID) {
            return true
        }
        guard let download = model.modelDownloadStatus,
              download.providerID == providerID else {
            return false
        }
        return download.state == "queued" || download.state == "downloading"
    }

    var isTranslationModelActionRunning: Bool {
        guard let download = model.modelDownloadStatus else {
            return false
        }
        return download.providerID == model.selectedTranslationModelProviderID()
            && (download.state == "queued" || download.state == "downloading")
    }

    var isDiarizationModelActionRunning: Bool {
        guard let download = model.modelDownloadStatus,
              download.providerID == model.conversationDiarizationPrecision.providerID else {
            return false
        }
        return download.state == "queued" || download.state == "downloading"
    }


    func chooseDirectory(title: String, onSelect: @escaping (String) -> Void) {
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

enum SettingsTab: String, CaseIterable, Hashable, Identifiable {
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

