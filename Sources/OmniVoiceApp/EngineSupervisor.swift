import AppKit
import Darwin
import Foundation
import OmniVoiceCore

enum EngineStartResult {
    case alreadyOnline
    case started
    case stillStarting(logPath: String)
    case unavailable(String)
    case failed(String)

    var detail: String {
        switch self {
        case .alreadyOnline:
            "Engine online"
        case .started:
            "Engine started"
        case .stillStarting(let logPath):
            "Engine is starting. Log: \(logPath)"
        case .unavailable(let message), .failed(let message):
            message
        }
    }
}

@MainActor
final class EngineSupervisor {
    static let shared = EngineSupervisor()

    private let engineClient = EngineClient()
    private var process: Process?
    private var didAttemptStart = false
    private var intentionalStop = false
    private var recentRestartTimestamps: [Date] = []
    private var watchdogTask: Task<Void, Never>?
    private var isSystemAsleep = false
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    var preferredBackendMode: EngineBackendMode = .auto
    var selectedASRProvider: ASRProviderKind = .parakeetCoreMLANE
    var voiceBridgeCredentials: (url: String, token: String)?
    var onEngineBecameOnline: (() -> Void)?
    private(set) var activeBackendMode: EngineBackendMode = .rustNative

    var isUsingRustBackend: Bool {
        activeBackendMode == .rustNative
    }

    var isRustBinaryAvailable: Bool {
        rustEngineBinaryURL() != nil
    }

    var isPythonLauncherAvailable: Bool {
        engineLauncherURL() != nil
    }

    var activeBackendLabel: String {
        switch activeBackendMode {
        case .rustNative:
            "Rust Native (CoreML ANE)"
        case .auto, .pythonLegacy:
            shouldPreferRustEngine() ? "Rust Native (CoreML ANE)" : "Python Legacy (MLX)"
        }
    }

    func shouldPreferRustEngine() -> Bool {
        switch preferredBackendMode {
        case .rustNative:
            return true
        case .pythonLegacy:
            return false
        case .auto:
            return isRustBinaryAvailable && (!selectedASRProvider.requiresPythonLegacyRuntime || !isPythonLauncherAvailable)
        }
    }

    func startIfNeeded(healthAttempts: Int = 60) async -> EngineStartResult {
        ensureSleepObservers()
        if await isHealthy() {
            // If an external listener is running from a removable /Volumes/ drive while we have
            // an internal bundled binary, replace it so external-drive sleep can't hang :8765.
            if process == nil,
               let bundled = Bundle.main.resourceURL?.appending(path: "Engine/omnivoice-engine"),
               FileManager.default.isExecutableFile(atPath: bundled.path),
               !bundled.path.hasPrefix("/Volumes/"),
               listeningEngineCommands().contains(where: { $0.contains("/Volumes/") }) {
                return await restart(forceExternal: true, healthAttempts: healthAttempts)
            }
            startWatchdog()
            onEngineBecameOnline?()
            return .alreadyOnline
        }

        if process?.isRunning == true {
            let result = await waitForHealth(attempts: healthAttempts)
            if case .started = result {
                startWatchdog()
                onEngineBecameOnline?()
            }
            return result
        }

        // If a deadlocked external listener is holding :8765 and failing /health, reap it before spawning.
        if !listeningEnginePIDs().isEmpty {
            await terminateExternalEngineListeners()
        }

        guard !didAttemptStart else {
            return .unavailable("Engine is offline. Use the dashboard or relaunch OmniCadence after checking the engine log.")
        }
        didAttemptStart = true
        intentionalStop = false

        if shouldPreferRustEngine() {
            if let rustURL = rustEngineBinaryURL() {
                do {
                    try launchRustEngine(using: rustURL)
                    activeBackendMode = .rustNative
                    let result = await waitForHealth(attempts: healthAttempts)
                    if case .started = result {
                        startWatchdog()
                        onEngineBecameOnline?()
                    }
                    return result
                } catch {
                    didAttemptStart = false
                    return .failed("Rust engine launch failed: \(error.localizedDescription)")
                }
            }
            if preferredBackendMode == .rustNative {
                didAttemptStart = false
                return .unavailable("Rust omnivoice-engine binary not found. Build core-rs or switch Engine Runtime to Auto.")
            }
        }

        guard let launcherURL = engineLauncherURL() else {
            didAttemptStart = false
            return .unavailable("Bundled engine launcher was not found.")
        }

        do {
            try launchEngine(using: launcherURL)
            activeBackendMode = .pythonLegacy
        } catch {
            didAttemptStart = false
            return .failed("Engine launch failed: \(error.localizedDescription)")
        }

        let result = await waitForHealth(attempts: healthAttempts)
        if case .started = result {
            startWatchdog()
            onEngineBecameOnline?()
        }
        return result
    }

