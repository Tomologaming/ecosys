import Foundation
import CoreBluetooth
import UIKit
import Combine
import CryptoKit

struct EcosysDevice: Identifiable {
    let id: UUID
    let name: String
    let detail: String
    let icon: String
    let peripheral: CBPeripheral
}

final class BluetoothManager: NSObject, ObservableObject {
    static let serviceUUID = CBUUID(string: "6E6F4D4F-0002-4D4F-4D4F-45434F595300")
    static let txUUID = CBUUID(string: "6E6F4D4F-0003-4D4F-4D4F-45434F595300")
    static let rxUUID = CBUUID(string: "6E6F4D4F-0004-4D4F-4D4F-45434F595300")

    /// UserDefaults key holding the encoded history, the same document the other clients keep.
    static let peersKey = "knownPeers"

    @Published var devices: [EcosysDevice] = []
    @Published var status = "Bluetooth wird initialisiert…"
    @Published var lastMessage: String?
    @Published var isScanning = false
    @Published private(set) var isReady = false
    @Published private(set) var connectedName: String?
    @Published private(set) var hasPeerSubscriber = false
    @Published private(set) var pendingPairingCode: String?
    @Published private(set) var isNoiseAuthenticated = false
    @Published private(set) var areApplicationFramesReady = false
    @Published private(set) var incomingFile = IOSIncomingFileState()
    @Published private(set) var outgoingFile = IOSOutgoingFileState()
    @Published private(set) var pendingFileOffer: IOSIncomingFileOffer?

    /// Authenticated payloads are valid only during this synchronous callback.
    var onSecurePayloadReceived: ((Data) -> Void)?

    /// Local history and legacy UI approvals. An approval is not cryptographic trust.
    @Published private(set) var knownPeers: [KnownPeer] = []

    /// User-facing text sends are enabled only while the authorized encrypted frame path is live.
    var canSend: Bool { canExchangeAuthenticatedFrames && secureNoiseSession != nil }

    var canExchangeAuthenticatedFrames: Bool {
        isNoiseAuthenticated && areApplicationFramesReady
    }

    /// The BLE transport is connected, but this alone never authorizes messages.
    var isTransportConnected: Bool { connectedName != nil || hasPeerSubscriber }

    private let peerStore: KnownPeers
    private var central: CBCentralManager!
    private var connected: CBPeripheral?
    private var txCharacteristic: CBCharacteristic?
    private var rxCharacteristic: CBCharacteristic?
    private let noiseIdentityStore = IOSNoiseIdentityStore()
    private let pairingAttemptLimiter = IOSPairingAttemptLimiter()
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

    private struct IOSBleWriteItem {
        let packet: Data
        let completion: ((Error?) -> Void)?
    }
    private enum FileTransferError: LocalizedError {
        case invalidOffer
        case notReady
        case fileTooLarge
        case fileChanged
        case invalidName

        var errorDescription: String? {
            switch self {
            case .invalidOffer: return "Das Dateiangebot ist ungültig."
            case .notReady: return "Der sichere Dateikanal ist nicht verfügbar."
            case .fileTooLarge: return "Die Datei ist größer als 100 MB und kann nicht übertragen werden."
            case .fileChanged: return "Die Datei hat sich während des Sendens verändert."
            case .invalidName: return "Der Dateiname ist für die Übertragung nicht erlaubt."
            }
        }
    }

    private var bleAssembler: IOSBleFrameReassembler?
    private var bleWriteQueue: [IOSBleWriteItem] = []
    private var bleCentralWriteInFlight = false
    private var bleCentralInFlightCompletion: ((Error?) -> Void)?
    private var incomingReceiver: IOSFileQuarantineReceiver?
    private var activeIncomingOffer: IOSIncomingFileOffer?
    private var receivedChunkCount: UInt32 = 0
    private var outgoingTransferID: String?
    private var outgoingDigest = ""
    private var outgoingChunkCount: UInt32 = 0
    private var outgoingSentChunks: UInt32 = 0
    private var outgoingFileURL: URL?
    private var outgoingFileHandle: FileHandle?
    private var outgoingSecurityScoped = false
    private var outgoingPreparationID: String?

    override init() {
        peerStore = KnownPeers(json: UserDefaults.standard.string(forKey: BluetoothManager.peersKey))
        super.init()
        knownPeers = peerStore.list
        onSecurePayloadReceived = { [weak self] payload in
            self?.handleSecurePayload(payload)
        }
        central = CBCentralManager(delegate: self, queue: .main)
        peripheralManager = CBPeripheralManager(delegate: self, queue: .main)
    }

    // MARK: - Scanning

    func scan() {
        guard central.state == .poweredOn else {
            status = "Bluetooth ist nicht verfügbar"
            return
        }
        devices.removeAll()
        isScanning = true
        status = "Suche nach Ecosys-Geräten…"
        // Do not filter at the controller level. Some Windows BLE stacks omit the
        // service UUID from the first advertisement even though the service is
        // present. We validate the service after discovery instead.
        central.scanForPeripherals(withServices: nil, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            self?.stopScan()
        }
    }

    private func stopScan() {
        if central.state == .poweredOn {
            central.stopScan()
        }
        isScanning = false
        if connected == nil {
            status = devices.isEmpty ? "Keine Ecosys-Geräte gefunden" : "\(devices.count) Gerät(e) gefunden"
        }
    }

