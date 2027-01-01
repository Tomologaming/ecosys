import Foundation
import Darwin
import Network
import UIKit

/// WLAN/LAN fast path constants.
///
/// The transport uses a plain TCP stream on the local network. Discovery is a
/// tiny HTTP-style request (inspired by LocalSend's HTTP discovery fallback)
/// and carries no authentication weight. Everything on an established
/// connection (Noise handshake, SAS confirmation and encrypted application
/// frames) is authenticated and encrypted by the shared Rust Noise core; this
/// file only frames bytes, finds peers and distinguishes discovery probes from
/// Noise connections. No LocalSend code is used.
enum LANProtocol {
    static let service = "ecosys-lan"
    static let version = 1
    static let defaultPort: UInt16 = 53318
    static let maximumMessageBytes = 65_535
    static let maximumProbeRequestBytes = 1024
    static let maximumProbeResponseBytes = 16 * 1024
    static let discoveryRequest = Data("GET /ecosys/info HTTP/1.0\r\nHost: ecosys.local\r\nUser-Agent: Ecosys-LAN/1\r\n\r\n".utf8)
    static let probeTimeout: TimeInterval = 0.6
    static let maximumConcurrentProbes = 64
}

/// Two-byte big-endian length framing for Noise messages on the LAN stream.
/// It matches the Windows RfcommNoiseFraming format so both platforms
/// interoperate; every complete message is still handed to the Rust Noise
/// session, which validates and authenticates it.
enum LANStreamCodec {
    static let headerBytes = 2
    static let maxMessageBytes = 65_535
    static let maxBufferedBytes = headerBytes + maxMessageBytes + 64 * 1024

    static func encode(_ message: Data) throws -> Data {
        guard !message.isEmpty else { throw BLEFragmentError.emptyMessage }
        guard message.count <= maxMessageBytes else { throw BLEFragmentError.messageTooLarge }
        var framed = Data(capacity: headerBytes + message.count)
        framed.append(UInt8((message.count >> 8) & 0xFF))
        framed.append(UInt8(message.count & 0xFF))
        framed.append(message)
        return framed
    }

    struct Reassembler {
        private var buffer = Data()

        var bufferedBytes: Int { buffer.count }

        mutating func reset() {
            buffer = Data()
        }

        /// Feeds arbitrary stream bytes and returns every complete message in order.
        /// Invalid or oversized length prefixes reset the partial state and throw.
        mutating func feed(_ data: Data) throws -> [Data] {
            guard !data.isEmpty else { return [] }
            guard buffer.count + data.count <= LANStreamCodec.maxBufferedBytes else {
                reset()
                throw BLEFragmentError.bufferOverflow
            }
            buffer.append(data)
            var messages: [Data] = []
            while buffer.count >= LANStreamCodec.headerBytes {
                let length = (Int(buffer[buffer.startIndex]) << 8)
                    | Int(buffer[buffer.startIndex + 1])
                guard length >= 1 else {
                    reset()
                    throw BLEFragmentError.invalidPacket
                }
                let total = LANStreamCodec.headerBytes + length
                guard buffer.count >= total else { break }
                let start = buffer.startIndex + LANStreamCodec.headerBytes
                let end = buffer.startIndex + total
                messages.append(Data(buffer[start..<end]))
                buffer = Data(buffer[end...])
            }
            return messages
        }
    }
}

struct LANDiscoveredDevice: Equatable {
    let name: String
    let platform: String
    let host: String
    let port: UInt16
}

