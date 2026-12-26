import AppKit
import Foundation
import OmniVoiceCore

/// Ember integration on AppModel:
/// zero-config auto-discovery of local Ember Engine (`discovery.json` / `127.0.0.1:8780`)
/// and optional remote Fuego Cloud fallback, Keychain token storage, and Ask AI delegation.
extension AppModel {
    var effectiveEmberAPIToken: String {
        let direct = emberAPIToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty { return direct }
        for envKey in ["EMBER_API_TOKEN", "FUEGO_API_TOKEN"] {
            if let value = ProcessInfo.processInfo.environment[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return ""
    }

    /// True when the user turned on Ember delegation for Ask AI AND either standalone Ember.app
    /// (local `ember-engine`) or a remote Ember endpoint is available.
    var isEmberDelegationActive: Bool {
        preferences.emberDelegation.enabled && isEmberBackendReady
    }

    var isEmberBackendReady: Bool {
        preferences.emberDelegation.isConfigured || emberInfernoEnvironment.isLocalEmberEngineAvailable
    }

    var emberStatusSummary: String {
        if preferences.emberDelegation.enabled {
            if emberInfernoEnvironment.localEngineRunning {
                return emberInfernoEnvironment.cloudConnected
                    ? "Delegating Ask AI → Ember (Local + Cloud)"
                    : "Delegating Ask AI → Ember (Local)"
            }
            if emberInfernoEnvironment.isLocalEmberEngineAvailable && !preferences.emberDelegation.isConfigured {
                return "Delegating Ask AI → Ember (Auto-Launch)"
            }
            return isEmberBackendReady
                ? "Delegating Ask AI → Ember (Remote)"
                : "Ember on — install Ember.app or set Remote Server"
        }
        if emberInfernoEnvironment.localEngineRunning {
            return emberInfernoEnvironment.cloudConnected
                ? "Ember Online · Cloud Linked"
                : "Ember Online · Standby"
        }
        if emberInfernoEnvironment.emberAppPath != nil {
            return "Ember.app Installed · Standby"
        }
        return "Not Detected (OmniCadence handles Ask AI)"
    }

    func refreshEmberInfernoEnvironment() async {
        let envStatus = await EmberClient.discoverEnvironment()
        emberInfernoEnvironment = envStatus
        await loadAndSyncEmberVoicePersona()
    }

    @MainActor
    func loadAndSyncEmberVoicePersona() async {
        guard !isSyncingEmberVoicePersona else { return }
        isSyncingEmberVoicePersona = true
        defer { isSyncingEmberVoicePersona = false }

        let local = (try? await engineClient.emberVoicePersona()) ?? emberVoicePersona
        let remote = emberInfernoEnvironment.localEngineRunning
            ? await EmberClient.fetchVoicePersona()
            : nil

        let (winner, source) = EmberVoicePersona.reconcile(local: local, remote: remote)
        emberVoicePersona = winner

        if source == "remote", remote != local {
            if let saved = try? await engineClient.saveEmberVoicePersona(winner) {
                emberVoicePersona = saved
            }
        }

        if let remote {
            if source == "local" && local != remote {
                let pushed = await EmberClient.pushVoicePersona(winner)
                emberVoiceSyncedWithEmber = pushed
                emberVoiceSyncStatus = pushed
                    ? "Synced with Ember"
                    : "Cached locally · sync pending"
            } else {
                emberVoiceSyncedWithEmber = true
                emberVoiceSyncStatus = "Synced with Ember"
            }
        } else {
            emberVoiceSyncedWithEmber = false
            emberVoiceSyncStatus = emberInfernoEnvironment.emberAppPath != nil
                ? "Cached locally · syncs when Ember starts"
                : "Local Ember Voice Cache (Ember offline)"
        }
    }

    @MainActor
    func saveEmberVoicePersona(_ updated: EmberVoicePersona) async {
        var next = updated
        next.personaId = "ember"
        next.syncSource = "omnivoice"
        next.updatedAt = ISO8601DateFormatter().string(from: Date())
        emberVoicePersona = next

        do {
            let saved = try await engineClient.saveEmberVoicePersona(next)
            emberVoicePersona = saved
        } catch {
            emberVoiceSyncStatus = "Failed updating local engine cache"
            return
        }

        if emberInfernoEnvironment.localEngineRunning {
            let pushed = await EmberClient.pushVoicePersona(emberVoicePersona)
            emberVoiceSyncedWithEmber = pushed
            emberVoiceSyncStatus = pushed
                ? "Synced with Ember"
                : "Cached locally · Ember mirror pending"
        } else {
            emberVoiceSyncedWithEmber = false
            emberVoiceSyncStatus = "Cached locally · syncs when Ember connects"
        }
        statusText = "Saved Ember voice persona (\(emberVoicePersona.presetKind.displayName))"
    }

    @MainActor
    func applyEmberVoicePreset(_ preset: EmberVoicePreset) async {
        var next = emberVoicePersona
        next.applyPreset(preset)
        await saveEmberVoicePersona(next)
    }

    @MainActor
    func previewEmberVoicePersona(sampleText: String? = nil) async {
        var next = emberVoicePersona
        next.personaId = "ember"
        _ = try? await engineClient.saveEmberVoicePersona(next)
        let text = sampleText?.trimmingCharacters(in: .whitespacesAndNewlines)
        let line: String
        if let text, !text.isEmpty {
            line = text
        } else if emberVoicePersona.locale.lowercased().hasPrefix("en-gb") {
            line = "Right then, Ember's local voice is tuned and ready whenever you are."
        } else {
            line = "Hey, Ember's voice is tuned and running locally right here on your Mac."
        }
        OmniVoiceSpeaker.shared.speak(
            line,
            engineClient: engineClient,
            preferLfm3: isLfm3AudioInstalled,
            language: emberVoicePersona.locale,
            voice: emberVoicePersona.voice,
            audioTemperature: emberVoicePersona.audioTemperature,
            audioRepetitionPenalty: emberVoicePersona.audioRepetitionPenalty
        )
        statusText = isLfm3AudioInstalled
            ? "Previewing Ember (24 kHz LFM3)"
            : "Previewing with system voice (install LFM3 for neural voice)"
    }

    func setEmberDelegationEnabled(_ enabled: Bool) {
        guard preferences.emberDelegation.enabled != enabled else { return }
        preferences.emberDelegation.enabled = enabled
        _ = persistPreferences()
        onCustomAgentsChanged?(preferences.customAgents)
        statusText = enabled
            ? (isEmberBackendReady
                ? "Ask AI delegated to Ember (Command Mode stays OmniCadence)"
                : "Ember delegation enabled — install Ember.app or finish setup in Settings → AI")
            : "Ask AI handled by OmniCadence (\(resolvedUnifiedAILabel))"
    }

    func setEmberServerURL(_ url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preferences.emberDelegation.serverURL != trimmed else { return }
        preferences.emberDelegation.serverURL = trimmed
        emberConnectionStatus = nil
        _ = persistPreferences()
        onCustomAgentsChanged?(preferences.customAgents)
    }

    func setEmberCompanyID(_ companyID: String) {
        let trimmed = companyID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preferences.emberDelegation.companyID != trimmed else { return }
        preferences.emberDelegation.companyID = trimmed
        emberConnectionStatus = nil
        _ = persistPreferences()
        onCustomAgentsChanged?(preferences.customAgents)
    }

    func setEmberAgentID(_ agentID: String) {
        let trimmed = agentID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard preferences.emberDelegation.agentID != trimmed else { return }
        preferences.emberDelegation.agentID = trimmed
        emberConnectionStatus = nil
        _ = persistPreferences()
        onCustomAgentsChanged?(preferences.customAgents)
    }

    func setEmberAPIToken(_ token: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard emberAPIToken != trimmed else { return }
        emberAPIToken = trimmed
        emberConnectionStatus = nil
        _ = llmSecretStore.setValue(trimmed, provider: Self.emberSecretProviderID, field: .apiKey)
    }

    func testEmberConnection() async {
        await refreshEmberInfernoEnvironment()
        guard isEmberBackendReady else {
            emberConnectionStatus = "Ember was not detected locally. Install Ember.app or enter a remote Ember server below."
            return
        }
        isTestingEmberConnection = true
        emberConnectionStatus = "Connecting to Ember…"
        defer { isTestingEmberConnection = false }

        do {
            let summary = try await EmberClient.testConnection(
                config: preferences.emberDelegation,
                apiToken: effectiveEmberAPIToken
            )
            emberConnectionStatus = summary
        } catch {
            emberConnectionStatus = error.localizedDescription
        }
    }

    /// Summons (focuses or launches) the standalone Ember agent (`Ember.app`),
    /// optionally forwarding an immediate spoken message to `ember-engine :8780` or remote Ember.
    @discardableResult
    func summonEmber(initialMessage: String? = nil) async -> String {
        let outcome = await EmberClient.summonEmberApp(config: preferences.emberDelegation)
        await refreshEmberInfernoEnvironment()

        let baseSummary: String
        switch outcome {
        case .focusedStandaloneEmber:
            baseSummary = "Ember is ready"
        case .launchedStandaloneEmber:
            baseSummary = "Opened Ember"
        case .openedFuegoDesktop:
            baseSummary = "Opened Fuego Desktop"
        case .openedRemoteURL:
            baseSummary = "Opened Ember in browser"
        case .notInstalled:
            statusText = "Ember isn't installed on this Mac"
            return "Ember isn't installed — install Ember.app or set Ember Server URL in Settings → AI"
        }

        let cleanedMessage = initialMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanedMessage.isEmpty else {
            statusText = baseSummary
            return baseSummary
        }

        // Wait briefly for local ember-engine (:8780) if Ember.app just cold-started, then send the spoken prompt.
        let config = preferences.emberDelegation
        let token = effectiveEmberAPIToken
        Task.detached(priority: .userInitiated) {
            if outcome == .launchedStandaloneEmber {
                _ = await EmberClient.waitForLocalEngine(timeoutSeconds: 6.0)
            }
            _ = try? await EmberClient.sendMessage(
                prompt: cleanedMessage,
                config: config,
                apiToken: token
            )
        }
        let sentSummary = "Sent to Ember: “\(String(cleanedMessage.prefix(64)))”"
        statusText = sentSummary
        return sentSummary
    }

    func openEmberOrFuegoDesktop() {
        Task { @MainActor in
            _ = await summonEmber(initialMessage: nil)
        }
    }
}
