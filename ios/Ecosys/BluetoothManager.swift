import Foundation
import CoreBluetooth
import Network
import UIKit
import Combine

/// Explicit discovery and send path selected by the user. There is no automatic
/// fallback between Bluetooth and the local network.
enum EcosysSearchRoute: String, CaseIterable, Equatable {
    case bluetooth
    case network

    var title: String {
        switch self {
        case .bluetooth: return "Bluetooth"
        case .network: return "Netzwerk"
        }
    }

    var symbol: String {
        switch self {
        case .bluetooth: return "antenna.radiowaves.left.and.right"
        case .network: return "wifi"
        }
    }

    var connectHint: String {
        switch self {
        case .bluetooth: return "Baut eine Verbindung per Bluetooth Low Energy auf."
        case .network: return "Baut eine Verbindung im selben lokalen Netzwerk auf."
        }
    }
}

struct EcosysDevice: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let icon: String
    let peripheral: CBPeripheral?
    let lanHost: String?
    let lanPort: UInt16?

    /// Path that discovered this device. Used to keep search results and the
    /// explicit send path strictly separated.
    var route: EcosysSearchRoute {
        lanHost != nil ? .network : .bluetooth
    }

    init(peripheral: CBPeripheral, name: String, detail: String, icon: String) {
        self.id = peripheral.identifier
        self.name = name
        self.detail = detail
        self.icon = icon
        self.peripheral = peripheral
        self.lanHost = nil
        self.lanPort = nil
    }

    init(lanHost: String, lanPort: UInt16, name: String, detail: String, icon: String = "wifi") {
        self.id = UUID()
        self.name = name
        self.detail = detail
        self.icon = icon
        self.peripheral = nil
        self.lanHost = lanHost
        self.lanPort = lanPort
    }
}

enum EcosysBLETransportError: Error, LocalizedError {
    case transportBusy
    case messageTooLarge
    case invalidPacketLimit(Int)
    case noActiveTransport

    var errorDescription: String? {
        switch self {
        case .transportBusy:
            return "Der BLE-Sendepuffer ist ausgelastet."
        case .messageTooLarge:
            return "Die Noise-Nachricht ist zu groß."
        case .invalidPacketLimit(let limit):
            return "Das ausgehandelte BLE-Schreiblimit (\(limit) Bytes) ist zu klein."
        case .noActiveTransport:
            return "Kein aktiver BLE-Transport für das Senden verfügbar."
        }
    }
}

final class BluetoothManager: NSObject, ObservableObject {
    static let serviceUUID = CBUUID(string: "6E6F4D4F-0002-4D4F-4D4F-45434F595300")
    static let txUUID = CBUUID(string: "6E6F4D4F-0003-4D4F-4D4F-45434F595300")
    static let rxUUID = CBUUID(string: "6E6F4D4F-0004-4D4F-4D4F-45434F595300")
    /// Read-only characteristic that exposes the peripheral's published L2CAP PSM
    /// (2 bytes, little-endian) to iOS peers. Windows peers ignore it and use GATT.
    static let psmUUID = CBUUID(string: "6E6F4D4F-0005-4D4F-4D4F-45434F595300")

    /// UserDefaults key holding the encoded history, the same document the other clients keep.
    static let peersKey = "knownPeers"

    @Published private(set) var bluetoothDevices: [EcosysDevice] = []
    @Published private(set) var networkDevices: [EcosysDevice] = []
    @Published var status = "Bluetooth wird initialisiert…"
    @Published var lastMessage: String?
    @Published private(set) var isScanningBluetooth = false
    @Published private(set) var isScanningNetwork = false

    /// Combined view for status/animations. Search results stay separated in
    /// `bluetoothDevices` and `networkDevices`.
    var devices: [EcosysDevice] { bluetoothDevices + networkDevices }
    var isScanning: Bool { isScanningBluetooth || isScanningNetwork }

    func devices(for route: EcosysSearchRoute) -> [EcosysDevice] {
        switch route {
        case .bluetooth: return bluetoothDevices
        case .network: return networkDevices
        }
    }

    func isScanning(_ route: EcosysSearchRoute) -> Bool {
        switch route {
        case .bluetooth: return isScanningBluetooth
        case .network: return isScanningNetwork
        }
    }
    @Published private(set) var isReady = false
    @Published private(set) var connectedName: String?
    @Published private(set) var hasPeerSubscriber = false
    @Published private(set) var pendingPairingCode: String?
    @Published private(set) var isNoiseAuthenticated = false
    @Published private(set) var areApplicationFramesReady = false
    /// Changes whenever a fresh Noise session becomes authorized or is closed.
    @Published private(set) var authenticatedSessionID: UUID?
    /// Stable device ID (`noise-…`) derived by Rust from the authenticated remote Noise key.
    @Published private(set) var authenticatedPeerDeviceID: String?
    /// Display name learned from the authenticated HELLO of the active session.
    @Published private(set) var authenticatedPeerName: String?
    /// Platform reported in the authenticated HELLO of the active session.
    @Published private(set) var authenticatedPeerPlatform: String?
    /// Last fail-closed security/handshake error, if any. Cleared on a fresh
    /// handshake, successful authorization or manual reset.
    @Published private(set) var lastSecurityError: String?

    /// Authenticated payloads are valid only during this synchronous callback.
    var onSecurePayloadReceived: ((Data) -> Void)?

    /// Main-app-only callback for Rust-validated clipboard envelopes. The Share
    /// Extension never installs it (and has no pasteboard coordinator).
    var onClipboardEnvelope: ((Data) -> Void)?

    /// Parsed file-transfer messages from an authenticated, peer-bound envelope.
    /// The parsed value already contains copied bytes; it is safe to hand it to
    /// the main-actor transfer coordinator after the plaintext buffer is wiped.
    var onFileTransferMessage: ((IOSFileTransferWire) -> Void)?


    /// Authenticated Continuity-Camera control and frame messages (`video.*`).
    /// Called synchronously on the main queue with the validated payload object.
    var onVideoMessage: ((String, [String: Any]) -> Void)?

    /// Local history and legacy UI approvals. An approval is not cryptographic trust.
    @Published private(set) var knownPeers: [KnownPeer] = []

    /// Confirmed known devices (Noise-key-bound) from the shared Rust store.
    @Published private(set) var knownDevices: [KnownDevice] = []
    /// Clear message for the UI when a known device cannot be reached or renamed.
    @Published var knownDeviceMessage: String?
    /// Explicit warning when a known device presents a different Noise key.
    @Published var keyChangeWarning: String?

    /// User-facing text sends are enabled only while the authorized encrypted frame path is live.
    var canSend: Bool { canExchangeAuthenticatedFrames && secureNoiseSession != nil }

    var canExchangeAuthenticatedFrames: Bool {
        isNoiseAuthenticated && areApplicationFramesReady
    }

    /// The BLE transport is connected, but this alone never authorizes messages.
    var isTransportConnected: Bool { connectedName != nil || hasPeerSubscriber }

    /// Emits whenever transport availability inputs change. Subscribers read
    /// `isTransportConnected` to get the combined current state.
    var transportConnectionPublisher: AnyPublisher<Void, Never> {
        Publishers.Merge(
            $connectedName.map { _ in Void() },
            $hasPeerSubscriber.map { _ in Void() }
        ).eraseToAnyPublisher()
    }

    var pairingCodePublisher: AnyPublisher<String?, Never> {
        $pendingPairingCode.eraseToAnyPublisher()
    }

    var authenticatedSessionPublisher: AnyPublisher<UUID?, Never> {
        $authenticatedSessionID.eraseToAnyPublisher()
    }

    var securityErrorPublisher: AnyPublisher<String?, Never> {
        $lastSecurityError.eraseToAnyPublisher()
    }

    var readyPublisher: AnyPublisher<Bool, Never> {
        $isReady.eraseToAnyPublisher()
    }

    /// Transport of the current connection for status text ("WLAN", "L2CAP" or "BLE-GATT").
    var activeTransportName: String {
        switch transportMode {
        case .l2cap: return "L2CAP"
        case .lan: return "WLAN"
        case .gatt: return "BLE-GATT"
        }
    }

    /// True while a WLAN/LAN connection is being established or active.
    var isLANTransportActive: Bool {
        transportMode == .lan || lanConnection != nil
    }

    /// Path of the active transport, or nil when no transport is connected.
    var activeTransportRoute: EcosysSearchRoute? {
        if lanConnection != nil || transportMode == .lan { return .network }
        if isTransportConnected { return .bluetooth }
        return nil
    }

    private let peerStore: KnownPeers
    private let knownDeviceStore: KnownDeviceStore?
    private var pendingKnownDevice: KnownDevice?
    private var pendingKnownAddress: String?
    private var knownDeviceSearchStarted = false
    private var knownDeviceFallbackWorkItem: DispatchWorkItem?
    private var knownDeviceSearchWorkItem: DispatchWorkItem?
    private var keyChangeWarningDeviceID: String?
    private var keyChangeAliasDeviceID: String?
    private let trustRecency = IOSNoiseTrustRecencyStore()
    private var central: CBCentralManager!
    private var connected: CBPeripheral?
    private var txCharacteristic: CBCharacteristic?
    private var rxCharacteristic: CBCharacteristic?
    private let noiseIdentityStore = IOSNoiseIdentityStore()
    private let pairingAttemptLimiter = IOSPairingAttemptLimiter()
    /// The GATT subscribe and the L2CAP open of one connection are steps of the
    /// same pairing attempt and must not consume two limiter tokens.
    private let responderAttemptDedupeWindow: TimeInterval = 30
    /// Set when a GATT subscription arrives while an L2CAP channel already
    /// carries the session, so a later L2CAP close can resume on GATT without
    /// tearing down the live L2CAP transport.
    private var peripheralGATTSubscriptionDuringL2CAP = false
    private var noiseHandshake: IOSNoiseHandshake?
    private var pendingNoiseSession: IOSNoisePendingSession?
    private var secureNoiseSession: IOSNoiseSecureSession?
    private var noiseRole: IOSNoiseRole?
    private var localPairingConfirmed = false
    private var remotePairingConfirmed = false
    private var handshakeTimeout: DispatchWorkItem?
    private var activePeripheralCentralID: UUID?
    private var activePeripheralCentral: CBCentral?
    private var peripheralManager: CBPeripheralManager!
    private var peripheralService: CBMutableService?
    private var peripheralTxCharacteristic: CBMutableCharacteristic?
    private var peripheralRxCharacteristic: CBMutableCharacteristic?

    private static let centralRestoreIdentifier = "com.tomologaming.ecosys.ble.central.v1"
    private static let peripheralRestoreIdentifier = "com.tomologaming.ecosys.ble.peripheral.v1"

    // Transport fragmentation and bounded output queue. Only one message is
    // fragmented and written at a time; at most eight small control envelopes
    // may wait behind it. A 32 KiB file chunk is one Noise message split into
    // negotiated ATT-sized fragments, not eight copies of the chunk.
    private let maximumQueuedTransportMessages = 8
    private var queuedTransportMessages: [Data] = []
    private var outgoingFragments: [Data] = []
    private var outgoingFragmentIndex = 0
    private var isAwaitingCentralWrite = false
    private var isAwaitingCentralWriteReady = false
    private var isAwaitingPeripheralReady = false
    private var incomingReassembler = BLEFragmentCodec.Reassembler()
    private var scanUsesServiceFilter = false