/// Builds and parses the unauthenticated LAN discovery document. Discovery
/// only reveals the display name, platform and port of an Ecosys listener;
/// it never authorizes data exchange or carries file or identity data.
enum LANDeviceInfo {
    static func sanitizedDeviceName(_ raw: String) -> String {
        let cleaned = raw
            .components(separatedBy: CharacterSet.controlCharacters)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "Ecosys-Gerät" }
        var result = ""
        for character in cleaned {
            let piece = String(character)
            if result.utf8.count + piece.utf8.count > 64 { break }
            result.append(character)
        }
        return result.isEmpty ? "Ecosys-Gerät" : result
    }

    static func localDisplayName() -> String {
        sanitizedDeviceName(UIDevice.current.name)
    }

    static func infoBody(port: UInt16, name: String, platform: String) -> Data {
        let object: [String: Any] = [
            "service": LANProtocol.service,
            "version": LANProtocol.version,
            "name": sanitizedDeviceName(name),
            "platform": sanitizedDeviceName(platform),
            "port": Int(port)
        ]
        return (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data()
    }

    static func infoResponse(port: UInt16, name: String, platform: String) -> Data {
        let body = infoBody(port: port, name: name, platform: platform)
        let header = "HTTP/1.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        return response
    }

    /// Returns nil until the response is complete. The caller feeds more bytes
    /// and tries again; malformed input simply never yields a device.
    static func parseInfoResponse(_ data: Data, host: String) -> LANDiscoveredDevice? {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = data.range(of: separator) else { return nil }
        let headerData = Data(data[data.startIndex..<range.lowerBound])
        guard let header = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = header.components(separatedBy: "\r\n")
        guard let status = lines.first, status.hasPrefix("HTTP/1."), status.contains(" 200") else { return nil }
        var contentLength: Int?
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" else { continue }
            contentLength = Int(parts[1].trimmingCharacters(in: .whitespaces))
        }
        let bodyData = Data(data[range.upperBound..<data.endIndex])
        if let contentLength {
            guard contentLength >= 0, contentLength <= LANProtocol.maximumProbeResponseBytes else { return nil }
            guard bodyData.count >= contentLength else { return nil }
        }
        let bound = contentLength ?? min(bodyData.count, LANProtocol.maximumProbeResponseBytes)
        let bodySlice = bodyData.prefix(bound)
        guard !bodySlice.isEmpty,
              let body = (try? JSONSerialization.jsonObject(with: Data(bodySlice))) as? [String: Any] else {
            return nil
        }
        guard (body["service"] as? String) == LANProtocol.service,
              (body["version"] as? NSNumber)?.intValue == LANProtocol.version,
              let portNumber = (body["port"] as? NSNumber)?.intValue,
              let port = UInt16(exactly: portNumber), port > 0 else {
            return nil
        }
        let rawName = (body["name"] as? String) ?? "Ecosys-Gerät"
        let platform = (body["platform"] as? String) ?? "unbekannt"
        return LANDiscoveredDevice(
            name: sanitizedDeviceName(rawName),
            platform: sanitizedDeviceName(platform),
            host: host,
            port: port
        )
    }
}

