import AppKit
import Foundation
import OmniVoiceCore

struct EmberInfernoEnvironmentStatus: Equatable, Sendable {
    var fuegoDesktopAppPath: String?
    var emberAppPath: String?
    var emberEngineTokenPath: String?
    var fuegoRuntimeDetected: Bool = false

    // Live auto-discovery telemetry from local Ember Engine (`discovery.json` / `:8780`)
    var localEngineURL: String = EmberClient.defaultLocalEngineBaseURL
    var localEngineRunning: Bool = false
    var localEngineVersion: String?
    var cloudConnected: Bool = false
    var discoveredCloudURL: String?
    var executionMode: String?
    var connectedSurfaceLabels: [String] = []
    var omniVoiceLinked: Bool = false
    var discoverySource: String = "Default"

    var isLocalEmberEngineAvailable: Bool {
        localEngineRunning || emberAppPath != nil || emberEngineTokenPath != nil
    }

    var isEmberOrFuegoDetectedLocally: Bool {
        localEngineRunning || emberAppPath != nil || emberEngineTokenPath != nil || fuegoDesktopAppPath != nil || fuegoRuntimeDetected
    }

    var discoveredCloudHost: String? {
        guard let raw = discoveredCloudURL, let host = URL(string: raw)?.host, !host.isEmpty else {
            return nil
        }
        return host
    }
}

enum EmberSummonOutcome: Equatable, Sendable {
    case focusedStandaloneEmber
    case launchedStandaloneEmber
    case openedFuegoDesktop
    case openedRemoteURL(String)
    case notInstalled
}

enum EmberClientError: LocalizedError {
    case notConfigured
    case invalidEndpoint
    case httpError(Int, String)
    case turnFailed(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            "Install Ember.app for zero-config auto-discovery, or enter a remote Ember Server URL, Company ID, and Agent ID in Settings → AI → Ember Integration."
        case .invalidEndpoint:
            "Invalid Ember server URL. Check Settings → AI → Ember Integration."
        case .httpError(let code, let detail):
            code == 401 || code == 403
                ? "Ember authentication failed (HTTP \(code)). Add a valid Ember/Fuego API or session token in Settings → AI → Ember Integration."
                : "Ember returned HTTP \(code): \(detail)"
        case .turnFailed(let detail):
            "Ember turn failed: \(detail)"
        case .timedOut:
            "Ember did not reply within 90 seconds. Check Ember.app or your remote Ember server."
        }
    }
}

/// Async client & zero-config auto-discovery for Ember (local `ember-engine`, `discovery.json`,
/// Bonjour `_ember._tcp.`, and optional remote Fuego Cloud).
enum EmberClient {
    static let standaloneBundleIdentifier = "com.ember.standalone"
    static let standaloneExpandNotification = Notification.Name("com.ember.standalone.expand")
    static let defaultLocalEngineBaseURL = "http://127.0.0.1:8780"
    static let bonjourServiceType = "_ember._tcp."

    private final class DiscoveredEndpointCache: @unchecked Sendable {
        private let lock = NSLock()
        private var bonjourURL: String?

        func get() -> String? {
            lock.lock()
            defer { lock.unlock() }
            return bonjourURL
        }

        func set(_ url: String?) {
            lock.lock()
            bonjourURL = url
            lock.unlock()
        }
    }

    private static let bonjourCache = DiscoveredEndpointCache()

    static func postStandaloneEmberExpandSignal() {
        DistributedNotificationCenter.default().postNotificationName(
            standaloneExpandNotification,
            object: nil,
            userInfo: ["source": "omnicadence"],
            deliverImmediately: true
        )
    }