    // Optional fast path for byte-stream transports. CoreBluetooth L2CAP
    // connection-oriented channels (iOS <-> iOS) carry the same Noise handshake
    // and encrypted frames with a 4-byte length prefix, without the ATT
    // 185-byte packetization. GATT remains the fallback and the transport for
    // Windows peers (which have no L2CAP PSM characteristic).
    private enum TransportMode { case gatt, l2cap, lan }
    private var transportMode: TransportMode = .gatt
    private var l2capChannel: CBL2CAPChannel?
    private var l2capInputStream: InputStream?
    private var l2capOutputStream: OutputStream?
    private var l2capRole: IOSNoiseRole?
    private var l2capInputOpen = false
    private var l2capOutputOpen = false
    private var l2capReassembler = L2CAPStreamCodec.Reassembler()
    private var l2capWriteBuffer = Data()
    private var l2capWriteOffset = 0
    private var l2capPSM: CBL2CAPPSM?
    private var psmCharacteristic: CBMutableCharacteristic?
    private var l2capPublishRequested = false
    private var l2capPublishFinished = false
    private var l2capPublishFallbackWorkItem: DispatchWorkItem?
    private var startedGATTInitiator = false
    private var l2capFallbackWorkItem: DispatchWorkItem?
    private var l2capHandshakeWorkItem: DispatchWorkItem?
    private let maximumQueuedL2CAPWriteBytes = 512 * 1024
    private let l2capFallbackDelay: TimeInterval = 4.0
    private let l2capHandshakeFallbackDelay: TimeInterval = 6

    // WLAN/LAN fast path (LocalSend-inspired, Ecosys Noise-authenticated).
    // Only the main app listens; the Share Extension only scans and connects
    // as initiator. All LAN connections use the same Noise state machine as BLE.
    private var lanListener: LANListener?
    private var lanConnection: NWConnection?
    private var lanRole: IOSNoiseRole?
    private var lanReassembler = LANStreamCodec.Reassembler()
    private var lanWriteBuffer = Data()
    private var lanWriteInFlight = false
    private var lanConnectTimeout: DispatchWorkItem?
    private let maximumQueuedLANWriteBytes = 512 * 1024
    private var bluetoothScanGeneration = 0
    private var networkScanGeneration = 0