/// Probes the local IPv4 subnet for Ecosys LAN listeners. The subnet is capped
/// to the caller's /24 so a scan needs at most 254 short unicast TCP probes. No
/// multicast, broadcast or Bonjour is used, so neither the multicast entitlement
/// nor NSBonjourServices is needed; local network access is covered by
/// NSLocalNetworkUsageDescription and works with a free Apple ID.
enum LANDiscovery {
    static func localSubnetHosts() -> [String] {
        var interfaces: [(name: String, address: String, mask: String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let pointer = cursor {
            defer { cursor = pointer.pointee.ifa_next }
            let flags = Int32(bitPattern: pointer.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let address = pointer.pointee.ifa_addr,
                  address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: pointer.pointee.ifa_name)
            if name.hasPrefix("utun") || name.hasPrefix("awdl") || name.hasPrefix("llw") || name.hasPrefix("bridge") {
                continue
            }
            var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &hostBuffer,
                socklen_t(hostBuffer.count),
                nil,
                0,
                NI_NUMERICHOST
            ) == 0 else { continue }
            let ip = String(cString: hostBuffer)
            if ip.hasPrefix("169.254.") || ip.hasPrefix("127.") { continue }
            // A missing or unreadable netmask must not drop the Wi-Fi interface.
            // The scan caps every subnet to /24 anyway, so that is the fallback.
            var mask = "255.255.255.0"
            if let maskAddress = pointer.pointee.ifa_netmask,
               maskAddress.pointee.sa_family == UInt8(AF_INET) {
                var maskBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    maskAddress,
                    socklen_t(maskAddress.pointee.sa_len),
                    &maskBuffer,
                    socklen_t(maskBuffer.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let candidate = String(cString: maskBuffer)
                    if candidate.split(separator: ".").count == 4 {
                        mask = candidate
                    }
                }
            }
            interfaces.append((name, ip, mask))
        }

        let preferred = interfaces.filter { $0.name.hasPrefix("en") }
        // Prefer Wi-Fi/Ethernet. Without such an interface (Wi-Fi is off and the
        // phone only has cellular) there is no local network to probe.
        guard !preferred.isEmpty else { return [] }
        var hosts: [String] = []
        var seen = Set<String>()
        for iface in preferred.prefix(2) {
            let ipOctets = iface.address.split(separator: ".").compactMap { UInt32($0) }
            let maskOctets = iface.mask.split(separator: ".").compactMap { UInt32($0) }
            guard ipOctets.count == 4, maskOctets.count == 4 else { continue }
            let ip = (ipOctets[0] << 24) | (ipOctets[1] << 16) | (ipOctets[2] << 8) | ipOctets[3]
            let mask = (maskOctets[0] << 24) | (maskOctets[1] << 16) | (maskOctets[2] << 8) | maskOctets[3]
            guard mask != 0 else { continue }
            let network = ip & mask
            let broadcast = network | ~mask
            var start = network + 1
            var end = broadcast - 1
            guard end >= start else { continue }
            if UInt64(end) - UInt64(start) > 253 {
                let base = ip & 0xFFFF_FF00
                start = base + 1
                end = base + 254
            }
            var address = start
            while address <= end {
                defer { address += 1 }
                if address == ip { continue }
                let host = "\((address >> 24) & 0xFF).\((address >> 16) & 0xFF).\((address >> 8) & 0xFF).\(address & 0xFF)"
                if seen.insert(host).inserted {
                    hosts.append(host)
                }
                if hosts.count >= 254 { break }
            }
            if hosts.count >= 254 { break }
        }
        return hosts
    }

    static func scan(
        port: UInt16 = LANProtocol.defaultPort,
        timeout: TimeInterval = LANProtocol.probeTimeout,
        completion: @escaping ([LANDiscoveredDevice]) -> Void
    ) {
        let hosts = localSubnetHosts()
        guard !hosts.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        let session = LANScanSession(hosts: hosts, port: nwPort, timeout: timeout, completion: completion)
        session.start()
    }
}

/// Runs the subnet probes fully asynchronously on one serial queue. An earlier
/// version blocked a worker thread on a semaphore for every probed host, which
/// exhausted the dispatch thread pool: the Network.framework callbacks (also
/// scheduled on the global queue) could not run, and almost every probe timed
/// out, so no device was ever found even with local network permission granted.
private final class LANScanSession {
    private let queue = DispatchQueue(label: "com.tomologaming.ecosys.lan.discovery")
    private let hosts: [String]
    private let port: NWEndpoint.Port
    private let timeout: TimeInterval
    private let completion: ([LANDiscoveredDevice]) -> Void

    private var nextIndex = 0
    private var activeProbes = 0
    private var openConnections: [ObjectIdentifier: NWConnection] = [:]
    private var pendingTimeouts: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var found: [LANDiscoveredDevice] = []
    private var finished = false

    init(hosts: [String], port: NWEndpoint.Port, timeout: TimeInterval, completion: @escaping ([LANDiscoveredDevice]) -> Void) {
        self.hosts = hosts
        self.port = port
        self.timeout = timeout
        self.completion = completion
    }

    /// The connection handlers below capture this session strongly, so it
    /// stays alive until the last probe is finished and `finish()` clears them.
    func start() {
        queue.async {
            self.pump()
        }
    }

    private func pump() {
        guard !finished else { return }
        while activeProbes < LANProtocol.maximumConcurrentProbes, nextIndex < hosts.count {
            let host = hosts[nextIndex]
            nextIndex += 1
            activeProbes += 1
            startProbe(host: host)
        }
        if activeProbes == 0 && nextIndex >= hosts.count {
            finish()
        }
    }

