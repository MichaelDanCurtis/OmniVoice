import AppKit
import SwiftUI
import OmniVoiceCore

extension SettingsView {
    var accountSection: some View {
        overviewCard("Account", systemImage: "person.crop.circle") {
            AccountSettingsSection(model: model, entitlement: model.entitlement)
        }
    }

    @ViewBuilder
    var firstRunSetupSection: some View {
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
    var statusSection: some View {
        SettingsOverviewView(
            model: model,
            selectedProviderStatus: selectedProviderStatus,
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
    var startupPreflightSection: some View {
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
    var storageSection: some View {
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

    func startupCheckRow(_ check: StartupCheckItem) -> some View {
        setupChecklistRow(title: check.title, detail: check.detail, state: check.state)
    }

    func setupChecklistRow(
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

    func startupChecksContainAction(_ action: StartupCheckAction) -> Bool {
        model.startupChecks.contains { $0.action == action }
    }

    func openMicrophoneSettings() {
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        ) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    func startupCheckIcon(for state: StartupCheckState) -> String {
        switch state {
        case .checking: "clock"
        case .passed: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .failed: "xmark.octagon.fill"
        }
    }

    func startupCheckColor(for state: StartupCheckState) -> Color {
        switch state {
        case .checking: .secondary
        case .passed: .green
        case .warning: .orange
        case .failed: .red
        }
    }


    @ViewBuilder
    var selectedProviderRecoveryCard: some View {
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


    @ViewBuilder
    var providerRecoveryActions: some View {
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
        }
    }


    @ViewBuilder
    var testSection: some View {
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

}

/// Account + subscription section. Observes the `EntitlementService` directly so the
/// status label updates as the entitlement refreshes.
struct AccountSettingsSection: View {
    @Bindable var model: AppModel
    @ObservedObject var entitlement: EntitlementService

    var body: some View {
        let isAuthConfigured = WorkerConfig.baseURL != nil
        VStack(alignment: .leading, spacing: 10) {
            if isAuthConfigured {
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
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("On-Device Edition")
                            .font(.callout.weight(.semibold))
                        Text("All local dictation, offline 2-track meetings, and BYOK cloud providers are unlocked with no account required.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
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