    /// Resolves local Ember endpoint & token path via the standard auto-discovery cascade:
    /// 1. `EMBER_ENGINE_URL` / `EMBER_ENGINE_TOKEN` env overrides
    /// 2. Standard discovery manifest (`~/Library/Application Support/Ember/discovery.json` or `~/.ember/discovery.json`)
    /// 3. Default local Ember Engine loopback endpoint (`http://127.0.0.1:8780`) + `engine-token`
    static func resolveDiscoveryDescriptor() -> (engineURL: String, tokenPath: String, source: String) {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let defaultTokenPath = "\(home)/Library/Application Support/Ember/engine-token"

        if let envURL = ProcessInfo.processInfo.environment["EMBER_ENGINE_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envURL.isEmpty {
            let trimmed = envURL.hasSuffix("/") ? String(envURL.dropLast()) : envURL
            let tokenPath = ProcessInfo.processInfo.environment["EMBER_ENGINE_TOKEN_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed, (tokenPath?.isEmpty == false ? tokenPath! : defaultTokenPath), "Environment")
        }

        let manifestCandidates = [
            "\(home)/Library/Application Support/Ember/discovery.json",
            "\(home)/.ember/discovery.json",
        ]
        for path in manifestCandidates where fm.fileExists(atPath: path) {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let rawURL = (json["engineUrl"] as? String)
                    ?? (json["engine_url"] as? String)
                    ?? (json["url"] as? String)
                if let rawURL, !rawURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
                    let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
                    let tokenPath = (json["tokenPath"] as? String)
                        ?? (json["token_path"] as? String)
                        ?? defaultTokenPath
                    return (normalized, tokenPath, "Discovery Manifest")
                }
            }
        }

        if let cachedBonjour = bonjourCache.get() {
            return (cachedBonjour, defaultTokenPath, "Bonjour (_ember._tcp)")
        }