    // MARK: - Connection

    func connect(to device: EcosysDevice) {
        if let current = connected, current.identifier != device.peripheral.identifier {
            central.cancelPeripheralConnection(current)
        }
        if let current = connected, current.identifier == device.peripheral.identifier {
            disconnect()
            return
        }

        guard pairingAttemptLimiter.tryAcquire(peerID: device.peripheral.identifier.uuidString) else {
            status = "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."
            return
        }
        status = "Verbinde mit \(device.name)…"
        connected = device.peripheral
        txCharacteristic = nil
        device.peripheral.delegate = self
        central.connect(device.peripheral, options: [CBConnectPeripheralOptionNotifyOnDisconnectionKey: true])
    }

    func disconnect() {
        if let current = connected {
            central.cancelPeripheralConnection(current)
        }
        connected = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        connectedName = nil
        resetNoiseState()
        activePeripheralCentralID = nil
        activePeripheralCentral = nil
        status = hasPeerSubscriber ? "Windows-Gerät verbunden" : "Bluetooth bereit"
    }

    // MARK: - Sending

    /// Decodes only after the Rust session has authenticated, validated and peer-bound the envelope.
    private func handleSecurePayload(_ data: Data) {
        guard
            let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let kind = envelope["type"] as? String,
            let payload = envelope["payload"] as? [String: Any]
        else { return }

        switch kind {
        case "hello":
            let name = payload["deviceName"] as? String ?? "Ecosys-Gerät"
            let platform = payload["platform"] as? String ?? "unbekannte Plattform"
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
        case "file.start":
            guard let transferID = payload["transferId"] as? String,
                  let fileName = payload["fileName"] as? String,
                  let size = (payload["size"] as? NSNumber)?.uint64Value,
                  let chunks = (payload["chunks"] as? NSNumber)?.uint32Value,
                  let sha256 = payload["sha256"] as? String else { return }
            handleIncomingFileOffer(IOSIncomingFileOffer(
                transferID: transferID, fileName: fileName, size: size, chunks: chunks, sha256: sha256
            ))
        case "file.accept":
            guard let transferID = payload["transferId"] as? String else { return }
            handleFileAccept(transferID: transferID)
        case "file.reject":
            guard let transferID = payload["transferId"] as? String else { return }
            handleFileReject(transferID: transferID)
        case "file.chunk":
            guard let transferID = payload["transferId"] as? String,
                  let index = (payload["index"] as? NSNumber)?.uint32Value,
                  let data = payload["data"] as? String else { return }
            handleIncomingFileChunk(transferID: transferID, index: index, base64: data)
        case "file.complete":
            guard let transferID = payload["transferId"] as? String,
                  let sha256 = payload["sha256"] as? String else { return }
            handleIncomingFileComplete(transferID: transferID, sha256: sha256)
        default:
            break
        }
    }

    func sendText(_ text: String) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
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

    private func maximumApplicationWriteLength() -> Int {
        if noiseRole == .initiator, let peripheral = connected {
            return peripheral.maximumWriteValueLength(for: .withResponse)
        }
        return activePeripheralCentral?.maximumUpdateValueLength ?? 0
    }

    /// Sends an already validated envelope inside an authenticated Noise frame.
    /// Application frames are split into ATT-sized BLE packets after encryption.
    private func sendSecurePayload(
        _ payload: Data,
        outgoingTextID: String? = nil,
        completion: ((Error?) -> Void)? = nil
    ) throws {
        guard canExchangeAuthenticatedFrames, let session = secureNoiseSession else {
            throw IOSNoiseError.missingHandle
        }
        let maxPacket = maximumApplicationWriteLength()
        guard maxPacket >= 4 else {
            throw NSError(domain: "EcosysBLE", code: 6, userInfo: [NSLocalizedDescriptionKey: "Das ausgehandelte BLE-Schreiblimit ist zu klein für verschlüsselte Rahmen."])
        }
        var frame = try session.encryptFrame(payload)
        defer { frame.resetBytes(in: 0..<frame.count) }
        let writer = try IOSBleFrameWriter(frame: frame)
        var packets: [Data] = []
        while let packet = try writer.nextPacket(maxPacket: maxPacket) {
            packets.append(packet)
        }
        guard !packets.isEmpty else { throw IOSNoiseError.invalidBuffer }
        do {
            try enqueueBlePackets(packets, completion: completion)
        } catch {
            failNoiseHandshake("Sicherer Versand fehlgeschlagen: \(error.localizedDescription)")
            throw error
        }
        if let outgoingTextID {
            try session.recordOutgoingText(outgoingTextID)
        }
    }

    private func enqueueBlePackets(_ packets: [Data], completion: ((Error?) -> Void)?) throws {
        guard !packets.isEmpty else {
            completion?(nil)
            return
        }
        guard noiseRole != nil else {
            throw NSError(domain: "EcosysBLE", code: 2, userInfo: [NSLocalizedDescriptionKey: "Kein aktiver BLE-Kanal für Noise-Nachrichten verfügbar."])
        }
        for (index, packet) in packets.enumerated() {
            bleWriteQueue.append(IOSBleWriteItem(
                packet: packet,
                completion: index == packets.count - 1 ? completion : nil
            ))
        }
        pumpBleWrites()
    }

