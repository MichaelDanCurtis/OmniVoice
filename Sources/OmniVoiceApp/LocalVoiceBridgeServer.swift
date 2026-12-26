import AVFoundation
import CryptoKit
import Foundation
import Network
import OmniVoiceCore
import OSLog

/// Lightweight loopback-only HTTP server (`127.0.0.1:0`) inside `OmniVoiceApp` that bridges
/// in-process CoreML ANE Parakeet transcription and local neural TTS to Rust `omnivoice-engine :8765`.
///
/// Security:
/// - Listens strictly on `127.0.0.1` ephemeral port
/// - Requires a random per-launch 256-bit `X-OmniCadence-Bridge-Token` shared only with `omnivoice-engine`
/// - Zero Python, zero external server dependencies
final class LocalVoiceBridgeServer: @unchecked Sendable {
    typealias TranscribeHandler = @Sendable (Data, String) async throws -> String

    private let logger = Logger(subsystem: "com.omnicadence.app", category: "VoiceBridge")
    private let queue = DispatchQueue(label: "com.omnicadence.voice-bridge", qos: .userInitiated)
    private var listener: NWListener?
    private let bridgeToken: String
    private var transcribeHandler: TranscribeHandler?

    private(set) var port: UInt16 = 0

    var baseURLString: String? {
        guard port > 0 else { return nil }
        return "http://127.0.0.1:\(port)"
    }

    var token: String { bridgeToken }