        return (defaultLocalEngineBaseURL, defaultTokenPath, "Local Loopback (:8780)")
    }

    static var localEngineBaseURL: String {
        resolveDiscoveryDescriptor().engineURL
    }

    /// Fast synchronous filesystem + LaunchServices detection (used for quick UI checks).
    static func detectLocalInstallations() -> EmberInfernoEnvironmentStatus {
        let fm = FileManager.default
        let home = NSHomeDirectory()
        let descriptor = resolveDiscoveryDescriptor()

        let fuegoAppCandidates = [
            "\(home)/Applications/Fuego Desktop.app",
            "/Applications/Fuego Desktop.app",
        ]
        let fuegoApp = fuegoAppCandidates.first(where: { fm.fileExists(atPath: $0) })

        let emberAppCandidates = [
            "\(home)/Applications/Ember.app",
            "/Applications/Ember.app",
        ]
        let emberApp = emberAppCandidates.first(where: { fm.fileExists(atPath: $0) })
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: standaloneBundleIdentifier)?.path

        let engineTokenPath = fm.fileExists(atPath: descriptor.tokenPath) ? descriptor.tokenPath : nil
        let fuegoSupportDir = "\(home)/Library/Application Support/Fuego"
        let fuegoRuntime = fm.fileExists(atPath: fuegoSupportDir)

        var discoveredCloudURL: String?
        let cloudConfigPath = "\(home)/Library/Application Support/Ember/fuego-cloud.json"
        if let data = try? Data(contentsOf: URL(fileURLWithPath: cloudConfigPath)),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let raw = (json["serverUrl"] as? String) ?? (json["server_url"] as? String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                discoveredCloudURL = trimmed
            }
        }

        return EmberInfernoEnvironmentStatus(
            fuegoDesktopAppPath: fuegoApp,
            emberAppPath: emberApp,
            emberEngineTokenPath: engineTokenPath,
            fuegoRuntimeDetected: fuegoRuntime,
            localEngineURL: descriptor.engineURL,
            discoveredCloudURL: discoveredCloudURL,
            discoverySource: descriptor.source
        )
    }

    /// Full async Ember auto-discovery: combines filesystem/manifest detection with live
    /// `/health` and authenticated `/api/ember/status` probes against local `ember-engine`.
    /// Bonjour mDNS scanning (`_ember._tcp.`) is strictly opt-in (`allowBonjour: true`) so
    /// app startup never triggers an unexpected macOS Local Network TCC prompt.
    static func discoverEnvironment(allowBonjour: Bool = false) async -> EmberInfernoEnvironmentStatus {
        var status = detectLocalInstallations()

        // Probe resolved local/manifest endpoint first
        if let probed = await probeHealth(baseURL: status.localEngineURL) {
            status.localEngineRunning = true
            status.localEngineVersion = probed.version
        } else if allowBonjour {
            // Clear stale Bonjour cache and try live Bonjour `_ember._tcp.` discovery
            bonjourCache.set(nil)
            if let bonjour = await EmberBonjourScanner.discoverFirst(serviceType: bonjourServiceType, timeoutSeconds: 1.2),
               let probed = await probeHealth(baseURL: bonjour.baseURL) {
                bonjourCache.set(bonjour.baseURL)
                status.localEngineURL = bonjour.baseURL
                status.discoverySource = "Bonjour (\(bonjour.serviceName))"
                status.localEngineRunning = true
                status.localEngineVersion = probed.version
            }
        }

        let baseURL = status.localEngineURL
        if status.localEngineRunning,
           let token = readLocalEngineToken(),
           let statusURL = URL(string: "\(baseURL)/api/ember/status"),
           let (data, http) = try? await performLocalEngineRequest(
               url: statusURL,
               method: "GET",
               body: nil,
               engineToken: token,
               timeoutSeconds: 1.5
           ),
           (200...299).contains(http.statusCode),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            status.cloudConnected = (root["cloudConnected"] as? Bool) == true
            if let serverURL = (root["serverUrl"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !serverURL.isEmpty {
                status.discoveredCloudURL = serverURL
            }
            status.executionMode = root["executionMode"] as? String
            status.omniVoiceLinked = (root["omniVoiceRunning"] as? Bool) == true
            if let surfaces = root["surfaces"] as? [[String: Any]] {
                status.connectedSurfaceLabels = surfaces.compactMap {
                    ($0["label"] as? String) ?? ($0["id"] as? String)
                }
            }
        }

        return status
    }

    private static func probeHealth(baseURL: String) async -> (version: String?, activeSurfaces: Int?)? {
        guard let healthURL = URL(string: "\(baseURL)/health") else { return nil }
        var request = URLRequest(url: healthURL)
        request.timeoutInterval = 1.0
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return nil
        }
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (json["version"] as? String, json["activeSurfaces"] as? Int)
    }

    static func readLocalEngineToken() -> String? {
        if let envToken = ProcessInfo.processInfo.environment["EMBER_ENGINE_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envToken.isEmpty {
            return envToken
        }
        let descriptor = resolveDiscoveryDescriptor()
        let tokenURL = URL(fileURLWithPath: descriptor.tokenPath)
        guard let raw = try? String(contentsOf: tokenURL, encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func isLocalEngineHealthy() async -> Bool {
        guard let url = URL(string: "\(localEngineBaseURL)/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 0.8
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else {
            return false
        }
        return (200...299).contains(http.statusCode)
    }

    static func waitForLocalEngine(timeoutSeconds: Double = 6.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if await isLocalEngineHealthy() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return await isLocalEngineHealthy()
    }

    static func fetchVoicePersona() async -> EmberVoicePersona? {
        guard let token = readLocalEngineToken(),
              let url = URL(string: "\(localEngineBaseURL)/api/ember/voice-persona") else {
            return nil
        }
        guard let (data, http) = try? await performLocalEngineRequest(
            url: url,
            method: "GET",
            body: nil,
            engineToken: token,
            timeoutSeconds: 2.0
        ), (200...299).contains(http.statusCode) else {
            return nil
        }
        return try? JSONDecoder().decode(EmberVoicePersona.self, from: data)
    }

    @discardableResult
    static func pushVoicePersona(_ persona: EmberVoicePersona) async -> Bool {
        guard let token = readLocalEngineToken(),
              let url = URL(string: "\(localEngineBaseURL)/api/ember/voice-persona"),
              let body = try? JSONEncoder().encode(persona) else {
            return false
        }
        guard let (_, http) = try? await performLocalEngineRequest(
            url: url,
            method: "PUT",
            body: body,
            engineToken: token,
            timeoutSeconds: 2.0
        ) else {
            return false
        }
        return (200...299).contains(http.statusCode)
    }

    /// Brings up or launches standalone `Ember.app` (`com.ember.standalone`),
    /// falling back to `Fuego Desktop.app` or a configured remote Ember URL.
    @MainActor
    static func summonEmberApp(config: EmberDelegationConfiguration) async -> EmberSummonOutcome {
        let env = detectLocalInstallations()
        let openConfig = NSWorkspace.OpenConfiguration()
        openConfig.activates = true

        // 1. Focus already-running standalone Ember.app (bringing it forward across Spaces
        //    and expanding out of docked notch-pill mode into focused chat input)
        if let running = NSWorkspace.shared.runningApplications.first(where: {
            $0.bundleIdentifier == standaloneBundleIdentifier
                || ($0.activationPolicy == .regular && ($0.localizedName ?? "").lowercased() == "ember")
        }) {
            postStandaloneEmberExpandSignal()
            running.activate(options: [.activateAllWindows])
            if let openURL = URL(string: "ember://open") {
                NSWorkspace.shared.open(openURL)
            } else if let bundleURL = running.bundleURL ?? env.emberAppPath.map({ URL(fileURLWithPath: $0) }) {
                _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: openConfig)
            }
            return .focusedStandaloneEmber
        }

        // 2. Launch standalone Ember.app (which also auto-starts local ember-engine :8780)
        if let appPath = env.emberAppPath {
            let url = URL(fileURLWithPath: appPath)
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: openConfig)
            postStandaloneEmberExpandSignal()
            return .launchedStandaloneEmber
        }

        // 3. Fallback: Fuego Desktop.app
        if let fuegoPath = env.fuegoDesktopAppPath {
            let url = URL(fileURLWithPath: fuegoPath)
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: openConfig)
            return .openedFuegoDesktop
        }

        // 4. Fallback: configured remote Ember server URL
        if config.isConfigured, let remoteURL = URL(string: config.trimmedServerURL) {
            NSWorkspace.shared.open(remoteURL)
            return .openedRemoteURL(config.trimmedServerURL)
        }

        return .notInstalled
    }

    static func testConnection(
        config: EmberDelegationConfiguration,
        apiToken: String
    ) async throws -> String {
        if await isLocalEngineHealthy(), let localToken = readLocalEngineToken() {
            if let statusURL = URL(string: "\(localEngineBaseURL)/api/ember/status") {
                let (data, http) = try await performLocalEngineRequest(
                    url: statusURL,
                    method: "GET",
                    body: nil,
                    engineToken: localToken
                )
                if (200...299).contains(http.statusCode),
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let cloudLinked = (root["cloudConnected"] as? Bool) == true
                    return cloudLinked
                        ? "Connected to Local Ember Engine (127.0.0.1:8780 · Cloud linked)"
                        : "Connected to Local Ember Engine (127.0.0.1:8780 · Local mode)"
                }
            }
            return "Connected to Local Ember Engine (127.0.0.1:8780)"
        }

        guard let url = config.conversationEndpointURL else {
            let env = detectLocalInstallations()
            if env.emberAppPath != nil {
                return "Ember.app installed — say “call ember” or click Open Ember to start its local engine"
            }
            throw EmberClientError.notConfigured
        }
        let (data, http) = try await performRequest(url: url, method: "GET", body: nil, apiToken: apiToken)
        guard (200...299).contains(http.statusCode) else {
            let preview = String(data: data.prefix(220), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw EmberClientError.httpError(http.statusCode, preview)
        }
        if let snapshot = EmberResponseParser.parseSnapshot(from: data) {
            return "Connected to Ember · \(snapshot.messages.count) messages in conversation"
        }
        return "Connected to Ember (\(url.host ?? "server"))"
    }

    /// Sends a prompt to local `ember-engine :8780` (`POST /api/ember/chat`) if running
    /// (or launches standalone `Ember.app` when no remote server is configured),
    /// otherwise sends to Fuego Cloud Ember (`POST /api/companies/:companyId/ember/:agentId/messages`).
    static func sendMessage(
        prompt: String,
        config: EmberDelegationConfiguration,
        apiToken: String,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        // 1. Prefer running local ember-engine :8780 for instant zero-config integration
        if await isLocalEngineHealthy(), let localToken = readLocalEngineToken() {
            return try await sendToLocalEngine(prompt: prompt, engineToken: localToken, onStatus: onStatus)
        }

        // 2. If remote Fuego isn't configured but standalone Ember.app is installed, launch it and use local engine
        if !config.isConfigured {
            let env = detectLocalInstallations()
            if env.emberAppPath != nil {
                onStatus?("Starting Ember…")
                _ = await summonEmberApp(config: config)
                if await waitForLocalEngine(timeoutSeconds: 6.0), let localToken = readLocalEngineToken() {
                    return try await sendToLocalEngine(prompt: prompt, engineToken: localToken, onStatus: onStatus)
                }
            }
        }

        guard let messagesURL = config.messagesEndpointURL else {
            throw EmberClientError.notConfigured
        }

        // Capture existing message IDs before posting so we only match the newly generated reply.
        var baselineIDs = Set<String>()
        if let conversationURL = config.conversationEndpointURL,
           let (baselineData, baselineHTTP) = try? await performRequest(url: conversationURL, method: "GET", body: nil, apiToken: apiToken),
           (200...299).contains(baselineHTTP.statusCode),
           let baseline = EmberResponseParser.parseSnapshot(from: baselineData) {
            baselineIDs = Set(baseline.messages.map(\.id))
        }

        let clampedBody = EmberDelegationConfiguration.clampedMessageBody(prompt)
        let requestPayload: [String: Any] = [
            "body": clampedBody,
            "clientRequestId": UUID().uuidString.lowercased(),
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: requestPayload)

        onStatus?("Sending to Ember…")
        let (postData, postHTTP) = try await performRequest(
            url: messagesURL,
            method: "POST",
            body: jsonData,
            apiToken: apiToken
        )
        guard (200...299).contains(postHTTP.statusCode) else {
            let preview = String(data: postData.prefix(220), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: postHTTP.statusCode)
            throw EmberClientError.httpError(postHTTP.statusCode, preview)
        }

        // If the endpoint returned a synchronous reply directly, use it immediately.
        if let immediate = EmberResponseParser.parseImmediateReply(from: postData) {
            return immediate
        }
        if let snapshot = EmberResponseParser.parseSnapshot(from: postData),
           let reply = snapshot.newestAssistantReply(excludingIDs: baselineIDs) {
            return reply.body
        }

        guard let pollURL = config.conversationEndpointURL else {
            throw EmberClientError.timedOut
        }

        onStatus?("Ember is thinking…")
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(1_200))
            try Task.checkCancellation()

            let (pollData, pollHTTP) = try await performRequest(
                url: pollURL,
                method: "GET",
                body: nil,
                apiToken: apiToken
            )
            guard (200...299).contains(pollHTTP.statusCode) else {
                let preview = String(data: pollData.prefix(220), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: pollHTTP.statusCode)
                throw EmberClientError.httpError(pollHTTP.statusCode, preview)
            }
            guard let snapshot = EmberResponseParser.parseSnapshot(from: pollData) else { continue }
            if let reply = snapshot.newestAssistantReply(excludingIDs: baselineIDs) {
                return reply.body
            }
            if let turnError = snapshot.activeTurnError, !snapshot.hasActiveTurn {
                throw EmberClientError.turnFailed(turnError)
            }
        }

        throw EmberClientError.timedOut
    }

    // MARK: - Local Ember Engine (:8780)

    static func sendToLocalEngine(
        prompt: String,
        engineToken: String,
        onStatus: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        guard let chatURL = URL(string: "\(localEngineBaseURL)/api/ember/chat") else {
            throw EmberClientError.invalidEndpoint
        }
        let clamped = EmberDelegationConfiguration.clampedMessageBody(prompt)
        let payload: [String: Any] = [
            "text": clamped,
            "source": "omnivoice",
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        onStatus?("Sending to Ember…")
        let (data, http) = try await performLocalEngineRequest(
            url: chatURL,
            method: "POST",
            body: body,
            engineToken: engineToken,
            timeoutSeconds: 60
        )
        guard (200...299).contains(http.statusCode) else {
            let preview = String(data: data.prefix(220), encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw EmberClientError.httpError(http.statusCode, preview)
        }
        if let err = EmberResponseParser.parseError(from: data) {
            if err.lowercased().contains("error sending request for url") {
                throw EmberClientError.turnFailed("Local ember-engine timed out or failed contacting its Ember server (\(err)). EmberEngine's HTTP client currently uses a 6-second timeout on chat requests.")
            }
            throw EmberClientError.turnFailed(err)
        }
        if let reply = EmberResponseParser.parseImmediateReply(from: data) {
            return reply
        }
        if let snapshot = EmberResponseParser.parseSnapshot(from: data),
           let latest = snapshot.messages.last(where: { $0.isAssistant }) {
            return latest.body
        }
        return "Message delivered to Ember."
    }

    private static func performLocalEngineRequest(
        url: URL,
        method: String,
        body: Data?,
        engineToken: String,
        timeoutSeconds: TimeInterval = 15
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(engineToken, forHTTPHeaderField: "X-Ember-Engine-Token")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw EmberClientError.invalidEndpoint
        }
        return (data, http)
    }

    // MARK: - Networking & Subprocess Helpers

    private static func performRequest(
        url: URL,
        method: String,
        body: Data?,
        apiToken: String
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let cleanedToken = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedToken.isEmpty {
            if cleanedToken.contains("=") && !cleanedToken.lowercased().hasPrefix("bearer ") {
                request.setValue(cleanedToken, forHTTPHeaderField: "Cookie")
            } else {
                let value = cleanedToken.lowercased().hasPrefix("bearer ") ? cleanedToken : "Bearer \(cleanedToken)"
                request.setValue(value, forHTTPHeaderField: "Authorization")
            }
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw EmberClientError.invalidEndpoint
        }
        return (data, http)
    }
}