    /// The main app uses state restoration identifiers for background BLE.
    /// The Share Extension runs foreground-only and opts out so both processes
    /// never compete for the same CoreBluetooth restoration slot.
    init(restoreIdentifiers: Bool = true) {
        peerStore = KnownPeers(json: UserDefaults.standard.string(forKey: BluetoothManager.peersKey))
        knownDeviceStore = try? KnownDeviceStore()
        super.init()
        knownPeers = peerStore.list
        knownDevices = knownDeviceStore?.list() ?? []
        if restoreIdentifiers {
            // The main app answers LAN discovery probes and accepts inbound
            // WLAN Noise sessions while it is active. The Share Extension
            // (restoreIdentifiers == false) only scans and starts connections.
            let listener = LANListener(port: LANProtocol.defaultPort) {
                LANDeviceInfo.infoBody(
                    port: LANProtocol.defaultPort,
                    name: LANDeviceInfo.localDisplayName(),
                    platform: "ios"
                )
            }
            listener.onInboundNoise = { [weak self] connection, initial in
                self?.handleInboundLAN(connection, initialData: initial)
            }
            listener.onStateChange = { [weak self] message in
                self?.status = message
            }
            lanListener = listener
            listener.start()
        }
        onSecurePayloadReceived = { [weak self] payload in
            self?.handleSecurePayload(payload)
        }
        let centralOptions: [String: Any]? = restoreIdentifiers
            ? [CBCentralManagerOptionRestoreIdentifierKey: BluetoothManager.centralRestoreIdentifier]
            : nil
        let peripheralOptions: [String: Any]? = restoreIdentifiers
            ? [CBPeripheralManagerOptionRestoreIdentifierKey: BluetoothManager.peripheralRestoreIdentifier]
            : nil
        central = CBCentralManager(delegate: self, queue: .main, options: centralOptions)
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main, options: peripheralOptions)
    }

    // MARK: - Scanning

    /// Starts only the Bluetooth (BLE) discovery path. It never searches the
    /// local network and never clears the network search results.
    private func beginBluetoothSearch(serviceFiltered: Bool) {
        bluetoothDevices.removeAll()
        isScanningBluetooth = true
        bluetoothScanGeneration += 1
        let generation = bluetoothScanGeneration
        status = "Suche per Bluetooth nach Ecosys-Geräten…"
        if central.state == .poweredOn {
            scanUsesServiceFilter = serviceFiltered
            central.stopScan()
            // Do not filter at the controller level for the manual scan. Some
            // Windows BLE stacks omit the service UUID from the first advertisement.
            // A service filter is required for CoreBluetooth background scanning.
            central.scanForPeripherals(withServices: serviceFiltered ? [Self.serviceUUID] : nil, options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: false
            ])
        } else {
            scanUsesServiceFilter = false
            isScanningBluetooth = false
            status = "Bluetooth ist ausgeschaltet oder nicht verfügbar."
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.isScanningBluetooth, self.bluetoothScanGeneration == generation else { return }
            self.stopBluetoothSearch()
        }
    }

    /// Starts only the local-network discovery path. It also works while
    /// Bluetooth is off and never clears the Bluetooth search results.
    private func beginNetworkSearch() {
        networkDevices.removeAll()
        isScanningNetwork = true
        networkScanGeneration += 1
        let generation = networkScanGeneration
        lanListener?.start()
        status = "Suche im selben Netzwerk nach Ecosys-Geräten…"
        scanLAN(generation: generation, allowRetry: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.isScanningNetwork, self.networkScanGeneration == generation else { return }
            self.stopNetworkSearch()
        }
    }

    /// Probes the local IPv4 subnet and stores only network results in
    /// `networkDevices`, so Bluetooth results can never leak into this list.
    private func scanLAN(generation: Int, allowRetry: Bool) {
        LANDiscovery.scan { [weak self] peers in
            guard let self, self.isScanningNetwork, self.networkScanGeneration == generation else { return }
            var added = false
            for peer in peers {
                if self.networkDevices.contains(where: { $0.lanHost == peer.host && $0.lanPort == peer.port }) {
                    continue
                }
                self.networkDevices.append(EcosysDevice(
                    lanHost: peer.host,
                    lanPort: peer.port,
                    name: peer.name,
                    detail: "Netzwerk · gleiches lokales Netz"
                ))
                added = true
            }
            if added {
                self.status = "\(self.networkDevices.count) Gerät(e) im Netzwerk gefunden"
                self.tryConnectDiscoveredKnownDevice()
            }
            // The first scan can coincide with the iOS local-network permission
            // prompt. If nothing was found, probe once more while the search runs.
            if allowRetry && peers.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    guard let self, self.isScanningNetwork, self.networkScanGeneration == generation else { return }
                    self.scanLAN(generation: generation, allowRetry: false)
                }
            }
        }
    }

    /// Public explicit Bluetooth search (main app).
    func scanBluetooth() {
        beginBluetoothSearch(serviceFiltered: false)
    }

    /// Public explicit network search (main app).
    func scanNetwork() {
        beginNetworkSearch()
    }

    func scan(_ route: EcosysSearchRoute) {
        switch route {
        case .bluetooth: scanBluetooth()
        case .network: scanNetwork()
        }
    }

    /// Explicit route-bound search used while a transfer/send flow is active.
    /// Bluetooth uses the service-filtered BLE scan; network uses LAN discovery.
    func scanForTransfer(_ route: EcosysSearchRoute) {
        switch route {
        case .bluetooth: beginBluetoothSearch(serviceFiltered: true)
        case .network: beginNetworkSearch()
        }
    }

    private func stopBluetoothSearch() {
        if central.state == .poweredOn {
            central.stopScan()
        }
        isScanningBluetooth = false
        bluetoothScanGeneration += 1
        finishSearchStatusIfIdle()
    }

    private func stopNetworkSearch() {
        isScanningNetwork = false
        networkScanGeneration += 1
        finishSearchStatusIfIdle()
    }

    private func finishSearchStatusIfIdle() {
        guard !isScanningBluetooth, !isScanningNetwork, connected == nil, lanConnection == nil else { return }
        if bluetoothDevices.isEmpty && networkDevices.isEmpty {
            status = "Keine Ecosys-Geräte gefunden"
        } else if networkDevices.isEmpty {
            status = "\(bluetoothDevices.count) Gerät(e) per Bluetooth gefunden"
        } else if bluetoothDevices.isEmpty {
            status = "\(networkDevices.count) Gerät(e) im Netzwerk gefunden"
        } else {
            status = "\(bluetoothDevices.count) per Bluetooth, \(networkDevices.count) im Netzwerk gefunden"
        }
    }

    /// Stops both discovery paths. Results already found stay in their lists.
    func stopScan() {
        if central.state == .poweredOn {
            central.stopScan()
        }
        isScanningBluetooth = false
        isScanningNetwork = false
        bluetoothScanGeneration += 1
        networkScanGeneration += 1
        finishSearchStatusIfIdle()
    }

    // MARK: - Connection

    func connect(to device: EcosysDevice) {
        // Connecting stops both discovery paths; the device's own transport is
        // selected by its discovered path (LAN host or BLE peripheral).
        if isScanning { stopScan() }
        if let target = pendingKnownDevice,
           device.name.lowercased() != target.name.lowercased() {
            cancelKnownDeviceAttempt()
        }
        knownDeviceMessage = nil
        if let host = device.lanHost, let port = device.lanPort {
            connectLAN(host: host, port: port, name: device.name)
            return
        }
        guard let peripheral = device.peripheral else { return }
        if transportMode == .lan || lanConnection != nil {
            disconnect()
        }
        if let current = connected, current.identifier != peripheral.identifier {
            central.cancelPeripheralConnection(current)
            // Switching devices is a new transport. Discard the previous Noise
            // session, SAS state and any L2CAP channel so the next handshake can
            // never collide with an old secure session.
            resetNoiseState()
        }
        if let current = connected, current.identifier == peripheral.identifier {
            disconnect()
            return
        }

        guard pairingAttemptLimiter.tryAcquire(peerID: peripheral.identifier.uuidString) else {
            status = "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."
            return
        }
        pendingKnownAddress = "ble:\(peripheral.identifier.uuidString)"
        status = "Verbinde mit \(device.name)…"
        connected = peripheral
        txCharacteristic = nil
        rxCharacteristic = nil
        startedGATTInitiator = false
        l2capFallbackWorkItem?.cancel()
        l2capFallbackWorkItem = nil
        l2capHandshakeWorkItem?.cancel()
        l2capHandshakeWorkItem = nil
        peripheral.delegate = self
        central.connect(peripheral, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
    }

    func disconnect() {
        if let current = connected {
            central.cancelPeripheralConnection(current)
        }
        connected = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        hasPeerSubscriber = false
        activePeripheralCentralID = nil
        activePeripheralCentral = nil
        cancelKnownDeviceAttempt()
        resetNoiseState()
        connectedName = nil
        knownDeviceMessage = nil
        status = "Bereit"
    }

    // MARK: - Confirmed known devices (direct connect)

    /// Connects directly to a previously confirmed device. Only devices from the
    /// known-device store can use this path; unknown devices still need the
    /// explicit search and SAS confirmation. The stored address is tried first;
    /// if it fails, a short search looks for the device at a new address.
    func connectKnownDevice(_ device: KnownDevice) {
        guard device.publicKey.count == 32 else { return }
        if isScanning { stopScan() }
        cancelKnownDeviceAttempt()
        knownDeviceMessage = nil
        if tryDirectConnectToKnownDevice(device) {
            pendingKnownDevice = device
            knownDeviceSearchStarted = false
            scheduleKnownDeviceFallback(for: device)
            return
        }
        pendingKnownDevice = device
        beginShortKnownDeviceSearch(for: device)
    }

    func renameKnownDevice(_ device: KnownDevice, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            knownDeviceMessage = "Bitte einen Namen eingeben."
            return
        }
        guard trimmed != device.name else { return }
        guard let store = knownDeviceStore, store.rename(id: device.id, name: trimmed) else {
            knownDeviceMessage = "Das Gerät konnte nicht umbenannt werden."
            return
        }
        if let peer = peerStore.find(device.id) {
            _ = peerStore.record(id: device.id, name: trimmed, platform: peer.platform, now: peer.lastSeen)
            savePeers()
            knownPeers = peerStore.list
        }
        knownDevices = store.list()
        knownDeviceMessage = nil
        status = "Gerät umbenannt in \(trimmed)"
    }

    /// Removes the known-device entry, the old Noise key pin and the history
    /// entry. The next connection therefore requires a fresh SAS confirmation.
    func forgetKnownDevice(_ device: KnownDevice) {
        guard let store = knownDeviceStore else {
            knownDeviceMessage = KnownDeviceStoreError.unavailable.localizedDescription
            return
        }
        var keyRemovalError: Error?
        _ = store.forget(id: device.id)
        do {
            try noiseIdentityStore.forgetTrustedKey(device.publicKey)
        } catch {
            keyRemovalError = error
        }
        _ = peerStore.forget(device.id)
        savePeers()
        knownPeers = peerStore.list
        knownDevices = store.list()
        if pendingKnownDevice?.id == device.id {
            cancelKnownDeviceAttempt()
        }
        if let keyRemovalError {
            knownDeviceMessage = "\(device.name) wurde aus der Liste entfernt, aber der Bestätigungsschlüssel konnte nicht gelöscht werden: \(keyRemovalError.localizedDescription)"
        } else {
            knownDeviceMessage = "\(device.name) wurde vergessen. Beim nächsten Verbinden ist wieder ein Sicherheitscode nötig."
        }
        status = "\(device.name) vergessen"
    }

    private func tryDirectConnectToKnownDevice(_ device: KnownDevice) -> Bool {
        guard let address = device.lastAddress?.trimmingCharacters(in: .whitespacesAndNewlines),
              !address.isEmpty else { return false }
        if address.hasPrefix("lan:") {
            let suffix = String(address.dropFirst("lan:".count))
            guard let separator = suffix.lastIndex(of: ":"),
                  let port = UInt16(suffix[suffix.index(after: separator)...]) else { return false }
            let host = String(suffix[..<separator])
            guard !host.isEmpty else { return false }
            connectLAN(host: host, port: port, name: device.name)
            return true
        }
        if address.hasPrefix("ble:"),
           let uuid = UUID(uuidString: String(address.dropFirst("ble:".count))) {
            let peripherals = central.retrievePeripherals(withIdentifiers: [uuid])
            guard let peripheral = peripherals.first else { return false }
            let discovered = EcosysDevice(
                peripheral: peripheral,
                name: device.name,
                detail: "Bluetooth Low Energy",
                icon: "antenna.radiowaves.left.and.right"
            )
            connect(to: discovered)
            pendingKnownAddress = "ble:\(peripheral.identifier.uuidString)"
            return true
        }
        return false
    }

    private func scheduleKnownDeviceFallback(for device: KnownDevice) {
        knownDeviceFallbackWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingKnownDevice?.id == device.id, !self.isNoiseAuthenticated else { return }
            self.handleKnownDeviceConnectionFailureIfNeeded()
        }
        knownDeviceFallbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: work)
    }

    private func handleKnownDeviceConnectionFailureIfNeeded() {
        guard let target = pendingKnownDevice, !isNoiseAuthenticated else { return }
        guard !knownDeviceSearchStarted else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingKnownDevice?.id == target.id, !self.isNoiseAuthenticated else { return }
            self.beginShortKnownDeviceSearch(for: target)
        }
    }

    private func beginShortKnownDeviceSearch(for device: KnownDevice) {
        guard pendingKnownDevice?.id == device.id, !isNoiseAuthenticated else { return }
        cancelKnownDeviceTimers()
        knownDeviceSearchStarted = true
        status = "Suche kurz nach \(device.name)…"
        let address = device.lastAddress ?? ""
        if address.hasPrefix("lan:") {
            scanNetwork()
        } else if address.hasPrefix("ble:") {
            scanBluetooth()
        } else {
            scanNetwork()
            scanBluetooth()
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingKnownDevice?.id == device.id, !self.isNoiseAuthenticated else { return }
            self.tryConnectDiscoveredKnownDevice()
            guard self.pendingKnownDevice?.id == device.id, !self.isNoiseAuthenticated else { return }
            self.failKnownDeviceUnreachable()
        }
        knownDeviceSearchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    /// Matches only a discovered device with the stored known-device name.
    private func tryConnectDiscoveredKnownDevice() {
        guard let target = pendingKnownDevice, !isNoiseAuthenticated else { return }
        let wanted = target.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !wanted.isEmpty else { return }
        let lan = networkDevices.first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
        }
        let ble = bluetoothDevices.first {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == wanted
        }
        guard let matched = lan ?? ble else { return }
        let address = connectionAddress(for: matched)
        cancelKnownDeviceTimers()
        connect(to: matched)
        // connect(to:) may cancel a previous attempt internally; keep the target
        // alive for this explicit known-device connection.
        pendingKnownDevice = target
        pendingKnownAddress = address
        knownDeviceSearchStarted = true
        scheduleKnownDeviceSearchDeadline(for: target)
    }

    private func scheduleKnownDeviceSearchDeadline(for device: KnownDevice) {
        knownDeviceSearchWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingKnownDevice?.id == device.id, !self.isNoiseAuthenticated else { return }
            self.failKnownDeviceUnreachable()
        }
        knownDeviceSearchWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 12, execute: work)
    }

    private func failKnownDeviceUnreachable() {
        let name = pendingKnownDevice?.name ?? "Das Gerät"
        if isScanning { stopScan() }
        cancelKnownDeviceTimers()
        pendingKnownDevice = nil
        pendingKnownAddress = nil
        knownDeviceSearchStarted = false
        let message = "„\(name)“ ist nicht erreichbar. Prüfe, ob Ecosys auf dem anderen Gerät geöffnet ist und beide Geräte im selben WLAN sind."
        knownDeviceMessage = message
        status = message
    }

    private func connectionAddress(for device: EcosysDevice) -> String? {
        if let host = device.lanHost, let port = device.lanPort {
            return "lan:\(host):\(port)"
        }
        if let peripheral = device.peripheral {
            return "ble:\(peripheral.identifier.uuidString)"
        }
        return nil
    }

    private func cancelKnownDeviceTimers() {
        knownDeviceFallbackWorkItem?.cancel()
        knownDeviceFallbackWorkItem = nil
        knownDeviceSearchWorkItem?.cancel()
        knownDeviceSearchWorkItem = nil
    }

    private func cancelKnownDeviceAttempt() {
        cancelKnownDeviceTimers()
        pendingKnownDevice = nil
        pendingKnownAddress = nil
        knownDeviceSearchStarted = false
    }

    /// Stores or refreshes the known device only after Noise authorization.
    private func rememberKnownDeviceAfterAuthorization(
        peerDeviceID: String,
        remoteStaticKey: Data,
        replaceChangedKey: Bool
    ) {
        guard let store = knownDeviceStore else { return }
        // A changed key yields a new derived device ID. Remembering the old
        // entry lets us replace its key only after the confirmed SAS.
        let alias = keyChangeAliasDeviceID.flatMap { id in store.list().first(where: { $0.id == id }) }
        let existing = knownDevices.first(where: { $0.id == peerDeviceID })
            ?? store.list().first(where: { $0.id == peerDeviceID })
            ?? alias
        let name = normalizedName(existing?.name)
            ?? normalizedName(authenticatedPeerName)
            ?? normalizedName(connectedName)
            ?? "Unbekanntes Gerät"
        let platform = normalizedPlatform(authenticatedPeerPlatform)
            ?? existing?.platform
            ?? "unbekannt"
        let address = pendingKnownAddress ?? existing?.lastAddress
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let outcome = store.rememberConfirmed(
            id: peerDeviceID,
            name: name,
            platform: platform,
            publicKey: remoteStaticKey,
            lastAddress: address,
            lastConnectedAt: now,
            replaceChangedKey: replaceChangedKey || alias != nil
        )
        if outcome == .keyChangedRequiresConfirmation {
            keyChangeWarning = "Der Sicherheitsschlüssel von „\(name)“ hat sich geändert und wurde nicht gespeichert. Verbinde erneut und bestätige den neuen Sicherheitscode."
        } else if let alias {
            _ = store.forget(id: alias.id)
            try? noiseIdentityStore.forgetTrustedKey(alias.publicKey)
            _ = peerStore.forget(alias.id)
            savePeers()
            knownPeers = peerStore.list
        }
        knownDevices = store.list()
        pendingKnownAddress = nil
        if peerStore.record(id: peerDeviceID, name: name, platform: platform, now: now) {
            savePeers()
            knownPeers = peerStore.list
        }
    }

    /// Called when an authenticated hello carries the peer's display name/platform.
    private func refreshKnownDeviceFromHello() {
        guard let store = knownDeviceStore,
              let peerID = authenticatedPeerDeviceID,
              let existing = store.list().first(where: { $0.id == peerID }),
              isNoiseAuthenticated else { return }
        let name = normalizedName(authenticatedPeerName) ?? existing.name
        let platform = normalizedPlatform(authenticatedPeerPlatform) ?? existing.platform
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        _ = store.rememberConfirmed(
            id: peerID,
            name: name,
            platform: platform,
            publicKey: existing.publicKey,
            lastAddress: existing.lastAddress,
            lastConnectedAt: now,
            replaceChangedKey: false
        )
        knownDevices = store.list()
        if peerStore.record(id: peerID, name: name, platform: platform, now: now) {
            savePeers()
            knownPeers = peerStore.list
        }
    }

    private func normalizedName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func normalizedPlatform(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: - Sending

    /// Decodes only after the Rust session has authenticated, validated and peer-bound the envelope.
    private func handleSecurePayload(_ data: Data) {
        guard
            let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let kind = envelope["type"] as? String,
            let payload = envelope["payload"] as? [String: Any]
        else { return }

        // Every envelope that reaches this point passed Noise authentication, sender
        // binding and replay checks in Rust. The peer ID is normally derived from the
        // remote Noise key at authorization; never replace it with a different value.
        if authenticatedPeerDeviceID == nil,
           let sender = envelope["sender"] as? String, sender.hasPrefix("noise-") {
            authenticatedPeerDeviceID = sender
        }

        switch kind {
        case "hello":
            let name = payload["deviceName"] as? String ?? "Ecosys-Gerät"
            let platform = payload["platform"] as? String ?? "unbekannte Plattform"
            if authenticatedPeerName != name { authenticatedPeerName = name }
            let reportedPlatform = platform.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reportedPlatform.isEmpty, authenticatedPeerPlatform != reportedPlatform {
                authenticatedPeerPlatform = reportedPlatform
            }
            refreshKnownDeviceFromHello()
            status = "\(name) (\(platform)) ist Noise-authentifiziert."
            lastMessage = "Sicheres Hello von \(name) (\(platform))"
        case "text":
            guard let text = payload["text"] as? String,
                  let messageID = envelope["messageId"] as? String else { return }
            lastMessage = text
            status = "Sichere Nachricht empfangen."
            sendDeliveryReceipt(for: messageID)
        case "receipt":
            let messageID = payload["receivedMessageId"] as? String ?? "unbekannt"
            lastMessage = "Zustellung bestätigt: \(messageID)"
            status = "Zustellbestätigung authentifiziert empfangen."
        case "ping":
            lastMessage = "Authentifizierter Ping empfangen."
        case "pong":
            lastMessage = "Authentifizierter Pong empfangen."
        case "clipboard.state", "clipboard.set":
            onClipboardEnvelope?(data)
        case "file.offer", "file.start", "file.accept", "file.reject", "file.chunk",
             "file.ack", "file.finish", "file.complete", "file.cancel", "file.error":
            guard let message = IOSFileTransferWireParser.parse(envelope: envelope) else {
                failNoiseHandshake("Ungültige Datei-Nachricht verworfen; sichere Sitzung wurde geschlossen.")
                return
            }
            onFileTransferMessage?(message)
        case "video.request", "video.start", "video.frame", "video.stop":
            // Rust validated the video schema and sender binding before this point.
            // Video messages are best-effort: peers without a camera simply ignore them.
            onVideoMessage?(kind, payload)
        default:
            break
        }
    }

    /// Sends a text message only over the explicitly chosen route. Sending is
    /// rejected when the active secure connection uses the other route.
    func sendText(_ text: String, via route: EcosysSearchRoute) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        guard activeTransportRoute == route else {
            status = "Senden über \(route.title) nicht möglich: Die aktive Verbindung nutzt einen anderen Weg."
            return
        }
        guard canSend, secureNoiseSession != nil else {
            status = "Sicherer Kanal nicht verfügbar; Nachricht wurde nicht gesendet."
            return
        }
        do {
            let identity = try noiseIdentityStore.loadOrCreateIdentity()
            let messageID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            var envelope = try IOSNoiseMessageEncoder.text(
                localPublicKey: identity.publicKey,
                messageID: messageID,
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                text: body
            )
            defer { envelope.resetBytes(in: 0..<envelope.count) }
            try sendSecurePayload(envelope, outgoingTextID: messageID)
            lastMessage = "Sichere Nachricht gesendet · warte auf Zustellbestätigung"
            status = "Textnachricht verschlüsselt gesendet."
        } catch {
            failNoiseHandshake("Sicherer Versand fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    private func sendDeliveryReceipt(for receivedID: String) {
        guard canSend, secureNoiseSession != nil else { return }
        do {
            let identity = try noiseIdentityStore.loadOrCreateIdentity()
            let receiptID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            var envelope = try IOSNoiseMessageEncoder.receipt(
                localPublicKey: identity.publicKey,
                messageID: receiptID,
                timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
                receivedID: receivedID
            )
            defer { envelope.resetBytes(in: 0..<envelope.count) }
            try sendSecurePayload(envelope)
        } catch {
            status = "Zustellbestätigung konnte nicht sicher gesendet werden."
        }
    }

    /// Sends the local clipboard sharing state over the authenticated session only.
    func sendClipboardState(enabled: Bool, maxChars: Int) throws {
        guard canSend, secureNoiseSession != nil else { throw IOSNoiseError.missingHandle }
        let identity = try noiseIdentityStore.loadOrCreateIdentity()
        let messageID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var envelope = try IOSNoiseMessageEncoder.clipboardState(
            localPublicKey: identity.publicKey,
            messageID: messageID,
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            enabled: enabled,
            maxChars: UInt32(clamping: maxChars)
        )
        defer { envelope.resetBytes(in: 0..<envelope.count) }
        try sendSecurePayload(envelope)
    }

    /// Sends one clipboard value as a Rust-encoded envelope over authenticated Noise.
    func sendClipboardSet(_ text: String) throws {
        guard canSend, secureNoiseSession != nil else { throw IOSNoiseError.missingHandle }
        let identity = try noiseIdentityStore.loadOrCreateIdentity()
        let messageID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var envelope = try IOSNoiseMessageEncoder.clipboardSet(
            localPublicKey: identity.publicKey,
            messageID: messageID,
            timestampMs: Int64(Date().timeIntervalSince1970 * 1000),
            text: text
        )
        defer { envelope.resetBytes(in: 0..<envelope.count) }
        try sendSecurePayload(envelope)
    }

    /// Negotiated ATT payload limit for the currently active BLE role.
    var negotiatedTransportPacketLimit: Int {
        currentTransportPacketLimit()
    }

    private func currentTransportPacketLimit() -> Int {
        if noiseRole == .initiator, let peripheral = connected {
            let type: CBCharacteristicWriteType = centralUsesWriteWithoutResponse
                ? .withoutResponse
                : .withResponse
            return peripheral.maximumWriteValueLength(for: type)
        }
        return activePeripheralCentral?.maximumUpdateValueLength ?? 0
    }

    /// True when the connected peripheral accepts unacknowledged GATT writes.
    /// The central role then sends several ATT packets per connection event
    /// instead of waiting for one ATT response per fragment.
    private var centralUsesWriteWithoutResponse: Bool {
        txCharacteristic?.properties.contains(.writeWithoutResponse) == true
    }

    /// Sends an already validated envelope inside an authenticated Noise frame.
    /// The encrypted frame is split into ATT-sized fragments by the bounded
    /// transport queue; each fragment never exceeds the negotiated limit.
    func sendAuthenticatedEnvelope(_ envelope: Data) throws {
        try sendSecurePayload(envelope)
    }

    private func sendSecurePayload(_ payload: Data, outgoingTextID: String? = nil) throws {
        guard canExchangeAuthenticatedFrames, let session = secureNoiseSession else {
            throw IOSNoiseError.missingHandle
        }
        guard !payload.isEmpty, payload.count <= 60 * 1024, payload.count + 16 <= 65_535 else {
            throw NSError(domain: "EcosysBLE", code: 6, userInfo: [NSLocalizedDescriptionKey: "Application envelope exceeds the protocol size limit."])
        }
        var frame = try session.encryptFrame(payload)
        defer { frame.resetBytes(in: 0..<frame.count) }
        try sendNoiseControl(frame)
        if let outgoingTextID {
            try session.recordOutgoingText(outgoingTextID)
        }
    }

    private func enqueueTransportMessage(_ message: Data) throws {
        guard !message.isEmpty else { throw IOSNoiseError.invalidBuffer }
        guard message.count <= BLEFragmentCodec.maxMessageBytes else {
            throw EcosysBLETransportError.messageTooLarge
        }
        guard queuedTransportMessages.count < maximumQueuedTransportMessages else {
            throw EcosysBLETransportError.transportBusy
        }
        queuedTransportMessages.append(message)
        playOutgoingTransportQueue()
    }

    private func playOutgoingTransportQueue() {
        guard noiseRole != nil else { return }
        do {
            try pumpOutgoingTransportQueue()
        } catch {
            handleTransportSendFailure(error)
        }
    }

    private func pumpOutgoingTransportQueue() throws {
        var sentThisTurn = 0
        while true {
            if outgoingFragments.isEmpty || outgoingFragmentIndex >= outgoingFragments.count {
                outgoingFragments = []
                outgoingFragmentIndex = 0
                guard !queuedTransportMessages.isEmpty else { return }
                let message = queuedTransportMessages.removeFirst()
                let limit = currentTransportPacketLimit()
                guard limit >= BLEFragmentCodec.minPacketBytes else {
                    throw EcosysBLETransportError.invalidPacketLimit(limit)
                }
                outgoingFragments = try BLEFragmentCodec.fragment(message, maxPacketBytes: limit)
                outgoingFragmentIndex = 0
            }

            if noiseRole == .initiator {
                guard let peripheral = connected, let characteristic = txCharacteristic else {
                    throw EcosysBLETransportError.noActiveTransport
                }
                if centralUsesWriteWithoutResponse {
                    // CoreBluetooth flow control: never queue a write command while
                    // the transmit buffer is full. peripheralIsReady (plus a short
                    // retry poll) resumes when space is available again.
                    guard !isAwaitingCentralWriteReady else { return }
                    guard outgoingFragmentIndex < outgoingFragments.count else { continue }
                    guard peripheral.canSendWriteWithoutResponse else {
                        isAwaitingCentralWriteReady = true
                        scheduleCentralWriteRetry()
                        return
                    }
                    peripheral.writeValue(
                        outgoingFragments[outgoingFragmentIndex],
                        for: characteristic,
                        type: .withoutResponse
                    )
                    outgoingFragmentIndex += 1
                    sentThisTurn += 1
                    if sentThisTurn >= 32 {
                        DispatchQueue.main.async { [weak self] in
                            self?.playOutgoingTransportQueue()
                        }
                        return
                    }
                    continue
                }
                guard !isAwaitingCentralWrite else { return }
                guard outgoingFragmentIndex < outgoingFragments.count else { continue }
                isAwaitingCentralWrite = true
                peripheral.writeValue(
                    outgoingFragments[outgoingFragmentIndex],
                    for: characteristic,
                    type: .withResponse
                )
                return
            }

            guard noiseRole == .responder,
                  hasPeerSubscriber,
                  let characteristic = peripheralRxCharacteristic,
                  let central = activePeripheralCentral else {
                throw EcosysBLETransportError.noActiveTransport
            }
            if isAwaitingPeripheralReady { return }
            guard outgoingFragmentIndex < outgoingFragments.count else { continue }
            let fragment = outgoingFragments[outgoingFragmentIndex]
            if peripheralManager.updateValue(fragment, for: characteristic, onSubscribedCentrals: [central]) {
                outgoingFragmentIndex += 1
                sentThisTurn += 1
                if outgoingFragmentIndex >= outgoingFragments.count {
                    outgoingFragments = []
                    outgoingFragmentIndex = 0
                }
                // Yield periodically so CoreBluetooth callbacks and the UI stay responsive.
                if sentThisTurn >= 32 {
                    DispatchQueue.main.async { [weak self] in
                        self?.playOutgoingTransportQueue()
                    }
                    return
                }
                continue
            }
            isAwaitingPeripheralReady = true
            return
        }
    }

    private func scheduleCentralWriteRetry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) { [weak self] in
            guard let self, self.isAwaitingCentralWriteReady else { return }
            self.retryCentralWriteIfReady()
        }
    }

    private func retryCentralWriteIfReady() {
        guard isAwaitingCentralWriteReady, noiseRole == .initiator, let peripheral = connected else { return }
        guard peripheral.canSendWriteWithoutResponse else {
            scheduleCentralWriteRetry()
            return
        }
        isAwaitingCentralWriteReady = false
        playOutgoingTransportQueue()
    }

    private func handleTransportSendFailure(_ error: Error) {
        guard noiseRole != nil else { return }
        queuedTransportMessages.removeAll()
        outgoingFragments.removeAll()
        outgoingFragmentIndex = 0
        isAwaitingCentralWrite = false
        isAwaitingCentralWriteReady = false
        isAwaitingPeripheralReady = false
        failNoiseHandshake("BLE-Senden fehlgeschlagen: \(error.localizedDescription)")
    }

    private func resetTransportQueues() {
        queuedTransportMessages.removeAll()
        outgoingFragments.removeAll()
        outgoingFragmentIndex = 0
        isAwaitingCentralWrite = false
        isAwaitingCentralWriteReady = false
        isAwaitingPeripheralReady = false
        incomingReassembler.reset()
    }

    // MARK: - L2CAP transport (byte stream)

    @discardableResult
    private func attachL2CAP(_ channel: CBL2CAPChannel, role: IOSNoiseRole) -> Bool {
        closeL2CAPTransport()
        // CoreBluetooth declares both streams as optional. Without them the
        // channel cannot carry Noise messages, so the caller falls back to GATT.
        guard let input = channel.inputStream, let output = channel.outputStream else {
            channel.inputStream?.close()
            channel.outputStream?.close()
            status = "L2CAP-Kanal ohne Datenstrom verworfen."
            return false
        }
        transportMode = .l2cap
        l2capRole = role
        l2capChannel = channel
        input.delegate = self
        output.delegate = self
        input.schedule(in: .main, forMode: .common)
        output.schedule(in: .main, forMode: .common)
        l2capInputStream = input
        l2capOutputStream = output
        l2capInputOpen = false
        l2capOutputOpen = false
        l2capReassembler.reset()
        l2capWriteBuffer = Data()
        l2capWriteOffset = 0
        input.open()
        output.open()
        status = "L2CAP-Kanal geöffnet; Noise-XX-Handshake läuft…"
        return true
    }

    private func closeL2CAPTransport() {
        l2capFallbackWorkItem?.cancel()
        l2capFallbackWorkItem = nil
        l2capHandshakeWorkItem?.cancel()
        l2capHandshakeWorkItem = nil
        l2capInputStream?.delegate = nil
        l2capOutputStream?.delegate = nil
        l2capInputStream?.close()
        l2capOutputStream?.close()
        l2capInputStream = nil
        l2capOutputStream = nil
        l2capChannel = nil
        l2capRole = nil
        l2capInputOpen = false
        l2capOutputOpen = false
        l2capReassembler.reset()
        l2capWriteBuffer = Data()
        l2capWriteOffset = 0
        transportMode = .gatt
    }

    private func enqueueL2CAPMessage(_ message: Data) throws {
        guard transportMode == .l2cap, l2capOutputStream != nil else {
            throw EcosysBLETransportError.noActiveTransport
        }
        let framed = try L2CAPStreamCodec.encode(message)
        let pendingBytes = l2capWriteBuffer.count - l2capWriteOffset
        guard pendingBytes + framed.count <= maximumQueuedL2CAPWriteBytes else {
            throw EcosysBLETransportError.transportBusy
        }
        if l2capWriteOffset > 0 {
            l2capWriteBuffer = Data(l2capWriteBuffer.dropFirst(l2capWriteOffset))
            l2capWriteOffset = 0
        }
        l2capWriteBuffer.append(framed)
        flushL2CAPWrites()
    }

    private func flushL2CAPWrites() {
        guard transportMode == .l2cap, l2capOutputOpen, let output = l2capOutputStream else { return }
        while l2capWriteOffset < l2capWriteBuffer.count {
            guard output.hasSpaceAvailable else { return }
            let remaining = l2capWriteBuffer.count - l2capWriteOffset
            let written: Int = l2capWriteBuffer.withUnsafeBytes { raw in
                guard let base = raw.bindMemory(to: UInt8.self).baseAddress else { return -1 }
                return output.write(base.advanced(by: l2capWriteOffset), maxLength: remaining)
            }
            if written > 0 {
                l2capWriteOffset += written
            } else if written < 0 {
                handleL2CAPClosed("L2CAP-Senden fehlgeschlagen: \(output.streamError?.localizedDescription ?? "Unbekannter Fehler")")
                return
            } else {
                return
            }
        }
        l2capWriteBuffer = Data()
        l2capWriteOffset = 0
    }

    private func readL2CAP() {
        guard transportMode == .l2cap, l2capInputOpen, let input = l2capInputStream, let role = l2capRole else { return }
        let capacity = 32 * 1024
        var bytes = [UInt8](repeating: 0, count: capacity)
        while input.hasBytesAvailable {
            let count = input.read(&bytes, maxLength: capacity)
            if count > 0 {
                do {
                    let messages = try l2capReassembler.feed(Data(bytes[0..<count]))
                    for message in messages {
                        guard transportMode == .l2cap, l2capRole == role else { return }
                        receive(message, from: role)
                    }
                } catch {
                    handleL2CAPClosed("L2CAP-Frame ungültig verworfen: \(error)")
                    return
                }
            } else if count == 0 {
                return
            } else {
                handleL2CAPClosed("L2CAP-Empfang fehlgeschlagen: \(input.streamError?.localizedDescription ?? "Unbekannter Fehler")")
                return
            }
        }
    }

    private func handleL2CAPClosed(_ reason: String) {
        guard transportMode == .l2cap else { return }
        let role = l2capRole
        let wasAuthenticated = secureNoiseSession != nil
        let hadGATTSubscription = peripheralGATTSubscriptionDuringL2CAP
        peripheralGATTSubscriptionDuringL2CAP = false
        if role == .responder {
            if !hadGATTSubscription {
                activePeripheralCentralID = nil
                activePeripheralCentral = nil
                hasPeerSubscriber = false
            }
        }
        resetNoiseState()
        if wasAuthenticated {
            lastSecurityError = "L2CAP-Verbindung fehlgeschlagen: \(reason)"
            lastMessage = lastSecurityError
            status = lastSecurityError ?? "L2CAP-Verbindung fehlgeschlagen."
        } else if role == .initiator, connected != nil {
            fallbackToGATT(reason: "L2CAP nicht verfügbar (\(reason)).")
        } else if role == .responder {
            if hadGATTSubscription, hasPeerSubscriber, activePeripheralCentral != nil {
                // A GATT subscription arrived while L2CAP was active. Resume
                // the responder handshake on GATT so the peer's fallback works.
                status = "L2CAP-Kanal geschlossen. Verwende BLE-GATT-Transport."
                startNoiseHandshake(role: .responder)
            } else {
                status = "L2CAP-Kanal geschlossen."
            }
        }
    }

    private func fallbackToGATT(reason: String) {
        guard connected != nil, rxCharacteristic != nil, secureNoiseSession == nil else { return }
        resetNoiseState()
        status = "\(reason) Verwende BLE-GATT-Transport."
        beginGATTInitiator()
    }

    private func beginGATTInitiator() {
        guard let peripheral = connected, let rx = rxCharacteristic else { return }
        l2capFallbackWorkItem?.cancel()
        l2capFallbackWorkItem = nil
        guard transportMode == .gatt, l2capRole == nil, noiseRole == nil, !startedGATTInitiator else { return }
        startedGATTInitiator = true
        if rx.isNotifying {
            // Reusing an already active notification subscription (for example
            // after a late L2CAP failure): CoreBluetooth may not repeat the
            // notification-state callback, so start the initiator directly.
            status = "BLE-Transport bereit. Noise-XX-Handshake über GATT."
            startNoiseHandshake(role: .initiator)
        } else {
            peripheral.setNotifyValue(true, for: rx)
            status = "BLE-Transport bereit. Warte auf aktivierte Benachrichtigungen für Noise XX."
        }
    }

    private func scheduleL2CAPConnectFallback() {
        l2capFallbackWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.transportMode == .gatt, self.l2capRole == nil,
                  self.noiseRole == nil, self.secureNoiseSession == nil else { return }
            self.fallbackToGATT(reason: "L2CAP-Kanal nicht verfügbar.")
        }
        l2capFallbackWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + l2capFallbackDelay, execute: work)
    }

    private func scheduleL2CAPHandshakeFallback() {
        l2capHandshakeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.transportMode == .l2cap, self.l2capRole == .initiator,
                  self.pendingNoiseSession == nil, self.secureNoiseSession == nil else { return }
            self.fallbackToGATT(reason: "L2CAP-Handshake ohne Antwort.")
        }
        l2capHandshakeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + l2capHandshakeFallbackDelay, execute: work)
    }

    // MARK: - WLAN/LAN transport (TCP byte stream)

    private func connectLAN(host: String, port: UInt16, name: String) {
        if isTransportConnected || lanConnection != nil || noiseHandshake != nil ||
            pendingNoiseSession != nil || secureNoiseSession != nil {
            disconnect()
        }
        pendingKnownAddress = "lan:\(host):\(port)"
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        guard pairingAttemptLimiter.tryAcquire(peerID: "lan:\(host):\(port)") else {
            status = "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."
            return
        }
        if isScanning { stopScan() }
        resetNoiseState()
        let displayName = LANDeviceInfo.sanitizedDeviceName(name)
        connectedName = displayName
        transportMode = .lan
        lanRole = .initiator
        lanReassembler.reset()
        lanWriteBuffer = Data()
        lanWriteInFlight = false
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        lanConnection = connection
        status = "Verbinde per WLAN mit \(displayName)…"
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.lanConnection === connection else { return }
            switch state {
            case .ready:
                self.lanConnectTimeout?.cancel()
                self.lanConnectTimeout = nil
                self.status = "WLAN verbunden. Noise-XX-Handshake läuft…"
                self.startNoiseHandshake(role: .initiator)
                self.receiveLAN()
            case .waiting(let error):
                self.status = "WLAN-Verbindung wartet: \(error.localizedDescription)"
            case .failed(let error):
                self.handleLANClosed("WLAN-Verbindung fehlgeschlagen: \(error.localizedDescription)")
            case .cancelled:
                self.handleLANClosed("WLAN-Verbindung beendet")
            default:
                break
            }
        }
        connection.start(queue: .main)
        let timeout = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection, self.lanConnection === connection, self.secureNoiseSession == nil else { return }
            self.handleLANClosed("WLAN-Verbindung hat das Zeitlimit überschritten.")
        }
        lanConnectTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)
    }

    private func handleInboundLAN(_ connection: NWConnection, initialData: Data) {
        guard connected == nil, !hasPeerSubscriber, activePeripheralCentral == nil,
              transportMode == .gatt, noiseHandshake == nil, pendingNoiseSession == nil,
              secureNoiseSession == nil else {
            status = "WLAN-Verbindung abgelehnt: Es ist bereits ein Gerät verbunden."
            connection.cancel()
            return
        }
        let endpointText = "\(connection.endpoint)"
        let hostKey = endpointText.components(separatedBy: ":").first ?? endpointText
        guard pairingAttemptLimiter.tryAcquire(peerID: "lan-in-" + hostKey) else {
            status = "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."
            connection.cancel()
            return
        }
        if isScanning {
            stopScan()
        }
        resetNoiseState()
        transportMode = .lan
        lanRole = .responder
        lanConnection = connection
        lanReassembler.reset()
        lanWriteBuffer = Data()
        lanWriteInFlight = false
        connectedName = "Ecosys-Gerät"
        status = "WLAN-Verbindung von einem Gerät. Noise-XX-Handshake läuft…"
        startNoiseHandshake(role: .responder)
        if !initialData.isEmpty {
            do {
                let messages = try lanReassembler.feed(initialData)
                for message in messages {
                    guard lanConnection === connection, lanRole == .responder else { return }
                    receive(message, from: .responder)
                }
            } catch {
                handleLANClosed("WLAN-Frame ungültig verworfen: \(error)")
                return
            }
        }
        receiveLAN()
    }

    private func enqueueLANMessage(_ message: Data) throws {
        guard transportMode == .lan, let connection = lanConnection else {
            throw EcosysBLETransportError.noActiveTransport
        }
        let framed = try LANStreamCodec.encode(message)
        guard lanWriteBuffer.count + framed.count <= maximumQueuedLANWriteBytes else {
            throw EcosysBLETransportError.transportBusy
        }
        lanWriteBuffer.append(framed)
        pumpLANWrites(connection)
    }

    private func pumpLANWrites(_ connection: NWConnection) {
        guard transportMode == .lan, lanConnection === connection, !lanWriteInFlight, !lanWriteBuffer.isEmpty else {
            return
        }
        let chunk = lanWriteBuffer
        lanWriteBuffer.removeAll(keepingCapacity: true)
        lanWriteInFlight = true
        connection.send(content: chunk, completion: .contentProcessed { [weak self, weak connection] error in
            guard let self, let connection else { return }
            DispatchQueue.main.async {
                guard self.lanConnection === connection, self.transportMode == .lan else { return }
                self.lanWriteInFlight = false
                if let error {
                    self.handleLANClosed("WLAN-Senden fehlgeschlagen: \(error.localizedDescription)")
                    return
                }
                self.pumpLANWrites(connection)
            }
        })
    }

    private func receiveLAN() {
        guard transportMode == .lan, let connection = lanConnection, let role = lanRole else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection, self.lanConnection === connection else { return }
            DispatchQueue.main.async {
                guard self.lanConnection === connection, self.transportMode == .lan, self.lanRole == role else { return }
                if let data, !data.isEmpty {
                    do {
                        let messages = try self.lanReassembler.feed(data)
                        for message in messages {
                            guard self.lanConnection === connection, self.lanRole == role else { return }
                            self.receive(message, from: role)
                        }
                    } catch {
                        self.handleLANClosed("WLAN-Frame ungültig verworfen: \(error)")
                        return
                    }
                }
                if let error {
                    self.handleLANClosed("WLAN-Empfang fehlgeschlagen: \(error.localizedDescription)")
                    return
                }
                if isComplete {
                    self.handleLANClosed("Verbindung vom anderen Gerät beendet")
                    return
                }
                self.receiveLAN()
            }
        }
    }

    private func handleLANClosed(_ reason: String) {
        guard transportMode == .lan || lanConnection != nil else { return }
        let hadSession = secureNoiseSession != nil || noiseHandshake != nil || pendingNoiseSession != nil
        closeLANTransport()
        resetNoiseState()
        let message = "WLAN-Verbindung getrennt: \(reason)"
        lastMessage = message
        if hadSession {
            lastSecurityError = message
        }
        status = message
        handleKnownDeviceConnectionFailureIfNeeded()
    }

    private func closeLANTransport() {
        let wasLAN = transportMode == .lan
        lanConnectTimeout?.cancel()
        lanConnectTimeout = nil
        lanConnection?.stateUpdateHandler = nil
        lanConnection?.cancel()
        lanConnection = nil
        lanRole = nil
        lanReassembler.reset()
        lanWriteBuffer = Data()
        lanWriteInFlight = false
        if wasLAN {
            transportMode = .gatt
            if connected == nil && activePeripheralCentral == nil && activePeripheralCentralID == nil {
                connectedName = nil
            }
        }
    }

    func confirmPairing() {
        guard let pending = pendingNoiseSession, pendingPairingCode != nil else { return }
        do {
            let confirmation = try pending.sendConfirmation(localUserConfirmed: true)
            localPairingConfirmed = true
            pendingPairingCode = nil
            try sendNoiseControl(confirmation)
            status = "Eigene SAS-Bestätigung gesendet; warte auf die verschlüsselte Bestätigung des Gegenübers."
            authorizeNoiseSessionIfReady()
        } catch {
            failNoiseHandshake("Kopplung fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    func rejectPairing() {
        let message = "SAS-Kopplung abgelehnt. Die Verbindung wurde getrennt."
        cancelKnownDeviceAttempt()
        keyChangeWarning = nil
        keyChangeWarningDeviceID = nil
        guard let pending = pendingNoiseSession else {
            disconnect()
            lastSecurityError = message
            status = message
            return
        }
        // Tell the other device explicitly so both sides abort immediately.
        // Keep the transport briefly so the queued encrypted rejection flushes.
        if let rejection = try? pending.sendRejection() {
            try? sendNoiseControl(rejection)
        }
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        pendingNoiseSession = nil
        pendingPairingCode = nil
        localPairingConfirmed = false
        remotePairingConfirmed = false
        lastSecurityError = message
        status = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.disconnect()
            self.lastSecurityError = message
            self.status = message
        }
    }

    private func startNoiseHandshake(role: IOSNoiseRole) {
        guard noiseHandshake == nil, pendingNoiseSession == nil, secureNoiseSession == nil else { return }
        do {
            let handshake = try IOSNoiseHandshake(role: role, identityStore: noiseIdentityStore)
            noiseHandshake = handshake
            noiseRole = role
            lastSecurityError = nil
            status = role == .initiator
                ? "Noise-XX-Handshake gestartet…"
                : "Warte auf Noise-XX-Handshake…"
            let timeout = DispatchWorkItem { [weak self] in
                self?.failNoiseHandshake("Noise-XX-Handshake abgelaufen. Bitte erneut verbinden.")
            }
            handshakeTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
            if role == .initiator {
                try sendNoiseControl(handshake.write())
            }
        } catch {
            failNoiseHandshake("Noise-XX konnte nicht gestartet werden: \(error.localizedDescription)")
        }
    }

    /// Queues a Noise handshake/control message or encrypted frame. The
    /// bounded transport queue splits it into fragments no larger than the
    /// negotiated BLE write/notification limit and respects CoreBluetooth
    /// backpressure instead of writing unbounded data into the BLE buffer.
    private func sendNoiseControl(_ message: Data) throws {
        guard !message.isEmpty else { throw IOSNoiseError.invalidBuffer }
        guard noiseRole != nil else {
            throw EcosysBLETransportError.noActiveTransport
        }
        if transportMode == .l2cap {
            try enqueueL2CAPMessage(message)
            return
        }
        if transportMode == .lan {
            try enqueueLANMessage(message)
            return
        }
        try enqueueTransportMessage(message)
    }

    private func receiveNoiseControl(_ message: Data) {
        guard !message.isEmpty else { return }
        do {
            if let pending = pendingNoiseSession {
                do {
                    try pending.receiveConfirmation(message)
                } catch {
                    // A rejection or invalid confirmation from the peer aborts
                    // pairing on this device too; nothing is stored or opened.
                    disconnect()
                    let failure = "SAS-Bestätigung ungültig oder vom anderen Gerät abgelehnt. Die Verbindung wurde getrennt."
                    lastSecurityError = failure
                    status = failure
                    return
                }
                remotePairingConfirmed = true
                status = "Verschlüsselte Gegenbestätigung empfangen."
                authorizeNoiseSessionIfReady()
                return
            }
            guard let handshake = noiseHandshake, let role = noiseRole else {
                status = "Unerwartete BLE-Daten ohne aktiven Noise-Handshake verworfen."
                return
            }
            let payload = try handshake.read(message)
            guard payload.isEmpty else {
                throw NSError(domain: "EcosysNoise", code: 5, userInfo: [NSLocalizedDescriptionKey: "Unerwartete Klartext-Nutzdaten während des Handshakes."])
            }

            if role == .responder && !handshake.isFinished {
                try sendNoiseControl(handshake.write())
            } else if role == .initiator && !handshake.isFinished {
                let finalMessage = try handshake.write()
                try sendNoiseControl(finalMessage)
                completeNoiseHandshake()
            } else if role == .responder && handshake.isFinished {
                completeNoiseHandshake()
            }
        } catch {
            failNoiseHandshake("Noise-XX-Nachricht verworfen: \(error.localizedDescription)")
        }
    }

    private func completeNoiseHandshake() {
        guard let handshake = noiseHandshake else { return }
        do {
            let pending = try handshake.finish()
            noiseHandshake = nil
            pendingNoiseSession = pending
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            l2capHandshakeWorkItem?.cancel()
            l2capHandshakeWorkItem = nil

            let pairingTimeout = DispatchWorkItem { [weak self] in
                self?.failNoiseHandshake("SAS-/Gegenbestätigung abgelaufen. Bitte erneut verbinden.")
            }
            handshakeTimeout = pairingTimeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: pairingTimeout)

            let trustedKeys = try noiseIdentityStore.trustedStaticKeys()
            let isPinned = trustedKeys.contains(pending.remoteStaticKey)
            let nowMillis = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            let derivedPeerID = try? IOSNoiseMessageEncoder.deviceID(fromStaticKey: pending.remoteStaticKey)
            let knownKeyStatus = derivedPeerID.flatMap { id in
                knownDeviceStore?.keyStatus(id: id, publicKey: pending.remoteStaticKey)
            }
            // The device ID is derived from the Noise key, so a changed key also
            // yields a new ID. Detect that case through the known device we were
            // asked to reach (direct connect) or its stored name/address.
            let alias = knownKeyStatus == .changed
                ? nil
                : knownDeviceAliasWithChangedKey(for: pending.remoteStaticKey)
            let keyChanged = knownKeyStatus == .changed || alias != nil
            if keyChanged {
                let knownName = (derivedPeerID.flatMap { id in
                    knownDevices.first(where: { $0.id == id })
                }?.name)
                    ?? alias?.name
                    ?? connectedName
                    ?? pendingKnownDevice?.name
                    ?? "dieses Gerät"
                keyChangeWarningDeviceID = knownKeyStatus == .changed ? derivedPeerID : nil
                keyChangeAliasDeviceID = alias?.id
                keyChangeWarning = "Der Sicherheitsschlüssel von „\(knownName)“ hat sich geändert. Prüfe, ob das richtige Gerät verbunden ist. Vergleiche den neuen Sicherheitscode auf beiden Geräten und bestätige nur bei Übereinstimmung."
            } else {
                keyChangeWarningDeviceID = nil
                keyChangeAliasDeviceID = nil
                keyChangeWarning = nil
            }
            // A changed key never skips the visible SAS comparison, even when
            // an old pin or a recent verification exists.
            let skipSAS = !keyChanged && IOSNoiseTrustPolicy.canSkipSAS(
                isPinned: isPinned,
                lastVerifiedAtMillis: trustRecency.lastVerifiedMillis(for: pending.remoteStaticKey),
                nowMillis: nowMillis
            )
            if skipSAS {
                // Only a stored key from a previously confirmed pairing that was
                // verified within the recent window skips the code comparison.
                // The peer proves possession by sending the encrypted confirmation.
                let confirmation = try pending.sendConfirmation(localUserConfirmed: true)
                localPairingConfirmed = true
                try sendNoiseControl(confirmation)
                status = "Bekanntes Gerät, vor Kurzem bestätigt; warte auf verschlüsselte Gegenbestätigung…"
                authorizeNoiseSessionIfReady()
            } else {
                pendingPairingCode = pending.pairingCode
                if keyChanged {
                    status = "Schlüssel geändert! Vergleiche den neuen SAS-Code auf beiden Geräten und bestätige nur bei Übereinstimmung."
                } else {
                    status = isPinned
                        ? "Bekanntes Gerät, letzte Bestätigung liegt länger zurück. Vergleiche den SAS-Code auf beiden Geräten."
                        : "Neues Gerät. Vergleiche den SAS-Code auf beiden Geräten und bestätige nur bei Übereinstimmung."
                }
            }
        } catch {
            failNoiseHandshake("Noise-XX-Abschluss fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    private func authorizeNoiseSessionIfReady() {
        guard let pending = pendingNoiseSession else { return }
        guard localPairingConfirmed && remotePairingConfirmed else { return }
        let remoteStaticKey = pending.remoteStaticKey
        do {
            // Derive the consent identity from the authenticated Noise key before
            // any application frame can be sent. Rust owns the key-to-ID mapping.
            let peerDeviceID = try IOSNoiseMessageEncoder.deviceID(fromStaticKey: remoteStaticKey)
            let replaceChangedKey = keyChangeWarningDeviceID == peerDeviceID || keyChangeAliasDeviceID != nil
            let session = try pending.authorize(using: noiseIdentityStore)
            pendingNoiseSession = nil
            secureNoiseSession = session
            pendingPairingCode = nil
            isNoiseAuthenticated = true
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            authenticatedSessionID = UUID()
            authenticatedPeerDeviceID = peerDeviceID
            areApplicationFramesReady = true
            lastSecurityError = nil
            trustRecency.recordVerified(remoteStaticKey)
            rememberKnownDeviceAfterAuthorization(
                peerDeviceID: peerDeviceID,
                remoteStaticKey: remoteStaticKey,
                replaceChangedKey: replaceChangedKey
            )
            if replaceChangedKey {
                keyChangeWarningDeviceID = nil
                keyChangeAliasDeviceID = nil
                keyChangeWarning = nil
            }
            if pendingKnownDevice != nil {
                pendingKnownDevice = nil
                pendingKnownAddress = nil
                knownDeviceSearchStarted = false
                cancelKnownDeviceTimers()
                knownDeviceMessage = nil
            }
            status = "Noise XX authentifiziert · verschlüsselte \(activeTransportName)-Frames bereit."
        } catch {
            failNoiseHandshake("Noise-XX-Autorisierung fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    /// Finds a stored known device whose confirmed key differs from
    /// `remoteStaticKey`. Used when the key change also changes the derived ID.
    private func knownDeviceAliasWithChangedKey(for remoteStaticKey: Data) -> KnownDevice? {
        if let target = pendingKnownDevice,
           let stored = knownDevices.first(where: { $0.id == target.id }),
           stored.publicKey != remoteStaticKey {
            return stored
        }
        if let address = pendingKnownAddress,
           let stored = knownDevices.first(where: {
               $0.lastAddress == address && $0.publicKey != remoteStaticKey
           }) {
            return stored
        }
        let names = [normalizedName(connectedName), normalizedName(pendingKnownDevice?.name)]
            .compactMap { $0 }
        for name in names {
            if let stored = knownDevices.first(where: {
                $0.name == name && $0.publicKey != remoteStaticKey
            }) {
                return stored
            }
        }
        return nil
    }

    private func failNoiseHandshake(_ message: String) {
        resetNoiseState()
        lastSecurityError = message
        lastMessage = message
        status = message
        handleKnownDeviceConnectionFailureIfNeeded()
    }

    private func resetNoiseState() {
        handshakeTimeout?.cancel()
        handshakeTimeout = nil
        noiseHandshake = nil
        pendingNoiseSession = nil
        secureNoiseSession?.close()
        secureNoiseSession = nil
        noiseRole = nil
        localPairingConfirmed = false
        remotePairingConfirmed = false
        pendingPairingCode = nil
        isNoiseAuthenticated = false
        areApplicationFramesReady = false
        authenticatedSessionID = nil
        authenticatedPeerDeviceID = nil
        authenticatedPeerName = nil
        authenticatedPeerPlatform = nil
        keyChangeWarning = nil
        keyChangeWarningDeviceID = nil
        keyChangeAliasDeviceID = nil
        lastSecurityError = nil
        startedGATTInitiator = false
        resetTransportQueues()
        closeL2CAPTransport()
        closeLANTransport()
    }

    /// Before authorization, BLE bytes are exclusively Noise handshake/control messages.
    /// Afterwards, only Rust-authenticated encrypted frames reach the payload callback.
    // MARK: - Known devices

    /// Legacy local approval only; never use this as a cryptographic identity check.
    func isTrusted(_ id: String?) -> Bool {
        peerStore.isTrusted(id)
    }

    /// Stores a local UI approval for historical display. This is not a Noise key pin
    /// and must never authorize data exchange.
    func setTrusted(_ id: String, _ trusted: Bool) {
        guard peerStore.setTrusted(id, trusted) else { return }
        savePeers()
        knownPeers = peerStore.list
        let name = peerStore.find(id)?.name ?? "Gerät"
        status = trusted ? "\(name) lokal freigegeben (nicht kryptografisch)" : "Lokale Freigabe für \(name) entzogen"
    }

    /// Removes entries without a local UI approval; these approvals are not
    /// cryptographic trust and never authorize data exchange.
    func clearPeerHistory() {
        let removed = peerStore.forgetUntrusted()
        savePeers()
        knownPeers = peerStore.list
        status = removed == 0
            ? "Keine unbestätigten Geräte im Verlauf"
            : "\(removed) Eintrag/Einträge aus dem Verlauf entfernt"
    }

    private func savePeers() {
        UserDefaults.standard.set(peerStore.snapshot(), forKey: BluetoothManager.peersKey)
    }

    // MARK: - Receiving

    /// Reassembles one BLE transport fragment stream before the Noise layer
    /// sees a complete byte message. Invalid fragments fail closed.
    private func receiveBLE(_ data: Data, from role: IOSNoiseRole) {
        guard !data.isEmpty else { return }
        guard noiseRole == role else {
            status = "BLE-Daten eines nicht aktiven Verbindungswegs verworfen."
            return
        }
        do {
            if let message = try incomingReassembler.feed(data) {
                receive(message, from: role)
            }
        } catch {
            incomingReassembler.reset()
            failNoiseHandshake("BLE-Fragment ungültig verworfen: \(error)")
        }
    }

    private func receive(_ data: Data, from role: IOSNoiseRole) {
        guard !data.isEmpty else { return }
        guard noiseRole == role else {
            status = "BLE-Daten eines nicht aktiven Verbindungswegs verworfen."
            return
        }
        if let session = secureNoiseSession {
            // The Rust core authenticates the complete length-prefixed frame before any
            // plaintext reaches the application callback. Never parse legacy JSON here.
            do {
                var plaintext = try session.decryptFrame(data)
                defer {
                    if !plaintext.isEmpty { plaintext.resetBytes(in: 0..<plaintext.count) }
                }
                try session.validateMessage(plaintext)
                onSecurePayloadReceived?(plaintext)
                status = "Authentifizierter Frame empfangen."
            } catch {
                failNoiseHandshake("Authentifizierter Frame ungültig: \(error.localizedDescription)")
            }
            return
        }
        guard noiseHandshake != nil || pendingNoiseSession != nil else {
            status = "BLE-Daten ohne aktiven Noise-XX-Handshake verworfen."
            return
        }
        receiveNoiseControl(data)
    }
}

// MARK: - Central

extension BluetoothManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            isReady = true
            if !isScanningNetwork { status = "Bluetooth bereit" }
        case .poweredOff:
            isReady = false
            if !isScanningNetwork { status = "Bluetooth ist ausgeschaltet" }
        case .unauthorized:
            isReady = false
            status = "Bluetooth-Berechtigung fehlt – bitte in Einstellungen erlauben"
        case .unsupported:
            isReady = false
            status = "Bluetooth wird nicht unterstützt"
        default:
            isReady = false
            status = "Bluetooth wird initialisiert…"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard isScanningBluetooth else { return }
        guard bluetoothDevices.first(where: { $0.id == peripheral.identifier }) == nil else { return }

        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let hasEcosysService = advertisedServices.contains(Self.serviceUUID)
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        // Prefer the advertised local name: peripheral.name may be the user's
        // system Bluetooth name (for example, "Momo's iPhone"), not the app name.
        let advertisedName = localName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = advertisedName?.isEmpty == false ? advertisedName! : (peripheral.name ?? "Ecosys device")

        // Only show devices that advertise our private service UUID or explicitly
        // identify this app. Windows publishes the "Ecosys" local name for discovery.
        let hasEcosysName = advertisedName?.localizedCaseInsensitiveCompare("Ecosys") == .orderedSame
        // A service-filtered background scan only returns matching peripherals;
        // their overflow advertisement may omit the service UUID and local name.
        guard hasEcosysService || hasEcosysName || scanUsesServiceFilter else { return }

        bluetoothDevices.append(EcosysDevice(
            peripheral: peripheral,
            name: name,
            detail: "Bluetooth Low Energy",
            icon: "antenna.radiowaves.left.and.right"
        ))
        tryConnectDiscoveredKnownDevice()
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        status = "Bluetooth verbunden – sichere Noise-XX-Sitzung wird benötigt."
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if connected?.identifier == peripheral.identifier {
            connected = nil
            txCharacteristic = nil
            rxCharacteristic = nil
            connectedName = nil
            resetNoiseState()
        }
        let message = "Verbindung fehlgeschlagen\(error.map { ": \($0.localizedDescription)" } ?? "")"
        lastSecurityError = message
        status = message
        handleKnownDeviceConnectionFailureIfNeeded()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return }
        connected = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        connectedName = nil
        resetNoiseState()
        let message = error == nil
            ? "Bluetooth-Verbindung getrennt"
            : "Bluetooth-Verbindung getrennt: \(error!.localizedDescription)"
        lastSecurityError = message
        status = message
        handleKnownDeviceConnectionFailureIfNeeded()
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String : Any]) {
        // CoreBluetooth may relaunch the app in the background. Noise session
        // keys are intentionally memory-only, so any restored link starts
        // without a secure session and must complete a fresh Noise XX handshake.
        resetNoiseState()
        if central.state == .poweredOn {
            isReady = true
        }
        if let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] {
            for peripheral in peripherals {
                peripheral.delegate = self
                guard connected == nil else { continue }
                if peripheral.state == .connected {
                    connected = peripheral
                    connectedName = peripheral.name ?? "Ecosys device"
                    status = "Bluetooth-Verbindung wiederhergestellt – neue Noise-XX-Sitzung erforderlich."
                    peripheral.discoverServices([Self.serviceUUID])
                } else if central.state == .poweredOn {
                    // Preserve the pending connection intent; Noise keys are
                    // not restorable, so a fresh handshake runs after connect.
                    connected = peripheral
                    central.connect(peripheral, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
                    status = "Bluetooth-Verbindung wird nach Wiederherstellung erneuert…"
                }
            }
        }
        if let services = dict[CBCentralManagerRestoredStateScanServicesKey] as? [CBUUID] {
            scanUsesServiceFilter = services.contains(Self.serviceUUID)
            isScanningBluetooth = !services.isEmpty
        }
    }
}