    private func pumpBleWrites() {
        guard let role = noiseRole, !bleWriteQueue.isEmpty else { return }
        if role == .initiator {
            guard !bleCentralWriteInFlight, let peripheral = connected, let characteristic = txCharacteristic else { return }
            let item = bleWriteQueue.removeFirst()
            bleCentralWriteInFlight = true
            bleCentralInFlightCompletion = item.completion
            peripheral.writeValue(item.packet, for: characteristic, type: .withResponse)
            return
        }
        guard hasPeerSubscriber, let characteristic = peripheralRxCharacteristic, let central = activePeripheralCentral else { return }
        while !bleWriteQueue.isEmpty {
            let item = bleWriteQueue.removeFirst()
            let sent = peripheralManager.updateValue(item.packet, for: characteristic, onSubscribedCentrals: [central])
            if sent {
                item.completion?(nil)
            } else {
                bleWriteQueue.insert(item, at: 0)
                return
            }
        }
    }

    private func drainBleWrites(error: Error?) {
        let pending = bleWriteQueue
        bleWriteQueue.removeAll()
        let centralCompletion = bleCentralInFlightCompletion
        bleCentralWriteInFlight = false
        bleCentralInFlightCompletion = nil
        for item in pending {
            item.completion?(error)
        }
        centralCompletion?(error)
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
        resetNoiseState()
        status = "SAS-Kopplung abgelehnt. Die Bluetooth-Verbindung bleibt ohne sichere Sitzung."
    }