/// Lightweight Bonjour mDNS scanner for `_ember._tcp.` services on local/LAN networks.
private final class EmberBonjourScanner: NSObject, NetServiceBrowserDelegate, NetServiceDelegate, @unchecked Sendable {
    struct Match: Sendable {
        let baseURL: String
        let serviceName: String
    }

    private let browser = NetServiceBrowser()
    private var pendingServices: [NetService] = []
    private var continuation: CheckedContinuation<Match?, Never>?
    private var finished = false
    private var timeoutWorkItem: DispatchWorkItem?
    /// Strongly retains the scanner across async NetServiceBrowser delegate callbacks
    /// until `finish(with:)` runs (since `NetServiceBrowser.delegate` is weak).
    private var selfRetain: EmberBonjourScanner?

    static func discoverFirst(serviceType: String, timeoutSeconds: Double = 1.2) async -> Match? {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                let scanner = EmberBonjourScanner()
                scanner.start(serviceType: serviceType, timeoutSeconds: timeoutSeconds, continuation: cont)
            }
        }
    }

    private func start(serviceType: String, timeoutSeconds: Double, continuation: CheckedContinuation<Match?, Never>) {
        self.continuation = continuation
        self.selfRetain = self
        browser.delegate = self
        browser.searchForServices(ofType: serviceType, inDomain: "local.")

        let work = DispatchWorkItem { [weak self] in
            self?.finish(with: nil)
        }
        timeoutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: work)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard !finished else { return }
        pendingServices.append(service)
        service.delegate = self
        service.resolve(withTimeout: 1.0)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard !finished else { return }
        let rawHost = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")) ?? ""
        guard !rawHost.isEmpty, sender.port > 0 else { return }
        finish(with: Match(baseURL: "http://\(rawHost):\(sender.port)", serviceName: sender.name))
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        finish(with: nil)
    }

    private func finish(with match: Match?) {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        browser.stop()
        browser.delegate = nil
        for service in pendingServices {
            service.stop()
            service.delegate = nil
        }
        pendingServices.removeAll()
        let cont = continuation
        continuation = nil
        selfRetain = nil
        cont?.resume(returning: match)
    }
}