// MARK: - Peripheral (client side)

extension BluetoothManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            status = "BLE-Dienste konnten nicht geladen werden: \(error.localizedDescription)"
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            status = "Ecosys-BLE-Dienst auf dem Gerät nicht gefunden"
            return
        }
        peripheral.discoverCharacteristics([Self.txUUID, Self.rxUUID, Self.psmUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            status = "BLE-Characteristics konnten nicht geladen werden: \(error.localizedDescription)"
            return
        }
        txCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.txUUID })
        rxCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.rxUUID })
        guard txCharacteristic != nil, rxCharacteristic != nil else {
            status = "Ecosys-BLE-Characteristics nicht vollständig verfügbar"
            return
        }
        connectedName = peripheral.name ?? "Ecosys device"
        if let psm = service.characteristics?.first(where: { $0.uuid == Self.psmUUID }) {
            // iOS peer: try the faster L2CAP byte stream first and fall back
            // to the GATT fragment transport if it does not open in time.
            status = "BLE-Transport bereit. L2CAP-Kanal wird ausgehandelt…"
            peripheral.readValue(for: psm)
            scheduleL2CAPConnectFallback()
        } else {
            // Windows or older peers without an L2CAP PSM: GATT path.
            beginGATTInitiator()
        }
    }

    private func handlePSMRead(_ characteristic: CBCharacteristic, error: Error?) {
        // Ignore a late PSM response if the GATT fallback is already running.
        guard transportMode == .gatt, l2capRole == nil, !startedGATTInitiator,
              noiseRole == nil, secureNoiseSession == nil else { return }
        guard error == nil else {
            fallbackToGATT(reason: "L2CAP-PSM konnte nicht gelesen werden (\(error!.localizedDescription)).")
            return
        }
        guard let data = characteristic.value, data.count == 2, let peripheral = connected else {
            fallbackToGATT(reason: "L2CAP-PSM ist ungültig.")
            return
        }
        let psm = CBL2CAPPSM(UInt16(data[data.startIndex]) | (UInt16(data[data.startIndex + 1]) << 8))
        guard psm != 0 else {
            fallbackToGATT(reason: "L2CAP-PSM ist ungültig.")
            return
        }
        status = "L2CAP-Kanal wird geöffnet…"
        peripheral.openL2CAPChannel(psm)
    }

    func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard connected?.identifier == peripheral.identifier else {
            channel?.inputStream.close()
            channel?.outputStream.close()
            return
        }
        guard let channel, error == nil else {
            let detail = error?.localizedDescription ?? "unbekannter Fehler"
            fallbackToGATT(reason: "L2CAP nicht verfügbar (\(detail)).")
            return
        }
        resetNoiseState()
        guard attachL2CAP(channel, role: .initiator) else {
            fallbackToGATT(reason: "L2CAP-Kanal ohne Datenstrom.")
            return
        }
        scheduleL2CAPHandshakeFallback()
        startNoiseHandshake(role: .initiator)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            failNoiseHandshake("BLE-Benachrichtigungen konnten nicht aktiviert werden: \(error.localizedDescription)")
            return
        }
        guard characteristic.uuid == Self.rxUUID, characteristic.isNotifying else { return }
        guard transportMode == .gatt else { return }
        startNoiseHandshake(role: .initiator)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid == Self.psmUUID {
            handlePSMRead(characteristic, error: error)
            return
        }
        if let error {
            status = "BLE-Empfang fehlgeschlagen: \(error.localizedDescription)"
            return
        }
        guard characteristic.uuid == Self.rxUUID, let data = characteristic.value else { return }
        receiveBLE(data, from: .initiator)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            isAwaitingCentralWrite = false
            handleTransportSendFailure(error)
            return
        }
        guard isAwaitingCentralWrite else { return }
        isAwaitingCentralWrite = false
        if outgoingFragmentIndex < outgoingFragments.count {
            outgoingFragmentIndex += 1
            if outgoingFragmentIndex >= outgoingFragments.count {
                outgoingFragments = []
                outgoingFragmentIndex = 0
            }
        }
        playOutgoingTransportQueue()
    }

    /// Called by CoreBluetooth when a write-without-response transmit buffer has space again.
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard connected?.identifier == peripheral.identifier, isAwaitingCentralWriteReady else { return }
        isAwaitingCentralWriteReady = false
        playOutgoingTransportQueue()
    }
}