    private func startNoiseHandshake(role: IOSNoiseRole) {
        guard noiseHandshake == nil, pendingNoiseSession == nil, secureNoiseSession == nil else { return }
        do {
            let handshake = try IOSNoiseHandshake(role: role, identityStore: noiseIdentityStore)
            noiseHandshake = handshake
            noiseRole = role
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

    private func sendNoiseControl(_ message: Data) throws {
        guard !message.isEmpty else { throw IOSNoiseError.invalidBuffer }
        if noiseRole == .initiator, let peripheral = connected, txCharacteristic != nil {
            let maximum = peripheral.maximumWriteValueLength(for: .withResponse)
            guard message.count <= maximum else {
                throw NSError(domain: "EcosysBLE", code: 1, userInfo: [NSLocalizedDescriptionKey: "Noise-Nachricht überschreitet das ausgehandelte BLE-Schreiblimit (\(maximum) Bytes)."])
            }
        } else if noiseRole == .responder {
            guard hasPeerSubscriber, peripheralRxCharacteristic != nil else {
                throw NSError(domain: "EcosysBLE", code: 2, userInfo: [NSLocalizedDescriptionKey: "Kein BLE-Empfänger für die Noise-Nachricht verfügbar."])
            }
            guard let activePeripheralCentral else {
                throw NSError(domain: "EcosysBLE", code: 5, userInfo: [NSLocalizedDescriptionKey: "Kein aktiver BLE-Empfänger registriert."])
            }
            let maximum = activePeripheralCentral.maximumUpdateValueLength
            guard message.count <= maximum else {
                throw NSError(domain: "EcosysBLE", code: 3, userInfo: [NSLocalizedDescriptionKey: "Noise-Nachricht überschreitet das BLE-Benachrichtigungslimit (\(maximum) Bytes)."])
            }
        } else {
            throw NSError(domain: "EcosysBLE", code: 2, userInfo: [NSLocalizedDescriptionKey: "Kein BLE-Empfänger für die Noise-Nachricht verfügbar."])
        }
        try enqueueBlePackets([message], completion: nil)
    }

    private func receiveNoiseControl(_ message: Data) {
        guard !message.isEmpty else { return }
        do {
            if let pending = pendingNoiseSession {
                try pending.receiveConfirmation(message)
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

            let pairingTimeout = DispatchWorkItem { [weak self] in
                self?.failNoiseHandshake("SAS-/Gegenbestätigung abgelaufen. Bitte erneut verbinden.")
            }
            handshakeTimeout = pairingTimeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: pairingTimeout)

            let trustedKeys = try noiseIdentityStore.trustedStaticKeys()
            if trustedKeys.contains(pending.remoteStaticKey) {
                // A pinned peer proves its identity by sending the encrypted
                // confirmation automatically. This also lets a peer that lost
                // its pin during an interrupted first pairing recover safely.
                let confirmation = try pending.sendConfirmation(localUserConfirmed: true)
                localPairingConfirmed = true
                try sendNoiseControl(confirmation)
                status = "Bekannter Noise-Schlüssel erkannt; warte auf verschlüsselte Gegenbestätigung…"
                authorizeNoiseSessionIfReady()
            } else {
                pendingPairingCode = pending.pairingCode
                status = "Vergleiche den SAS-Code auf beiden Geräten und bestätige nur bei Übereinstimmung."
            }
        } catch {
            failNoiseHandshake("Noise-XX-Abschluss fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    private func authorizeNoiseSessionIfReady() {
        guard let pending = pendingNoiseSession else { return }
        guard localPairingConfirmed && remotePairingConfirmed else { return }
        do {
            let session = try pending.authorize(using: noiseIdentityStore)
            pendingNoiseSession = nil
            secureNoiseSession = session
            pendingPairingCode = nil
            isNoiseAuthenticated = true
            handshakeTimeout?.cancel()
            handshakeTimeout = nil
            areApplicationFramesReady = true
            bleAssembler = try? IOSBleFrameReassembler()
            status = "Noise XX authentifiziert · verschlüsselte BLE-Frames bereit."
        } catch {
            failNoiseHandshake("Noise-XX-Autorisierung fehlgeschlagen: \(error.localizedDescription)")
        }
    }

    private func failNoiseHandshake(_ message: String) {
        resetNoiseState()
        lastMessage = message
        status = message
    }

    private func resetNoiseState(fileAbortReason: String = "Verbindung getrennt – Dateiübertragung abgebrochen, Teil-Datei gelöscht.") {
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
        bleAssembler = nil
        drainBleWrites(error: IOSNoiseError.missingHandle)
        abortFileTransfers(reason: fileAbortReason)
    }

    /// Before authorization, BLE bytes are exclusively Noise handshake/control messages.
    /// Afterwards, only Rust-authenticated encrypted frames reach the payload callback.
    // MARK: - Files

    /// Picks a local file, hashes it off the main thread and sends a bounded offer.
    func sendFile(from url: URL) {
        guard canExchangeAuthenticatedFrames else {
            status = "Dateiversand erst nach authentifiziertem Noise-Kanal möglich."
            return
        }
        guard outgoingFile.stage != .preparing, outgoingFile.stage != .waitingForAccept,
              outgoingFile.stage != .sending, activeIncomingOffer == nil else {
            status = "Bitte die laufende Dateiübertragung zuerst abschließen."
            return
        }
        let transferID = UUID().uuidString
        outgoingPreparationID = transferID
        outgoingTransferID = transferID
        outgoingFile = IOSOutgoingFileState(
            stage: .preparing, fileName: url.lastPathComponent, size: 0, sentBytes: 0,
            statusText: "Datei wird geprüft und gelesen…"
        )
        let scoped = url.startAccessingSecurityScopedResource()
        let preparationID = transferID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result: Result<(URL, UInt64, String), Error>
            do {
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .nameKey])
                guard let size = values.fileSize.map({ UInt64($0) }) else {
                    throw FileTransferError.fileChanged
                }
                guard size <= IOSFileTransferRules.maxFileBytes else {
                    throw FileTransferError.fileTooLarge
                }
                let digest = try Self.sha256Hex(of: url)
                result = .success((url, size, digest))
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                result = .failure(error)
            }
            DispatchQueue.main.async {
                guard let self else {
                    if scoped, case .success(let (successURL, _, _)) = result {
                        successURL.stopAccessingSecurityScopedResource()
                    }
                    return
                }
                guard self.outgoingPreparationID == preparationID else {
                    if scoped, case .success(let (successURL, _, _)) = result {
                        successURL.stopAccessingSecurityScopedResource()
                    }
                    return
                }
                self.finishPreparingOutgoingFile(result: result, scoped: scoped)
            }
        }
    }

    private func finishPreparingOutgoingFile(result: Result<(URL, UInt64, String), Error>, scoped: Bool) {
        outgoingPreparationID = nil
        switch result {
        case .failure(let error):
            outgoingFileURL = nil
            outgoingTransferID = nil
            outgoingFile = IOSOutgoingFileState(
                stage: .failed, fileName: outgoingFile.fileName, size: 0, sentBytes: 0,
                statusText: "Datei konnte nicht vorbereitet werden: \(error.localizedDescription)"
            )
        case .success(let (url, size, digest)):
            guard let transferID = outgoingTransferID, canExchangeAuthenticatedFrames,
                  let identity = try? noiseIdentityStore.loadOrCreateIdentity() else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                outgoingFileURL = nil
                outgoingDigest = ""
                outgoingTransferID = nil
                outgoingFile.stage = .failed
                outgoingFile.statusText = FileTransferError.notReady.localizedDescription
                return
            }
            let fileName = IOSFileTransferRules.safeOfferFileName(url.lastPathComponent)
            guard IOSFileTransferRules.isValidFileName(fileName) else {
                if scoped { url.stopAccessingSecurityScopedResource() }
                outgoingFileURL = nil
                outgoingDigest = ""
                outgoingTransferID = nil
                outgoingFile.stage = .failed
                outgoingFile.statusText = FileTransferError.invalidName.localizedDescription
                return
            }
            let chunks = IOSFileTransferRules.chunkCount(for: size)
            do {
                let messageID = UUID().uuidString
                let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
                let envelope = try IOSNoiseMessageEncoder.fileOffer(
                    localPublicKey: identity.publicKey, messageID: messageID, timestampMs: timestamp,
                    transferID: transferID, fileName: fileName, size: size, chunks: chunks, sha256: digest
                )
                outgoingFileURL = url
                outgoingSecurityScoped = scoped
                outgoingDigest = digest
                outgoingChunkCount = chunks
                outgoingSentChunks = 0
                outgoingFile = IOSOutgoingFileState(
                    stage: .waitingForAccept, fileName: fileName, size: size, sentBytes: 0,
                    statusText: "Dateiangebot gesendet – warte auf Annahme…"
                )
                try sendSecurePayload(envelope) { [weak self] error in
                    DispatchQueue.main.async {
                        guard let self, self.outgoingTransferID == transferID,
                              self.outgoingFile.stage == .waitingForAccept else { return }
                        if let error {
                            self.abortOutgoingFile(reason: "Dateiangebot konnte nicht gesendet werden: \(error.localizedDescription)")
                        }
                    }
                }
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                outgoingFileURL = nil
                outgoingDigest = ""
                outgoingTransferID = nil
                outgoingFile.stage = .failed
                outgoingFile.statusText = "Dateiangebot konnte nicht gesendet werden: \(error.localizedDescription)"
            }
        }
    }

