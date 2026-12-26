import Foundation
import Network
import OSLog

/// Incoming command from Covenant / VSD Stream Dock N1 over `omniflow/cadence/cmd`.
struct CadenceDeckCommand: Sendable, Decodable {
    let action: String
    let llmTarget: String?
    let active: Bool?
    let listening: Bool?
    let source: String?
}

/// Zero-dependency MQTT 3.1.1 bridge connecting macOS OmniCadence to the Covenant Pi 4B broker.
///
/// - Subscribes to `omniflow/cadence/cmd` (VSD Stream Dock N1 buttons & rotary dial, Flow Studio)
/// - Publishes retained state snapshots to `omniflow/cadence/state` so the N1's 240×80 top
///   panoramic banner reflects live listening state and active LLM route in real time.
final class OmniCadenceMqttBridge: @unchecked Sendable {
    private static let cmdTopic = "omniflow/cadence/cmd"
    private static let stateTopic = "omniflow/cadence/state"

    private let logger = Logger(subsystem: "com.omnicadence.app", category: "CadenceMQTT")
    private let queue = DispatchQueue(label: "com.omnicadence.mqtt-bridge", qos: .utility)

    private var connection: NWConnection?
    private var keepaliveTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var readBuffer = Data()
    private var packetId: UInt16 = 1
    private var running = false
    private var connected = false
    private var reconnectDelay: TimeInterval = 2.0
    private var onCommand: (@Sendable (CadenceDeckCommand) -> Void)?
    private var lastStatePayload: Data?

    private var brokerHost: String? {
        if let env = ProcessInfo.processInfo.environment["OMNIFLOW_MQTT_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        if let saved = UserDefaults.standard.string(forKey: "omniflow.mqtt.host")?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved
        }
        return nil
    }

    private var brokerPort: UInt16 {
        if let raw = ProcessInfo.processInfo.environment["OMNIFLOW_MQTT_PORT"],
           let parsed = UInt16(raw), parsed > 0 {
            return parsed
        }
        let saved = UserDefaults.standard.integer(forKey: "omniflow.mqtt.port")
        if saved > 0, saved <= Int(UInt16.max) {
            return UInt16(saved)
        }
        return 1883
    }