// MARK: - L2CAP stream events

extension BluetoothManager: StreamDelegate {
    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .openCompleted:
            if aStream === l2capInputStream {
                l2capInputOpen = true
            }
            if aStream === l2capOutputStream {
                l2capOutputOpen = true
                flushL2CAPWrites()
            }
        case .hasBytesAvailable:
            if aStream === l2capInputStream {
                readL2CAP()
            }
        case .hasSpaceAvailable:
            if aStream === l2capOutputStream {
                flushL2CAPWrites()
            }
        case .endEncountered, .errorOccurred:
            if aStream === l2capInputStream || aStream === l2capOutputStream {
                let reason = aStream.streamError?.localizedDescription ?? "Verbindung beendet"
                handleL2CAPClosed(reason)
            }
        default:
            break
        }
    }
}

// MARK: - Peripheral role (server side)

extension BluetoothManager: CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        switch peripheral.state {
        case .poweredOn:
            publishPeripheralService()
        case .unauthorized:
            status = "Bluetooth-Berechtigung fehlt – bitte in Einstellungen erlauben"
        case .poweredOff:
            hasPeerSubscriber = false
            activePeripheralCentralID = nil
            activePeripheralCentral = nil
            resetNoiseState()
        default:
            break
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, willRestoreState dict: [String : Any]) {
        resetNoiseState()
        if let services = dict[CBPeripheralManagerRestoredStateServicesKey] as? [CBMutableService],
           let service = services.first(where: { $0.uuid == Self.serviceUUID }) {
            peripheralService = service
            peripheralTxCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.txUUID }) as? CBMutableCharacteristic
            peripheralRxCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.rxUUID }) as? CBMutableCharacteristic
            psmCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.psmUUID }) as? CBMutableCharacteristic
            if let value = psmCharacteristic?.value, value.count == 2 {
                l2capPSM = CBL2CAPPSM(UInt16(value[value.startIndex]) | (UInt16(value[value.startIndex + 1]) << 8))
            }
            l2capPublishRequested = true
            l2capPublishFinished = true
            startAdvertisingIfReady()
            status = "BLE-Dienst wiederhergestellt – neue Noise-XX-Sitzung erforderlich."
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard isAwaitingPeripheralReady else { return }
        isAwaitingPeripheralReady = false
        playOutgoingTransportQueue()
    }

    private func publishPeripheralService() {
        guard peripheralManager.state == .poweredOn else { return }
        if peripheralService != nil {
            startAdvertisingIfReady()
            return
        }
        if !l2capPublishRequested {
            // Publish the L2CAP channel first; the PSM must be known before the
            // service can expose it as a read-only characteristic. If the
            // callback never arrives, the service is still added after a short
            // delay without a PSM so GATT (and Windows) keeps working.
            l2capPublishRequested = true
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.l2capPublishFinished, self.peripheralService == nil else { return }
                self.l2capPublishFinished = true
                self.addPeripheralService(psm: self.l2capPSM)
            }
            l2capPublishFallbackWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
            peripheralManager.publishL2CAPChannel(withEncryption: false)
            return
        }
        if l2capPublishFinished {
            addPeripheralService(psm: l2capPSM)
        }
    }

    private func addPeripheralService(psm: CBL2CAPPSM?) {
        guard peripheralService == nil else { return }
        let tx = CBMutableCharacteristic(
            type: Self.txUUID,
            properties: [.write, .writeWithoutResponse],
            value: nil,
            permissions: [.writeable]
        )
        let rx = CBMutableCharacteristic(
            type: Self.rxUUID,
            properties: [.notify, .read],
            value: nil,
            permissions: [.readable]
        )
        var characteristics: [CBMutableCharacteristic] = [tx, rx]
        if let psm {
            let psmData = Data([UInt8(psm & 0xFF), UInt8((psm >> 8) & 0xFF)])
            let psmChar = CBMutableCharacteristic(
                type: Self.psmUUID,
                properties: [.read],
                value: psmData,
                permissions: [.readable]
            )
            psmCharacteristic = psmChar
            characteristics.append(psmChar)
        }
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = characteristics
        peripheralTxCharacteristic = tx
        peripheralRxCharacteristic = rx
        peripheralService = service
        peripheralManager.add(service)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel PSM: CBL2CAPPSM, error: Error?) {
        l2capPublishFallbackWorkItem?.cancel()
        l2capPublishFallbackWorkItem = nil
        l2capPublishFinished = true
        if let error {
            l2capPSM = nil
            status = "L2CAP-Kanal konnte nicht veröffentlicht werden: \(error.localizedDescription). BLE-GATT bleibt verfügbar."
            addPeripheralService(psm: nil)
            return
        }
        l2capPSM = PSM
        if let existing = peripheralService, psmCharacteristic == nil {
            // The fallback already added the service without a PSM
            // characteristic. Re-add it with the PSM once nobody is using the
            // service, so iOS peers can still find the L2CAP fast path.
            if activePeripheralCentralID == nil, activePeripheralCentral == nil,
               !hasPeerSubscriber, connected == nil {
                peripheralManager.stopAdvertising()
                peripheralService = nil
                peripheralManager.remove(existing)
                addPeripheralService(psm: PSM)
            }
            return
        }
        addPeripheralService(psm: PSM)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard let channel, error == nil else {
            status = "L2CAP-Kanal konnte nicht geöffnet werden\(error.map { ": \($0.localizedDescription)" } ?? "")."
            return
        }
        // CBL2CAPChannel.peer is optional and may be nil or a plain CBPeer on
        // the peripheral side. Never close a working channel because of that;
        // the peer identifier is only a rate-limit key and bookkeeping value.
        let peer = channel.peer as? CBCentral
        let peerKey = peer?.identifier.uuidString ?? "l2cap-unknown-peer"
        guard pairingAttemptLimiter.tryAcquireTransportStep(
            peerID: peerKey,
            dedupeWindow: responderAttemptDedupeWindow
        ) else {
            channel.inputStream?.close()
            channel.outputStream?.close()
            status = "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."
            return
        }
        // A new L2CAP channel is a fresh transport. Any older GATT/L2CAP
        // session (for example from a previous in-app connection) is discarded
        // so its Noise state can never reject the new handshake.
        peripheralGATTSubscriptionDuringL2CAP = false
        resetNoiseState()
        guard attachL2CAP(channel, role: .responder) else {
            activePeripheralCentralID = nil
            activePeripheralCentral = nil
            hasPeerSubscriber = false
            return
        }
        activePeripheralCentralID = peer?.identifier
        activePeripheralCentral = peer
        hasPeerSubscriber = true
        startNoiseHandshake(role: .responder)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            status = "Ecosys-BLE-Dienst konnte nicht veröffentlicht werden: \(error.localizedDescription)"
            peripheralService = nil
            return
        }
        startAdvertisingIfReady()
    }

    private func startAdvertisingIfReady() {
        guard peripheralManager.state == .poweredOn, peripheralService != nil else { return }
        if peripheralManager.isAdvertising { return }
        // Advertise the user's iPhone name for target selection while keeping
        // the private Ecosys service UUID as the discovery filter. The
        // advertised local name is bounded to fit the advertising payload; the
        // service UUID remains the authoritative discovery signal.
        let rawName = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var localName = ""
        for character in rawName {
            let piece = String(character)
            if localName.utf8.count + piece.utf8.count > 20 { break }
            localName.append(character)
        }
        if localName.isEmpty { localName = "Ecosys-iPhone" }
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: localName
        ])
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didStartAdvertising error: Error?) {
        if let error {
            status = "BLE-Werbung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let first = requests.first else { return }
        // While an L2CAP channel carries the session, ignore stale GATT writes
        // from an older subscription instead of feeding them into Noise.
        guard transportMode == .gatt else {
            peripheral.respond(to: first, withResult: .requestNotSupported)
            return
        }
        // Write-without-response lets the central fill several connection events;
        // CoreBluetooth may deliver a batch of requests in one callback. Validate
        // the whole batch first, then feed fragments in order and respond once.
        var batchValid = true
        for request in requests {
            guard request.characteristic.uuid == Self.txUUID,
                  request.offset == 0,
                  let value = request.value, !value.isEmpty else {
                batchValid = false
                break
            }
            guard request.central.identifier == activePeripheralCentralID else {
                peripheral.respond(to: first, withResult: .insufficientAuthentication)
                return
            }
        }
        guard batchValid else {
            peripheral.respond(to: first, withResult: .requestNotSupported)
            return
        }
        for request in requests {
            guard let value = request.value else { continue }
            receiveBLE(value, from: .responder)
            if secureNoiseSession == nil && noiseHandshake == nil && pendingNoiseSession == nil {
                break
            }
        }
        // ATT success acknowledges a syntactically accepted transport fragment.
        // It is never an application-level delivery receipt (file.ack).
        let accepted = secureNoiseSession != nil || noiseHandshake != nil || pendingNoiseSession != nil
        peripheral.respond(to: first, withResult: accepted ? .success : .insufficientAuthentication)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.rxUUID else { return }
        if transportMode == .l2cap {
            // A late GATT subscription (for example from a fallback that
            // started while the L2CAP channel was opening) must not tear down
            // the live L2CAP transport. Remember the subscription so a later
            // L2CAP close can resume the responder handshake on GATT.
            activePeripheralCentralID = central.identifier
            activePeripheralCentral = central
            hasPeerSubscriber = true
            peripheralGATTSubscriptionDuringL2CAP = true
            return
        }
        guard pairingAttemptLimiter.tryAcquireTransportStep(
            peerID: central.identifier.uuidString,
            dedupeWindow: responderAttemptDedupeWindow
        ) else {
            status = "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."
            return
        }
        // Every new subscription is a fresh transport connection. Discard any
        // Noise session, pending SAS, L2CAP channel or queued data from an
        // earlier connection (for example the main app's background link before
        // the user opened the Share Extension) instead of letting the old
        // session reject the new Noise-XX handshake as an invalid frame.
        peripheralGATTSubscriptionDuringL2CAP = false
        resetNoiseState()
        activePeripheralCentralID = central.identifier
        activePeripheralCentral = central
        hasPeerSubscriber = true
        status = "BLE-Gerät verbunden. Starte Noise-XX-Responder…"
        startNoiseHandshake(role: .responder)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.rxUUID, activePeripheralCentralID == central.identifier else { return }
        // A GATT unsubscribe from an old link must not tear down an active
        // L2CAP session with the same device.
        if transportMode == .l2cap {
            peripheralGATTSubscriptionDuringL2CAP = false
            return
        }
        activePeripheralCentralID = nil
        activePeripheralCentral = nil
        hasPeerSubscriber = false
        if noiseRole == .responder { resetNoiseState() }
        if connected == nil {
            status = "Bluetooth bereit"
        }
    }
}