    /// Explicit user consent; only now is a bounded quarantine file created.
    func acceptIncomingFile() {
        guard let offer = pendingFileOffer, activeIncomingOffer == nil else { return }
        guard canExchangeAuthenticatedFrames, let identity = try? noiseIdentityStore.loadOrCreateIdentity() else {
            rejectIncomingFile()
            return
        }
        var newReceiver: IOSFileQuarantineReceiver?
        do {
            let receiver = try IOSFileQuarantineReceiver(offer: offer)
            newReceiver = receiver
            try receiver.accept()
            let messageID = UUID().uuidString
            let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
            let envelope = try IOSNoiseMessageEncoder.fileAccept(
                localPublicKey: identity.publicKey, messageID: messageID,
                timestampMs: timestamp, transferID: offer.transferID
            )
            incomingReceiver = receiver
            activeIncomingOffer = offer
            receivedChunkCount = 0
            pendingFileOffer = nil
            incomingFile = IOSIncomingFileState(
                stage: .receiving, offer: offer, receivedBytes: 0, savedPath: nil,
                statusText: "Annahme gesendet – warte auf Dateidaten…"
            )
            do {
                try sendSecurePayload(envelope) { [weak self] error in
                    DispatchQueue.main.async {
                        guard let self, let error else { return }
                        if self.activeIncomingOffer?.transferID == offer.transferID {
                            self.abortIncomingFile(reason: "Datei konnte nicht angenommen werden: \(error.localizedDescription)")
                        }
                    }
                }
            } catch {
                abortIncomingFile(reason: "Datei konnte nicht angenommen werden: \(error.localizedDescription)")
            }
        } catch {
            newReceiver?.discard()
            pendingFileOffer = nil
            incomingFile.stage = .failed
            incomingFile.offer = offer
            incomingFile.statusText = "Datei konnte nicht angenommen werden: \(error.localizedDescription)"
        }
    }

    func rejectIncomingFile() {
        guard let offer = pendingFileOffer else { return }
        pendingFileOffer = nil
        if activeIncomingOffer == nil {
            incomingFile.stage = .rejected
            incomingFile.offer = offer
            incomingFile.statusText = "Dateiangebot abgelehnt."
        }
        guard canExchangeAuthenticatedFrames, let identity = try? noiseIdentityStore.loadOrCreateIdentity() else { return }
        do {
            let messageID = UUID().uuidString
            let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
            let envelope = try IOSNoiseMessageEncoder.fileReject(
                localPublicKey: identity.publicKey, messageID: messageID,
                timestampMs: timestamp, transferID: offer.transferID
            )
            try sendSecurePayload(envelope)
        } catch {
            status = "Ablehnung konnte nicht gesendet werden: \(error.localizedDescription)"
        }
    }

    private func handleIncomingFileOffer(_ offer: IOSIncomingFileOffer) {
        guard canExchangeAuthenticatedFrames else { return }
        guard activeIncomingOffer == nil, pendingFileOffer == nil else {
            sendFileReject(transferID: offer.transferID)
            return
        }
        guard IOSFileTransferRules.isValidFileName(offer.fileName) else {
            sendFileReject(transferID: offer.transferID)
            return
        }
        guard offer.size <= IOSFileTransferRules.maxFileBytes,
              UInt64(offer.chunks) == IOSFileTransferRules.chunkCount(for: offer.size),
              offer.sha256.count == 64,
              offer.sha256.allSatisfy({ $0.isHexDigit }) else {
            sendFileReject(transferID: offer.transferID)
            return
        }
        pendingFileOffer = offer
        incomingFile.stage = .offerPending
        incomingFile.offer = offer
        incomingFile.receivedBytes = 0
        incomingFile.savedPath = nil
        incomingFile.statusText = "Dateiangebot von \(connectedName ?? "Gegenstelle"): \(offer.fileName) (\(IOSFileTransferRules.formatSize(offer.size))) – warte auf Entscheidung."
    }

    private func sendFileReject(transferID: String) {
        guard canExchangeAuthenticatedFrames, let identity = try? noiseIdentityStore.loadOrCreateIdentity() else { return }
        do {
            let messageID = UUID().uuidString
            let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
            let envelope = try IOSNoiseMessageEncoder.fileReject(
                localPublicKey: identity.publicKey, messageID: messageID,
                timestampMs: timestamp, transferID: transferID
            )
            try sendSecurePayload(envelope)
        } catch {
            status = "Ablehnung konnte nicht gesendet werden: \(error.localizedDescription)"
        }
    }

    private func handleFileAccept(transferID: String) {
        guard outgoingTransferID == transferID else { return }
        switch outgoingFile.stage {
        case .waitingForAccept:
            break
        case .sending:
            abortOutgoingFile(reason: "Ungültige doppelte Annahme – Dateiübertragung abgebrochen.")
            return
        default:
            return
        }
        guard let handle = openOutgoingFileHandle(), outgoingFile.size == 0 || outgoingFileURL != nil else {
            abortOutgoingFile(reason: FileTransferError.notReady.localizedDescription)
            return
        }
        outgoingFileHandle = handle
        outgoingFile.stage = .sending
        outgoingFile.sentBytes = 0
        outgoingFile.statusText = "Datei wird gesendet…"
        if outgoingFile.size == 0 {
            sendOutgoingFileComplete()
            return
        }
        outgoingChunkSent()
    }