    func stopStartedProcess() {
        intentionalStop = true
        watchdogTask?.cancel()
        watchdogTask = nil
        guard let process, process.isRunning else { return }
        let pid = process.processIdentifier
        process.terminate()
        // Escalate to SIGKILL on a short background delay if SIGTERM is ignored (e.g., stuck FDs).
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0) {
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
    }

    func restart(forceExternal: Bool = false, healthAttempts: Int = 60) async -> EngineStartResult {
        intentionalStop = true
        didAttemptStart = false

        if let process, process.isRunning {
            let pid = process.processIdentifier
            process.terminate()
            for _ in 0..<20 where process.isRunning {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if process.isRunning {
                kill(pid, SIGKILL)
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
        if forceExternal {
            await terminateExternalEngineListeners()
        }
        process = nil

        return await startIfNeeded(healthAttempts: healthAttempts)
    }

    func installCanaryRuntime() async -> EngineStartResult {
        do {
            let supportURL = try applicationSupportURL()
            let runtimeURL = supportURL.appending(path: "engine-runtimes", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: runtimeURL, withIntermediateDirectories: true)
            FileManager.default.createFile(
                atPath: runtimeURL.appending(path: "canary-asr.enabled").path,
                contents: Data("1\n".utf8)
            )
        } catch {
            return .failed("Could not enable Canary runtime install: \(error.localizedDescription)")
        }

        return await restart(forceExternal: true, healthAttempts: 900)
    }

    private func prepareLaunchContext(engineLabel: String) throws -> (FileHandle, [String: String]) {
        let supportURL = try applicationSupportURL()
        let modelRoot = supportURL.appending(path: "models", directoryHint: .isDirectory)
        let dataURL = supportURL.appending(path: "engine-data", directoryHint: .isDirectory)
        let logURL = supportURL.appending(path: "engine.log")

        try FileManager.default.createDirectory(at: modelRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dataURL, withIntermediateDirectories: true)
        // Rotate engine.log when > 5 MB so it never balloons to tens of MB on disk.
        if let attrs = try? FileManager.default.attributesOfItem(atPath: logURL.path),
           let size = attrs[.size] as? UInt64, size > 5 * 1024 * 1024 {
            let rotated = supportURL.appending(path: "engine.log.1")
            try? FileManager.default.removeItem(at: rotated)
            try? FileManager.default.moveItem(at: logURL, to: rotated)
        }
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }

        let logHandle = try FileHandle(forWritingTo: logURL)
        try logHandle.seekToEnd()
        logHandle.write(Data("\n--- OmniCadence \(engineLabel) launch \(Date()) ---\n".utf8))

        let engineToken = EngineAuthTokenStore.generateToken()
        EngineAuthTokenStore.shared.token = engineToken
        publishDiscoveryManifest(supportURL: supportURL, token: engineToken, port: 8765)

        var environment = ProcessInfo.processInfo.environment
        environment[EngineAuthTokenStore.environmentKey] = engineToken
        if let bridge = voiceBridgeCredentials {
            environment["OMNIVOICE_SWIFT_BRIDGE_URL"] = bridge.url
            environment["OMNIVOICE_SWIFT_BRIDGE_TOKEN"] = bridge.token
        }
        environment["OMNIVOICE_APP_SUPPORT_DIR"] = supportURL.path
        environment["OMNIVOICE_MODEL_ROOT"] = modelRoot.path
        environment["OMNIVOICE_PARAKEET_MODEL_DIR"] = modelRoot.appending(path: "parakeet-tdt").path
        environment["OMNIVOICE_PARAKEET_MLX_MODEL_DIR"] = modelRoot.appending(path: "parakeet-tdt-mlx").path
        environment["OMNIVOICE_WHISPER_MLX_MODEL_DIR"] = modelRoot.appending(path: "whisper-large-v3-turbo-mlx-6bit").path
        environment["OMNIVOICE_QWEN3_ASR_MLX_MODEL_DIR"] = modelRoot.appending(path: "qwen3-asr-1.7b-mlx-4bit").path
        environment["OMNIVOICE_CLEANUP_QWEN3_1_7B_DIR"] = modelRoot.appending(path: "qwen3-1.7b-mlx-4bit").path
        environment["OMNIVOICE_CLEANUP_QWEN3_4B_DIR"] = modelRoot.appending(path: "qwen3-4b-instruct-mlx-4bit").path
        environment["OMNIVOICE_CANARY_MODEL_DIR"] = modelRoot.appending(path: "canary-qwen-2.5b").path
        environment["OMNIVOICE_MLX_SORTFORMER_FP16_DIR"] = modelRoot.appending(path: "mlx-sortformer-streaming-fp16").path
        environment["OMNIVOICE_MLX_SORTFORMER_FP32_DIR"] = modelRoot.appending(path: "mlx-sortformer-streaming-fp32").path
        environment["OMNIVOICE_ENGINE_DATA_DIR"] = dataURL.path
        environment["OMNIVOICE_ENGINE_PORT"] = "8765"
        environment["OMNIVOICE_DESKTOP_APP_PATH"] = Bundle.main.bundleURL.path
        environment["OMNIVOICE_INSTALL_ASR"] = environment["OMNIVOICE_INSTALL_ASR"] ?? "1"
        environment["OMNIVOICE_INSTALL_MLX_DIARIZATION"] = environment["OMNIVOICE_INSTALL_MLX_DIARIZATION"] ?? "1"
        environment["OMNIVOICE_INSTALL_MLX_ASR"] = environment["OMNIVOICE_INSTALL_MLX_ASR"] ?? "1"
        environment["OMNIVOICE_INSTALL_CANARY_ASR"] = environment["OMNIVOICE_INSTALL_CANARY_ASR"] ?? (canaryRuntimeInstallIsEnabled(supportURL: supportURL) ? "1" : "0")
        return (logHandle, environment)
    }

    private func launchRustEngine(using binaryURL: URL) throws {
        let (logHandle, environment) = try prepareLaunchContext(engineLabel: "Rust engine")
        defer { try? logHandle.close() }
        let launched = Process()
        launched.executableURL = binaryURL
        launched.environment = environment
        launched.currentDirectoryURL = binaryURL.deletingLastPathComponent()
        launched.standardOutput = logHandle
        launched.standardError = logHandle
        attachTerminationHandler(to: launched)
        try launched.run()

        process = launched
        if let supportURL = try? applicationSupportURL(),
           let token = EngineAuthTokenStore.shared.token {
            publishDiscoveryManifest(supportURL: supportURL, token: token, port: 8765, enginePID: launched.processIdentifier)
        }
    }

    private func launchEngine(using launcherURL: URL) throws {
        let (logHandle, environment) = try prepareLaunchContext(engineLabel: "Python engine")
        defer { try? logHandle.close() }
        let launched = Process()
        launched.executableURL = launcherURL
        launched.environment = environment
        launched.currentDirectoryURL = launcherURL.deletingLastPathComponent()
        launched.standardOutput = logHandle
        launched.standardError = logHandle
        attachTerminationHandler(to: launched)
        try launched.run()

        process = launched
    }

    private func attachTerminationHandler(to launched: Process) {
        launched.terminationHandler = { [weak self] exited in
            Task { @MainActor [weak self] in
                guard let self, self.process === exited else { return }
                self.process = nil
                self.didAttemptStart = false
                guard !self.intentionalStop, !self.isSystemAsleep else { return }
                let now = Date()
                self.recentRestartTimestamps.removeAll { now.timeIntervalSince($0) > 60 }
                guard self.recentRestartTimestamps.count < 3 else { return }
                self.recentRestartTimestamps.append(now)
                try? await Task.sleep(for: .seconds(1.5))
                guard !self.intentionalStop, self.process == nil else { return }
                _ = await self.startIfNeeded(healthAttempts: 30)
            }
        }
    }

    private func ensureSleepObservers() {
        guard sleepObserver == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        sleepObserver = center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.isSystemAsleep = true }
        }
        wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSystemAsleep = false
                if !(await self.isHealthy()) {
                    _ = await self.restart(forceExternal: true, healthAttempts: 30)
                }
            }
        }
    }

    private func startWatchdog() {
        guard watchdogTask == nil else { return }
        watchdogTask = Task { @MainActor [weak self] in
            var consecutiveFailures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30), tolerance: .seconds(5))
                guard !Task.isCancelled, let self else { break }
                if self.isSystemAsleep || self.intentionalStop {
                    consecutiveFailures = 0
                    continue
                }
                if await self.isHealthy() {
                    consecutiveFailures = 0
                } else {
                    consecutiveFailures += 1
                    if consecutiveFailures >= 2 {
                        consecutiveFailures = 0
                        let now = Date()
                        self.recentRestartTimestamps.removeAll { now.timeIntervalSince($0) > 180 }
                        if self.recentRestartTimestamps.count < 3 {
                            self.recentRestartTimestamps.append(now)
                            _ = await self.restart(forceExternal: true, healthAttempts: 30)
                        }
                    }
                }
            }
        }
    }

    private func waitForHealth(attempts: Int = 60) async -> EngineStartResult {
        for _ in 0..<attempts {
            if await isHealthy() {
                return .started
            }
            if let process, !process.isRunning {
                didAttemptStart = false
                return .failed("Engine exited unexpectedly (status \(process.terminationStatus)).")
            }
            try? await Task.sleep(for: .milliseconds(500))
        }

        return .stillStarting(logPath: (try? applicationSupportURL().appending(path: "engine.log").path) ?? "engine.log")
    }

    private func isHealthy() async -> Bool {
        do {
            _ = try await engineClient.health()
            return true
        } catch {
            return false
        }
    }

    private func canaryRuntimeInstallIsEnabled(supportURL: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: supportURL
                .appending(path: "engine-runtimes", directoryHint: .isDirectory)
                .appending(path: "canary-asr.enabled")
                .path
        )
    }

    private func terminateExternalEngineListeners() async {
        let pids = listeningEnginePIDs()
        var targeted: [pid_t] = []
        for pid in pids where pid != getpid() {
            let command = processCommand(pid: pid)
            guard isOmniVoiceEngineCommand(command) else {
                continue
            }
            targeted.append(pid)
            kill(pid, SIGTERM)
        }
        guard !targeted.isEmpty else { return }

        for _ in 0..<20 {
            let remaining = listeningEnginePIDs().filter { targeted.contains($0) }
            if remaining.isEmpty {
                return
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        // Escalate to SIGKILL for wedged/deadlocked processes ignoring SIGTERM.
        for pid in targeted {
            if kill(pid, 0) == 0 {
                kill(pid, SIGKILL)
            }
        }
        try? await Task.sleep(for: .milliseconds(150))
    }

    private func listeningEngineCommands() -> [String] {
        listeningEnginePIDs().map { processCommand(pid: $0) }
    }

    private func listeningEnginePIDs() -> [pid_t] {
        let output = runAndCapture("/usr/sbin/lsof", ["-tiTCP:8765", "-sTCP:LISTEN"])
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func processCommand(pid: pid_t) -> String {
        runAndCapture("/bin/ps", ["-p", "\(pid)", "-o", "command="])
    }

    private func isOmniVoiceEngineCommand(_ command: String) -> Bool {
        command.contains("omnivoice_engine.main:app")
            || command.contains("omnivoice-engine")
            || command.contains("Application Support/OmniCadence/engine-venv")
            || command.contains("/OmniCadence/engine/.venv/bin/uvicorn")
            || command.contains("scripts/run-engine.sh")
    }

    private func runAndCapture(_ executable: String, _ arguments: [String]) -> String {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }

    private func rustEngineBinaryURL() -> URL? {
        if let bundled = Bundle.main.resourceURL?.appending(path: "Engine/omnivoice-engine"),
           FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }

        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let releaseBinary = cwdURL.appending(path: "core-rs/target/release/omnivoice-engine")
        if FileManager.default.isExecutableFile(atPath: releaseBinary.path) {
            return releaseBinary
        }

        let debugBinary = cwdURL.appending(path: "core-rs/target/debug/omnivoice-engine")
        if FileManager.default.isExecutableFile(atPath: debugBinary.path) {
            return debugBinary
        }

        return nil
    }

    private func engineLauncherURL() -> URL? {
        if let bundled = Bundle.main.resourceURL?.appending(path: "Engine/run-engine-bundled.sh"),
           FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }

        let repoLauncher = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: "scripts/run-engine.sh")
        if FileManager.default.isExecutableFile(atPath: repoLauncher.path) {
            return repoLauncher
        }

        return nil
    }

    private func applicationSupportURL() throws -> URL {
        let baseURL = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let url = baseURL.appending(path: "OmniCadence", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes `engine-token` and a standard `discovery.json` manifest (0600) so Ember and
    /// other Omni ecosystem apps can auto-discover OmniCadence's local engine zero-config.
    private func publishDiscoveryManifest(
        supportURL: URL,
        token: String,
        port: Int,
        enginePID: Int32? = nil
    ) {
        let tokenURL = supportURL.appending(path: "engine-token")
        let manifestURL = supportURL.appending(path: "discovery.json")
        let fm = FileManager.default
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600]

        if let tokenData = token.data(using: .utf8) {
            fm.createFile(atPath: tokenURL.path, contents: tokenData, attributes: attrs)
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var payload: [String: Any] = [
            "schemaVersion": 1,
            "service": "omnicadence-engine",
            "engineUrl": "http://127.0.0.1:\(port)",
            "tokenPath": tokenURL.path,
            "tokenHeader": EngineAuthTokenStore.headerName,
            "capabilities": ["asr", "tts", "cleanup", "scrawl"],
            "appPid": Int(getpid()),
            "updatedAt": formatter.string(from: Date()),
        ]
        if let enginePID {
            payload["pid"] = Int(enginePID)
        }
        if let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) {
            fm.createFile(atPath: manifestURL.path, contents: jsonData, attributes: attrs)
        }
    }
}