// MARK: - NFC pairing context (read-only, additive)

/// Read-only view of the active SAS pairing for the NFC reader. `nil` unless a
/// Noise handshake is waiting for the SAS comparison. The fingerprint is the
/// first 8 bytes of the 32-byte Noise static public key; it is an identifier,
/// not a trust anchor (the SAS from the handshake is the shared secret).
struct IOSNfcPairingContext {
    let sasDigits: String
    let sasDisplayCode: String
    let remoteFingerprint: String
    let localFingerprint: String
}

extension BluetoothManager {
    var nfcPairingContext: IOSNfcPairingContext? {
        guard let pending = pendingNoiseSession,
              let code = pendingPairingCode,
              let digits = NfcToken.normalizedSAS(code),
              let identity = try? noiseIdentityStore.loadOrCreateIdentity() else {
            return nil
        }
        let localFingerprint = NfcToken.fingerprint(publicKey: identity.publicKey)
        let remoteFingerprint = NfcToken.fingerprint(publicKey: pending.remoteStaticKey)
        guard !localFingerprint.isEmpty, !remoteFingerprint.isEmpty else { return nil }
        return IOSNfcPairingContext(
            sasDigits: digits,
            sasDisplayCode: code,
            remoteFingerprint: remoteFingerprint,
            localFingerprint: localFingerprint
        )
    }

    var localNoiseFingerprint: String? {
        guard let identity = try? noiseIdentityStore.loadOrCreateIdentity() else { return nil }
        let fingerprint = NfcToken.fingerprint(publicKey: identity.publicKey)
        return fingerprint.isEmpty ? nil : fingerprint
    }
}