    private func openOutgoingFileHandle() -> FileHandle? {
        guard let url = outgoingFileURL else { return nil }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            return handle
        } catch {
            return nil
        }
    }

    private func handleFileReject(transferID: String) {
        guard outgoingTransferID == transferID else { return }
        guard outgoingFile.stage == .waitingForAccept || outgoingFile.stage == .sending else { return }
        closeOutgoingHandle()
        if outgoingSecurityScoped { outgoingFileURL?.stopAccessingSecurityScopedResource() }
        outgoingSecurityScoped = false
        outgoingFileURL = nil
        outgoingDigest = ""
        outgoingTransferID = nil
        outgoingChunkCount = 0
        outgoingSentChunks = 0
        outgoingFile.stage = .rejected
        outgoingFile.statusText = "Dateiangebot wurde von der Gegenstelle abgelehnt."
        status = "Dateiangebot abgelehnt."
    }

    private func outgoingChunkSent() {
        guard outgoingFile.stage == .sending, let handle = outgoingFileHandle else { return }
        let index = outgoingSentChunks
        guard index < outgoingChunkCount else { return }
        let begin = UInt64(index) * UInt64(IOSFileTransferRules.chunkBytes)
        let remaining = outgoingFile.size - begin
        let expected = Int(min(UInt64(IOSFileTransferRules.chunkBytes), remaining))
        guard let transferID = outgoingTransferID, !transferID.isEmpty,
              canExchangeAuthenticatedFrames, let identity = try? noiseIdentityStore.loadOrCreateIdentity() else {
            abortOutgoingFile(reason: FileTransferError.notReady.localizedDescription)
            return
        }
        let chunk: Data
        do {
            guard let read = try handle.read(upToCount: expected), read.count == expected else {
                abortOutgoingFile(reason: FileTransferError.fileChanged.localizedDescription)
                return
            }
            chunk = read
        } catch {
            abortOutgoingFile(reason: "Datei konnte nicht gelesen werden: \(error.localizedDescription)")
            return
        }
        do {
            let messageID = UUID().uuidString
            let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
            let envelope = try IOSNoiseMessageEncoder.fileChunk(
                localPublicKey: identity.publicKey, messageID: messageID,
                timestampMs: timestamp, transferID: transferID, index: index, data: chunk
            )
            let nextIndex = index + 1
            try sendSecurePayload(envelope) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.outgoingTransferID == transferID,
                          self.outgoingFile.stage == .sending else { return }
                    if let error {
                        self.abortOutgoingFile(reason: "Dateiübertragung fehlgeschlagen: \(error.localizedDescription)")
                        return
                    }
                    guard self.outgoingSentChunks == index else { return }
                    self.outgoingSentChunks = nextIndex
                    self.outgoingFile.sentBytes = min(UInt64(nextIndex) * UInt64(IOSFileTransferRules.chunkBytes), self.outgoingFile.size)
                    self.outgoingFile.statusText = "Datei wird gesendet…"
                    if nextIndex >= self.outgoingChunkCount {
                        self.sendOutgoingFileComplete()
                    } else {
                        self.outgoingChunkSent()
                    }
                }
            }
        } catch {
            abortOutgoingFile(reason: "Dateidaten konnten nicht gesendet werden: \(error.localizedDescription)")
        }
    }

    private func sendOutgoingFileComplete() {
        guard outgoingFile.stage == .sending, let transferID = outgoingTransferID, !transferID.isEmpty,
              canExchangeAuthenticatedFrames, let identity = try? noiseIdentityStore.loadOrCreateIdentity() else {
            abortOutgoingFile(reason: FileTransferError.notReady.localizedDescription)
            return
        }
        closeOutgoingHandle()
        do {
            let messageID = UUID().uuidString
            let timestamp = Int64(Date().timeIntervalSince1970 * 1000)
            let envelope = try IOSNoiseMessageEncoder.fileComplete(
                localPublicKey: identity.publicKey, messageID: messageID,
                timestampMs: timestamp, transferID: transferID, sha256: outgoingDigest
            )
            try sendSecurePayload(envelope) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.outgoingTransferID == transferID,
                          self.outgoingFile.stage == .sending else { return }
                    if let error {
                        self.abortOutgoingFile(reason: "Abschluss konnte nicht gesendet werden: \(error.localizedDescription)")
                        return
                    }
                    self.outgoingFile.sentBytes = self.outgoingFile.size
                    self.outgoingFile.stage = .sent
                    self.outgoingFile.statusText = "Datei gesendet – keine Zustellbestätigung in Protokoll v1."
                    self.outgoingTransferID = nil
                    if self.outgoingSecurityScoped { self.outgoingFileURL?.stopAccessingSecurityScopedResource() }
                    self.outgoingSecurityScoped = false
                    self.outgoingFileURL = nil
                    self.outgoingDigest = ""
                }
            }
        } catch {
            abortOutgoingFile(reason: "Abschluss konnte nicht gesendet werden: \(error.localizedDescription)")
        }
    }

    private func handleIncomingFileChunk(transferID: String, index: UInt32, base64: String) {
        guard activeIncomingOffer?.transferID == transferID, let receiver = incomingReceiver else { return }
        guard index == receivedChunkCount, index < (activeIncomingOffer?.chunks ?? 0),
              let offer = activeIncomingOffer,
              let data = Data(base64Encoded: base64, options: []), !data.isEmpty else {
            abortIncomingFile(reason: "Ungültiges Dateisegment – Übertragung abgebrochen.")
            return
        }
        let expectedLength = Int(min(UInt64(IOSFileTransferRules.chunkBytes), offer.size - UInt64(index) * UInt64(IOSFileTransferRules.chunkBytes)))
        guard data.count == expectedLength else {
            abortIncomingFile(reason: "Ungültiges Dateisegment – Übertragung abgebrochen.")
            return
        }
        do {
            try receiver.appendChunk(index: index, base64: base64)
        } catch {
            abortIncomingFile(reason: "Dateisegment konnte nicht geprüft werden – Übertragung abgebrochen.")
            return
        }
        receivedChunkCount = index + 1
        incomingFile.receivedBytes = min(UInt64(receivedChunkCount) * UInt64(IOSFileTransferRules.chunkBytes), offer.size)
        incomingFile.statusText = "Datei wird empfangen…"
    }

    private func handleIncomingFileComplete(transferID: String, sha256: String) {
        guard activeIncomingOffer?.transferID == transferID, let receiver = incomingReceiver, let offer = activeIncomingOffer else { return }
        guard receivedChunkCount == offer.chunks else {
            abortIncomingFile(reason: "Unvollständige Datei – Übertragung abgebrochen.")
            return
        }
        guard sha256.lowercased() == offer.sha256.lowercased() else {
            abortIncomingFile(reason: "Datei nicht verifiziert – Teil-Datei gelöscht.")
            return
        }
        do {
            let destination = try receiver.finish()
            incomingReceiver = nil
            activeIncomingOffer = nil
            incomingFile.stage = .completed
            incomingFile.receivedBytes = offer.size
            incomingFile.savedPath = destination.path
            incomingFile.statusText = "Datei verifiziert und gespeichert."
        } catch {
            abortIncomingFile(reason: "Datei konnte nicht gespeichert werden: \(error.localizedDescription)")
        }
    }

    private func abortIncomingFile(reason: String) {
        incomingReceiver?.discard()
        incomingReceiver = nil
        let offer = activeIncomingOffer
        activeIncomingOffer = nil
        receivedChunkCount = 0
        guard offer != nil || incomingFile.stage == .receiving else { return }
        incomingFile.stage = .aborted
        incomingFile.statusText = reason
    }

    private func abortOutgoingFile(reason: String) {
        closeOutgoingHandle()
        if outgoingSecurityScoped { outgoingFileURL?.stopAccessingSecurityScopedResource() }
        outgoingSecurityScoped = false
        outgoingFileURL = nil
        outgoingDigest = ""
        outgoingTransferID = nil
        outgoingPreparationID = nil
        outgoingFile.stage = .failed
        outgoingFile.statusText = reason
    }

    private func closeOutgoingHandle() {
        try? outgoingFileHandle?.close()
        outgoingFileHandle = nil
    }

    private func abortFileTransfers(reason: String) {
        let hadIncoming = activeIncomingOffer != nil || pendingFileOffer != nil || incomingFile.stage == .receiving
        let hadOutgoing = outgoingTransferID != nil || outgoingFile.stage == .preparing || outgoingFile.stage == .waitingForAccept || outgoingFile.stage == .sending
        incomingReceiver?.discard()
        incomingReceiver = nil
        activeIncomingOffer = nil
        pendingFileOffer = nil
        receivedChunkCount = 0
        closeOutgoingHandle()
        if outgoingSecurityScoped { outgoingFileURL?.stopAccessingSecurityScopedResource() }
        outgoingSecurityScoped = false
        outgoingFileURL = nil
        outgoingDigest = ""
        outgoingTransferID = nil
        outgoingPreparationID = nil
        outgoingChunkCount = 0
        outgoingSentChunks = 0
        if hadIncoming {
            incomingFile.stage = .aborted
            incomingFile.statusText = reason
        }
        if hadOutgoing {
            outgoingFile.stage = .aborted
            outgoingFile.statusText = reason
        }
    }

    private static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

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

    private func receive(_ data: Data, from role: IOSNoiseRole) {
        guard !data.isEmpty else { return }
        guard noiseRole == role else {
            status = "BLE-Daten eines nicht aktiven Verbindungswegs verworfen."
            return
        }
        if let session = secureNoiseSession {
            // Reassemble ordered BLE fragments first; the Rust core authenticates the
            // complete length-prefixed frame before any plaintext reaches the app.
            do {
                guard let assembler = bleAssembler else {
                    throw NSError(domain: "EcosysBLE", code: 7, userInfo: [NSLocalizedDescriptionKey: "BLE-Empfänger ist nicht bereit."])
                }
                guard let frame = try assembler.push(data) else { return }
                var plaintext = try session.decryptFrame(frame)
                defer {
                    if !plaintext.isEmpty { plaintext.resetBytes(in: 0..<plaintext.count) }
                }
                try session.validateMessage(plaintext)
                status = "Authentifizierter BLE-Frame empfangen."
                onSecurePayloadReceived?(plaintext)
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
            status = "Bluetooth bereit"
        case .poweredOff:
            isReady = false
            status = "Bluetooth ist ausgeschaltet"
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
        guard devices.first(where: { $0.id == peripheral.identifier }) == nil else { return }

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
        guard hasEcosysService || hasEcosysName else { return }

        devices.append(EcosysDevice(
            id: peripheral.identifier,
            name: name,
            detail: "Bluetooth Low Energy",
            icon: "antenna.radiowaves.left.and.right",
            peripheral: peripheral
        ))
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
            if noiseRole == .initiator { resetNoiseState() }
        }
        status = "Verbindung fehlgeschlagen\(error.map { ": \($0.localizedDescription)" } ?? "")"
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard connected?.identifier == peripheral.identifier else { return }
        connected = nil
        txCharacteristic = nil
        rxCharacteristic = nil
        connectedName = nil
        if noiseRole == .initiator { resetNoiseState() }
        status = error == nil
            ? "Bluetooth-Verbindung getrennt"
            : "Bluetooth-Verbindung getrennt: \(error!.localizedDescription)"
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
        peripheral.discoverCharacteristics([Self.txUUID, Self.rxUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            status = "BLE-Characteristics konnten nicht geladen werden: \(error.localizedDescription)"
            return
        }
        txCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.txUUID })
        rxCharacteristic = service.characteristics?.first(where: { $0.uuid == Self.rxUUID })
        guard txCharacteristic != nil, let rx = rxCharacteristic else {
            status = "Ecosys-BLE-Characteristics nicht vollständig verfügbar"
            return
        }
        peripheral.setNotifyValue(true, for: rx)
        connectedName = peripheral.name ?? "Ecosys device"
        status = "BLE-Transport bereit. Warte auf aktivierte Benachrichtigungen für Noise XX."
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            failNoiseHandshake("BLE-Benachrichtigungen konnten nicht aktiviert werden: \(error.localizedDescription)")
            return
        }
        guard characteristic.uuid == Self.rxUUID, characteristic.isNotifying else { return }
        startNoiseHandshake(role: .initiator)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error {
            status = "BLE-Empfang fehlgeschlagen: \(error.localizedDescription)"
            return
        }
        guard let data = characteristic.value else { return }
        receive(data, from: .initiator)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard bleCentralWriteInFlight else { return }
        bleCentralWriteInFlight = false
        let completion = bleCentralInFlightCompletion
        bleCentralInFlightCompletion = nil
        if let error {
            completion?(error)
            failNoiseHandshake("BLE-Senden fehlgeschlagen: \(error.localizedDescription)")
            return
        }
        completion?(nil)
        pumpBleWrites()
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
            resetNoiseState()
        default:
            break
        }
    }

    private func publishPeripheralService() {
        guard peripheralManager.state == .poweredOn else { return }
        if peripheralService != nil {
            startAdvertisingIfReady()
            return
        }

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
        let service = CBMutableService(type: Self.serviceUUID, primary: true)
        service.characteristics = [tx, rx]
        peripheralTxCharacteristic = tx
        peripheralRxCharacteristic = rx
        peripheralService = service
        peripheralManager.add(service)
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
        peripheralManager.startAdvertising([
            CBAdvertisementDataServiceUUIDsKey: [Self.serviceUUID],
            CBAdvertisementDataLocalNameKey: "Ecosys"
        ])
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didStartAdvertising error: Error?) {
        if let error {
            status = "BLE-Werbung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        pumpBleWrites()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard requests.count == 1, let request = requests.first,
              request.characteristic.uuid == Self.txUUID,
              let value = request.value, !value.isEmpty else {
            if let first = requests.first {
                peripheral.respond(to: first, withResult: .requestNotSupported)
            }
            return
        }
        guard request.central.identifier == activePeripheralCentralID else {
            peripheral.respond(to: request, withResult: .insufficientAuthentication)
            return
        }
        receive(value, from: .responder)
        // ATT success acknowledges a syntactically accepted handshake control or
        // authenticated frame; it is not an application-level delivery receipt.
        let accepted = secureNoiseSession != nil || noiseHandshake != nil || pendingNoiseSession != nil
        // This is only an ATT transport acknowledgement, never an app-data ack.
        peripheral.respond(to: request, withResult: accepted ? .success : .insufficientAuthentication)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didSubscribeTo characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.rxUUID else { return }
        if let activePeripheralCentralID, activePeripheralCentralID != central.identifier {
            status = "Ein anderes Gerät verwendet bereits die sichere BLE-Verbindung."
            return
        }
        guard pairingAttemptLimiter.tryAcquire(peerID: central.identifier.uuidString) else {
            status = "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten."
            return
        }
        activePeripheralCentralID = central.identifier
        activePeripheralCentral = central
        hasPeerSubscriber = true
        status = "BLE-Gerät verbunden. Starte Noise-XX-Responder…"
        startNoiseHandshake(role: .responder)
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral,
                           didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard characteristic.uuid == Self.rxUUID, activePeripheralCentralID == central.identifier else { return }
        activePeripheralCentralID = nil
        activePeripheralCentral = nil
        hasPeerSubscriber = false
        if noiseRole == .responder { resetNoiseState() }
        if connected == nil {
            status = "Bluetooth bereit"
        }
    }
}