    func start(onCommand: @escaping @Sendable (CadenceDeckCommand) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            self.onCommand = onCommand
            guard !self.running else { return }
            self.running = true
            self.reconnectDelay = 2.0
            self.openConnection()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.connected = false
            self.teardownConnection()
        }
    }

    func publishState(llmTarget: String, listening: Bool, status: String, phase: String) {
        let dict: [String: Any] = [
            "llmTarget": llmTarget,
            "listening": listening,
            "status": status,
            "phase": phase,
            "host": ProcessInfo.processInfo.hostName,
            "tsMs": Int64(Date().timeIntervalSince1970 * 1000),
        ]
        guard let payload = try? JSONSerialization.data(withJSONObject: dict) else { return }
        queue.async { [weak self] in
            guard let self else { return }
            self.lastStatePayload = payload
            guard self.connected else { return }
            self.sendPacket(Self.encodePublish(topic: Self.stateTopic, payload: payload, retain: true))
        }
    }

    // MARK: - Connection Lifecycle

    private func openConnection() {
        guard running, let host = brokerHost else { return }
        teardownConnection()
        readBuffer.removeAll(keepingCapacity: true)

        guard let nwPort = NWEndpoint.Port(rawValue: brokerPort) else { return }
        let params = NWParameters.tcp
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.noDelay = true
            tcp.connectionTimeout = 5
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.reconnectDelay = 2.0
                self.sendConnectHandshake()
                self.receiveLoop(on: conn)
            case .waiting(let err):
                self.logger.debug("MQTT connection waiting: \(err.localizedDescription, privacy: .public)")
                self.scheduleReconnect()
            case .failed(let err):
                self.logger.debug("MQTT connection failed: \(err.localizedDescription, privacy: .public)")
                self.scheduleReconnect()
            case .cancelled:
                self.connected = false
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func teardownConnection() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        keepaliveTimer?.cancel()
        keepaliveTimer = nil
        if let conn = connection {
            conn.stateUpdateHandler = nil
            conn.cancel()
        }
        connection = nil
        connected = false
    }

    private func scheduleReconnect() {
        teardownConnection()
        guard running else { return }
        let delay = reconnectDelay
        // Exponential backoff up to 5 minutes so off-LAN / battery operation doesn't churn Wi-Fi.
        reconnectDelay = min(300.0, reconnectDelay * 2.0)
        let work = DispatchWorkItem { [weak self] in
            self?.openConnection()
        }
        reconnectWorkItem = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func sendConnectHandshake() {
        let rawHost = ProcessInfo.processInfo.hostName
        let cleanHost = String(rawHost.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.prefix(16))
        let clientID = "omnicadence-\(cleanHost.isEmpty ? "mac" : cleanHost)-\(getpid() % 1000)"
        sendPacket(Self.encodeConnect(clientID: clientID, keepAlive: 30))
    }

    private func startKeepaliveTimer() {
        keepaliveTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 20, repeating: 20, leeway: .seconds(5))
        timer.setEventHandler { [weak self] in
            guard let self, self.connected else { return }
            self.sendPacket(Data([0xC0, 0x00])) // PINGREQ
        }
        keepaliveTimer = timer
        timer.resume()
    }

    private func sendPacket(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.scheduleReconnect()
            }
        })
    }

    private func receiveLoop(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === conn else { return }
            if let data, !data.isEmpty {
                self.readBuffer.append(data)
                self.drainPackets()
            }
            if isComplete || error != nil {
                self.scheduleReconnect()
                return
            }
            self.receiveLoop(on: conn)
        }
    }

    private func drainPackets() {
        while readBuffer.count >= 2 {
            let headerByte = readBuffer[readBuffer.startIndex]
            var multiplier = 1
            var remainingLength = 0
            var idx = 1
            var completeHeader = false

            while idx < readBuffer.count && idx <= 4 {
                let encoded = Int(readBuffer[readBuffer.startIndex + idx])
                remainingLength += (encoded & 0x7F) * multiplier
                idx += 1
                if (encoded & 0x80) == 0 {
                    completeHeader = true
                    break
                }
                multiplier *= 128
            }
            if !completeHeader {
                if idx > 4 {
                    // Malformed MQTT variable-length integer (>4 bytes): reset connection.
                    readBuffer.removeAll(keepingCapacity: true)
                    scheduleReconnect()
                }
                return
            }
            let totalLength = idx + remainingLength
            if readBuffer.count < totalLength {
                return
            }
            let body = readBuffer.subdata(in: idx..<totalLength)
            readBuffer.removeSubrange(0..<totalLength)
            handlePacket(header: headerByte, body: body)
        }
    }

    private func handlePacket(header: UInt8, body: Data) {
        let packetType = header >> 4
        switch packetType {
        case 2: // CONNACK
            guard body.count >= 2, body[1] == 0 else {
                scheduleReconnect()
                return
            }
            connected = true
            logger.info("OmniCadence MQTT bridge connected to \(self.brokerHost ?? "<unset>", privacy: .public):\(self.brokerPort)")
            packetId = packetId == 65000 ? 1 : (packetId + 1)
            sendPacket(Self.encodeSubscribe(packetId: packetId, topic: Self.cmdTopic))
            startKeepaliveTimer()
            if let last = lastStatePayload {
                sendPacket(Self.encodePublish(topic: Self.stateTopic, payload: last, retain: true))
            }
        case 3: // PUBLISH
            guard body.count >= 2 else { return }
            let topicLen = (Int(body[0]) << 8) | Int(body[1])
            let qos = (header >> 1) & 0x03
            let payloadStart = 2 + topicLen + (qos > 0 ? 2 : 0)
            guard payloadStart <= body.count else { return }
            let topicData = body.subdata(in: 2..<(2 + topicLen))
            guard let topic = String(data: topicData, encoding: .utf8), topic == Self.cmdTopic else { return }
            let payload = body.subdata(in: payloadStart..<body.count)
            if let cmd = try? JSONDecoder().decode(CadenceDeckCommand.self, from: payload) {
                onCommand?(cmd)
            }
        default:
            break
        }
    }

    // MARK: - MQTT 3.1.1 Packet Encoding

    private static func encodeString(_ value: String) -> Data {
        let utf8 = Data(value.utf8)
        var out = Data(capacity: 2 + utf8.count)
        out.append(UInt8((utf8.count >> 8) & 0xFF))
        out.append(UInt8(utf8.count & 0xFF))
        out.append(utf8)
        return out
    }

    private static func encodeRemainingLength(_ length: Int) -> Data {
        var n = length
        var out = Data()
        repeat {
            var byte = UInt8(n & 0x7F)
            n >>= 7
            if n > 0 { byte |= 0x80 }
            out.append(byte)
        } while n > 0
        return out
    }

    private static func encodeConnect(clientID: String, keepAlive: UInt16) -> Data {
        var vh = encodeString("MQTT")
        vh.append(0x04) // protocol level 4 (3.1.1)
        vh.append(0x02) // clean session
        vh.append(UInt8((keepAlive >> 8) & 0xFF))
        vh.append(UInt8(keepAlive & 0xFF))
        let pl = encodeString(clientID)
        var pkt = Data([0x10])
        pkt.append(encodeRemainingLength(vh.count + pl.count))
        pkt.append(vh)
        pkt.append(pl)
        return pkt
    }

    private static func encodeSubscribe(packetId: UInt16, topic: String) -> Data {
        var body = Data([UInt8((packetId >> 8) & 0xFF), UInt8(packetId & 0xFF)])
        body.append(encodeString(topic))
        body.append(0x00) // QoS 0
        var pkt = Data([0x82])
        pkt.append(encodeRemainingLength(body.count))
        pkt.append(body)
        return pkt
    }

    private static func encodePublish(topic: String, payload: Data, retain: Bool) -> Data {
        var body = encodeString(topic)
        body.append(payload)
        var pkt = Data([retain ? 0x31 : 0x30])
        pkt.append(encodeRemainingLength(body.count))
        pkt.append(body)
        return pkt
    }
}