    init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        self.bridgeToken = bytes.map { String(format: "%02x", $0) }.joined()
    }

    func start(transcribeHandler: @escaping TranscribeHandler) async -> Bool {
        self.transcribeHandler = transcribeHandler
        if listener != nil, port > 0 {
            return true
        }

        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        do {
            let newListener = try NWListener(using: params)
            self.listener = newListener

            return await withCheckedContinuation { continuation in
                final class OnceResume: @unchecked Sendable {
                    private let lock = NSLock()
                    private var resumed = false
                    func resume(_ continuation: CheckedContinuation<Bool, Never>, value: Bool) {
                        lock.lock()
                        let should = !resumed
                        resumed = true
                        lock.unlock()
                        if should { continuation.resume(returning: value) }
                    }
                }
                let gate = OnceResume()

                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else {
                        gate.resume(continuation, value: false)
                        return
                    }
                    switch state {
                    case .ready:
                        let boundPort = newListener.port?.rawValue ?? 0
                        self.port = boundPort
                        self.logger.info("LocalVoiceBridgeServer listening on 127.0.0.1:\(boundPort, privacy: .public)")
                        gate.resume(continuation, value: boundPort > 0)
                    case .failed(let err):
                        self.logger.error("LocalVoiceBridgeServer failed: \(err.localizedDescription, privacy: .public)")
                        gate.resume(continuation, value: false)
                    case .cancelled:
                        gate.resume(continuation, value: false)
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] connection in
                    self?.handleConnection(connection)
                }
                newListener.start(queue: queue)
            }
        } catch {
            logger.error("Could not create LocalVoiceBridgeServer listener: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        port = 0
    }

    /// Registers this loopback bridge with Rust `omnivoice-engine :8765` so `/transcribe` and `/tts`
    /// forward cleanly into OmniCadence's warm CoreML ANE Parakeet & TTS pipeline.
    func registerWithEngine(engineBaseURL: URL = URL(string: "http://127.0.0.1:8765")!) async {
        guard let bridgeURL = baseURLString else { return }
        let endpoint = engineBaseURL.appendingPathComponent("internal/voice-bridge/register")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 3.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let engineToken = Self.resolveEngineToken() {
            request.setValue(engineToken, forHTTPHeaderField: EngineAuthTokenStore.headerName)
        }
        let payload: [String: String] = [
            "base_url": bridgeURL,
            "token": bridgeToken,
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        for _ in 0..<12 {
            if let (_, response) = try? await URLSession.shared.data(for: request),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                logger.info("Registered LocalVoiceBridgeServer with omnivoice-engine")
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    private static func resolveEngineToken() -> String? {
        if let active = EngineAuthTokenStore.shared.token, !active.isEmpty {
            return active
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        for folder in ["OmniCadence", "OmniSpeak"] {
            for rel in ["engine-token", "engine-data/engine-token"] {
                let url = home.appendingPathComponent("Library/Application Support/\(folder)/\(rel)")
                if let raw = try? String(contentsOf: url, encoding: .utf8) {
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { return trimmed }
                }
            }
        }
        return nil
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count { diff |= a[i] ^ b[i] }
        return diff == 0
    }

    // MARK: - Minimal HTTP/1.1 Loopback Framing

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        let timeoutTask = Task { [weak connection] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            connection?.cancel()
        }
        receiveHTTPRequest(on: connection, buffer: Data(), expectedTotalLength: nil, timeout: timeoutTask)
    }

    private func receiveHTTPRequest(
        on connection: NWConnection,
        buffer: Data,
        expectedTotalLength: Int?,
        timeout: Task<Void, Never>
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                timeout.cancel()
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let chunk, !chunk.isEmpty {
                accumulated.append(chunk)
            }

            // Cap at 64 MB to protect memory
            if accumulated.count > 64 * 1024 * 1024 {
                timeout.cancel()
                self.sendResponse(connection: connection, status: "413 Payload Too Large", contentType: "application/json", body: Data("{\"detail\":\"payload too large\"}".utf8))
                return
            }

            var targetLen = expectedTotalLength
            if targetLen == nil, let headerEnd = accumulated.range(of: Data("\r\n\r\n".utf8)) {
                let headerText = String(data: accumulated[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
                let contentLength = Self.parseContentLength(from: headerText)
                targetLen = headerEnd.upperBound + contentLength
            }

            if let targetLen, accumulated.count >= targetLen {
                timeout.cancel()
                self.dispatchHTTPRequest(raw: accumulated, connection: connection)
                return
            }

            if isComplete || error != nil {
                timeout.cancel()
                if !accumulated.isEmpty {
                    self.dispatchHTTPRequest(raw: accumulated, connection: connection)
                } else {
                    connection.cancel()
                }
                return
            }

            self.receiveHTTPRequest(on: connection, buffer: accumulated, expectedTotalLength: targetLen, timeout: timeout)
        }
    }

    private func dispatchHTTPRequest(raw: Data, connection: NWConnection) {
        guard let headerEnd = raw.range(of: Data("\r\n\r\n".utf8)),
              let headerText = String(data: raw[..<headerEnd.lowerBound], encoding: .utf8) else {
            sendResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"detail\":\"malformed http\"}".utf8))
            return
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"detail\":\"missing request line\"}".utf8))
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"detail\":\"invalid request line\"}".utf8))
            return
        }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }

        // Strict constant-time bridge token check
        guard let providedToken = headers["x-omnicadence-bridge-token"],
              Self.constantTimeEquals(providedToken, bridgeToken) else {
            sendResponse(connection: connection, status: "401 Unauthorized", contentType: "application/json", body: Data("{\"detail\":\"unauthorized\"}".utf8))
            return
        }

        let bodyData = Data(raw[headerEnd.upperBound...])
        let components = URLComponents(string: "http://127.0.0.1\(rawTarget)")
        let path = components?.path ?? rawTarget
        let queryItems = components?.queryItems ?? []

        Task { [weak self] in
            guard let self else { return }
            switch (method, path) {
            case ("POST", "/internal/transcribe"):
                let provider = queryItems.first(where: { $0.name == "provider" })?.value ?? "parakeet-tdt-coreml-ane"
                let wavBytes = Self.extractAudioBytes(from: bodyData, contentType: headers["content-type"])
                guard !wavBytes.isEmpty else {
                    self.sendResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"detail\":\"empty audio payload\"}".utf8))
                    return
                }
                guard let handler = self.transcribeHandler else {
                    self.sendResponse(connection: connection, status: "503 Service Unavailable", contentType: "application/json", body: Data("{\"detail\":\"transcriber unavailable\"}".utf8))
                    return
                }
                do {
                    let text = try await handler(wavBytes, provider)
                    let payload: [String: String] = [
                        "text": text,
                        "provider": provider,
                    ]
                    let json = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{\"text\":\"\",\"provider\":\"parakeet-tdt-coreml-ane\"}".utf8)
                    self.sendResponse(connection: connection, status: "200 OK", contentType: "application/json", body: json)
                } catch {
                    let errJSON = (try? JSONSerialization.data(withJSONObject: ["detail": error.localizedDescription])) ?? Data("{\"detail\":\"transcription failed\"}".utf8)
                    self.sendResponse(connection: connection, status: "500 Internal Server Error", contentType: "application/json", body: errJSON)
                }

            case ("POST", "/internal/tts"):
                guard let json = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any],
                      let rawText = json["text"] as? String else {
                    self.sendResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"detail\":\"missing text\"}".utf8))
                    return
                }
                let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    self.sendResponse(connection: connection, status: "400 Bad Request", contentType: "application/json", body: Data("{\"detail\":\"text is empty\"}".utf8))
                    return
                }
                let requestedVoice = (json["voice"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let (wavData, engineLabel) = await Self.synthesizeNativeWAV(text: text, requestedVoice: requestedVoice) {
                    self.sendResponse(
                        connection: connection,
                        status: "200 OK",
                        contentType: "audio/wav",
                        extraHeaders: ["X-OmniCadence-TTS-Engine": engineLabel],
                        body: wavData
                    )
                } else {
                    self.sendResponse(connection: connection, status: "500 Internal Server Error", contentType: "application/json", body: Data("{\"detail\":\"tts synthesis failed\"}".utf8))
                }

            default:
                self.sendResponse(connection: connection, status: "404 Not Found", contentType: "application/json", body: Data("{\"detail\":\"not found\"}".utf8))
            }
        }
    }

    private func sendResponse(
        connection: NWConnection,
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data
    ) {
        var headerString = "HTTP/1.1 \(status)\r\n"
        headerString += "Content-Type: \(contentType)\r\n"
        headerString += "Content-Length: \(body.count)\r\n"
        headerString += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            headerString += "\(k): \(v)\r\n"
        }
        headerString += "\r\n"
        var response = Data(headerString.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func parseContentLength(from headerText: String) -> Int {
        for line in headerText.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:"),
               let raw = line.split(separator: ":", maxSplits: 1).last,
               let len = Int(raw.trimmingCharacters(in: .whitespaces)),
               len >= 0 {
                return len
            }
        }
        return 0
    }

    /// Accepts either raw WAV bytes directly OR `multipart/form-data` containing an uploaded audio file.
    private static func extractAudioBytes(from body: Data, contentType: String?) -> Data {
        guard let ct = contentType?.lowercased(),
              ct.contains("multipart/form-data"),
              let boundaryRange = contentType?.range(of: "boundary=", options: .caseInsensitive) else {
            return body
        }
        let rawBoundary = String(contentType![boundaryRange.upperBound...])
            .split(separator: ";").first
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: " \"")) } ?? ""
        guard !rawBoundary.isEmpty else { return body }

        let sep = Data("--\(rawBoundary)".utf8)
        var searchStart = body.startIndex
        while let partStart = body.range(of: sep, in: searchStart..<body.endIndex) {
            let afterSep = partStart.upperBound
            guard afterSep < body.endIndex else { break }
            if let partHeaderEnd = body.range(of: Data("\r\n\r\n".utf8), in: afterSep..<body.endIndex) {
                let nextBoundary = body.range(of: sep, in: partHeaderEnd.upperBound..<body.endIndex)?.lowerBound ?? body.endIndex
                var sliceEnd = nextBoundary
                if sliceEnd >= body.index(partHeaderEnd.upperBound, offsetBy: 2, limitedBy: body.endIndex) ?? body.endIndex,
                   body[body.index(sliceEnd, offsetBy: -2)..<sliceEnd] == Data("\r\n".utf8) {
                    sliceEnd = body.index(sliceEnd, offsetBy: -2)
                }
                let candidate = Data(body[partHeaderEnd.upperBound..<sliceEnd])
                if candidate.count >= 44 {
                    return candidate
                }
                searchStart = nextBoundary
            } else {
                break
            }
        }
        return body
    }

    /// Synthesizes PCM16 WAV natively on macOS (zero Python). Architected as the central TTS hook
    /// so ZONOS3-Mini / Qwen3-TTS MLX backends can drop directly in front of the Apple Siri Neural fallback.
    private static func synthesizeNativeWAV(text: String, requestedVoice: String?) async -> (Data, String)? {
        await Task.detached(priority: .userInitiated) {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("omnicadence-tts-\(UUID().uuidString).wav")
            defer { try? FileManager.default.removeItem(at: tempURL) }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            var args: [String] = []
            if let voice = bestMacOSVoiceName(requested: requestedVoice) {
                args += ["-v", voice]
            }
            args += ["--file-format=WAVE", "--data-format=LEI16@22050", "-o", tempURL.path, text]
            process.arguments = args
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice

            do {
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0,
                      let data = try? Data(contentsOf: tempURL),
                      data.count > 44 else {
                    return nil
                }
                return (data, "macos-neural-say")
            } catch {
                return nil
            }
        }.value
    }

    private static func bestMacOSVoiceName(requested: String?) -> String? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        if let requested, !requested.isEmpty {
            if let exact = voices.first(where: {
                $0.name.caseInsensitiveCompare(requested) == .orderedSame
                    || $0.identifier.caseInsensitiveCompare(requested) == .orderedSame
            }) {
                return exact.name
            }
        }
        // Prefer enhanced/premium natural English voices (Ava, Zoe, Samantha)
        for preferred in ["Ava (Premium)", "Zoe (Premium)", "Ava (Enhanced)", "Zoe (Enhanced)", "Samantha"] {
            if let match = voices.first(where: { $0.name.localizedCaseInsensitiveContains(preferred) }) {
                return match.name
            }
        }
        return nil
    }
}