    private func startProbe(host: String) {
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let key = ObjectIdentifier(connection)
        openConnections[key] = connection

        let deadline = DispatchWorkItem {
            self.completeProbe(key: key, connection: connection, device: nil)
        }
        pendingTimeouts[key] = deadline
        queue.asyncAfter(deadline: .now() + timeout, execute: deadline)

        var buffer = Data()

        func receiveMore() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                if let data {
                    buffer.append(data)
                }
                if buffer.count > LANProtocol.maximumProbeResponseBytes {
                    self.completeProbe(key: key, connection: connection, device: nil)
                    return
                }
                if let device = LANDeviceInfo.parseInfoResponse(buffer, host: host) {
                    self.completeProbe(key: key, connection: connection, device: device)
                    return
                }
                if isComplete || error != nil {
                    self.completeProbe(key: key, connection: connection, device: nil)
                    return
                }
                receiveMore()
            }
        }

        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                connection.send(content: LANProtocol.discoveryRequest, completion: .contentProcessed { error in
                    if error != nil {
                        self.completeProbe(key: key, connection: connection, device: nil)
                    } else {
                        receiveMore()
                    }
                })
            case .failed, .cancelled:
                self.completeProbe(key: key, connection: connection, device: nil)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func completeProbe(key: ObjectIdentifier, connection: NWConnection, device: LANDiscoveredDevice?) {
        // Ignores duplicate completions from timeout, state change and receive.
        guard openConnections.removeValue(forKey: key) != nil else { return }
        pendingTimeouts.removeValue(forKey: key)?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        if let device, !found.contains(where: { $0.host == device.host && $0.port == device.port }) {
            found.append(device)
        }
        activeProbes -= 1
        pump()
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        for connection in openConnections.values {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        openConnections.removeAll()
        for work in pendingTimeouts.values {
            work.cancel()
        }
        pendingTimeouts.removeAll()
        let result = found.sorted { lhs, rhs in
            lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        DispatchQueue.main.async {
            self.completion(result)
        }
    }
}

/// Listens on the LAN port in the main app. Incoming discovery probes receive
/// the public device info document; any other connection is handed to the
/// BluetoothManager as an unauthenticated transport that must complete the
/// same Noise XX/SAS flow as Bluetooth before any application data is allowed.
final class LANListener {
    let port: UInt16
    private let infoProvider: () -> Data
    private var listener: NWListener?
    private let queue = DispatchQueue.main

    /// Called on the main queue when an inbound connection starts with binary
    /// (non-HTTP) bytes. The receiver owns the connection from that point on.
    var onInboundNoise: ((NWConnection, Data) -> Void)?
    var onStateChange: ((String) -> Void)?

    init(port: UInt16 = LANProtocol.defaultPort, infoProvider: @escaping () -> Data) {
        self.port = port
        self.infoProvider = infoProvider
    }

    func start() {
        guard listener == nil else { return }
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        do {
            let newListener = try NWListener(using: parameters, on: nwPort)
            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed(let error):
                    self?.onStateChange?("WLAN-Empfang nicht verfügbar: \(error.localizedDescription)")
                    self?.listener?.cancel()
                    self?.listener = nil
                case .cancelled:
                    self?.listener = nil
                default:
                    break
                }
            }
            listener = newListener
            newListener.start(queue: queue)
        } catch {
            onStateChange?("WLAN-Empfang nicht verfügbar: \(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.newConnectionHandler = nil
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        classify(connection, buffer: Data())
    }

    private func classify(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffer
            if let data {
                buffer.append(data)
            }
            if buffer.count > LANProtocol.maximumProbeRequestBytes {
                connection.cancel()
                return
            }
            if let first = buffer.first {
                if first == 0x47 { // 'G': HTTP-style discovery probe (Noise handshake messages never start with this byte)
                    if buffer.range(of: Data("\r\n\r\n".utf8)) != nil || isComplete || error != nil {
                        self.respondToProbe(connection)
                    } else {
                        self.classify(connection, buffer: buffer)
                    }
                    return
                }
                self.onInboundNoise?(connection, buffer)
                return
            }
            if isComplete || error != nil {
                connection.cancel()
                return
            }
            self.classify(connection, buffer: buffer)
        }
    }

    private func respondToProbe(_ connection: NWConnection) {
        let body = infoProvider()
        let header = "HTTP/1.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
