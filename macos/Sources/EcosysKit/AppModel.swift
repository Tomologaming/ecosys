import AppKit
import Combine
import Foundation
import Network

struct QueuedFile: Identifiable, Equatable {
    let id: UUID
    let url: URL
    let name: String
    let size: UInt64
}

struct TransferRecord: Identifiable, Equatable {
    enum Kind: Equatable {
        case outgoing
        case incoming
    }

    enum State: Equatable {
        case preparing
        case waitingForAcceptance
        case transferring
        case verifying
        case completed(savedPath: String?)
        case failed(String)
        case cancelled(String)
    }

    let id: String
    let kind: Kind
    let fileName: String
    let peerName: String
    let totalBytes: UInt64
    var transferredBytes: UInt64
    var state: State
    let startedAt: Date

    var progress: Double {
        guard totalBytes > 0 else {
            switch state {
            case .completed: return 1
            default: return 0
            }
        }
        return min(max(Double(transferredBytes) / Double(totalBytes), 0), 1)
    }

    var isActive: Bool {
        switch state {
        case .preparing, .waitingForAcceptance, .transferring, .verifying:
            return true
        default:
            return false
        }
    }
}

struct PairingPrompt: Identifiable, Equatable {
    let id: UUID
    let deviceName: String
    let code: String
    var localConfirmed: Bool
    var remoteConfirmed: Bool
    let isPinned: Bool
}

struct IncomingOfferPrompt: Identifiable, Equatable {
    let id: String
    let offer: IncomingFileOffer
    let senderName: String
}

struct ReceivedFile: Identifiable, Equatable {
    let id: UUID
    let name: String
    let url: URL
    let size: UInt64
    let date: Date
}

enum ConnectionState: Equatable {
    case idle
    case connecting(String)
    case handshaking(String)
    case pairing(deviceName: String)
    case authenticating(String)
    case authenticated(peerName: String)
    case closed(String)
}

enum ListenerState: Equatable {
    case starting
    case ready(port: UInt16)
    case unavailable(String)
}

private enum SessionTimeoutKind {
    case connect
    case handshake
    case pairing
}

/// Main-actor-by-convention model of the macOS app. All callbacks from the
/// transport layer hop to the main queue; every user-facing property is
/// `@Published` so SwiftUI updates stay in sync.
final class AppModel: ObservableObject {
    enum DefaultsKey {
        static let deviceName = "ecosys.macos.deviceName"
        static let receiveDirectory = "ecosys.macos.receiveDirectory"
    }

    // MARK: - Settings

    @Published var deviceName: String {
        didSet { UserDefaults.standard.set(deviceName, forKey: DefaultsKey.deviceName) }
    }
    @Published var receiveDirectoryPath: String {
        didSet { UserDefaults.standard.set(receiveDirectoryPath, forKey: DefaultsKey.receiveDirectory) }
    }

    // MARK: - Published state

    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var isScanning = false
    @Published private(set) var listenerState: ListenerState = .starting

    @Published private(set) var connectionState: ConnectionState = .idle
    @Published var selectedDeviceID: String?
    @Published var pairingPrompt: PairingPrompt?
    @Published private(set) var activePeer: DiscoveredDevice?

    @Published var outgoingQueue: [QueuedFile] = []
    @Published private(set) var transfers: [TransferRecord] = []
    @Published var incomingOfferPrompt: IncomingOfferPrompt?
    @Published private(set) var receivedFiles: [ReceivedFile] = []

    @Published var alertMessage: String?

    @Published private(set) var identityReady = false
    @Published private(set) var localDeviceID: String?
    @Published private(set) var identityError: String?

    // MARK: - Private state

    private let identityStore = NoiseIdentityStore()
    private let attemptLimiter = PairingAttemptLimiter()
    private var listener: LANListener?
    private var localPublicKey: Data?

    private var connection: LANConnection?
    private var connectionRole: NoiseRole?
    private var peerName = ""
    private var peerPlatform = "unknown"
    private var handshake: NoiseHandshake?
    private var pendingSession: NoisePendingSession?
    private var secureSession: NoiseSecureSession?
    private var localPairingConfirmed = false
    private var remotePairingConfirmed = false
    private var pendingSendAfterAuth = false

    private var sessionTimeout: DispatchWorkItem?
    private var transferTimeout: DispatchWorkItem?

    // Outgoing transfer
    private var activeSender: FileSenderStateMachine?
    private var activeChunkSource: FileChunkSource?

    // Incoming transfer
    private var incomingReceiver: QuarantineReceiver?
    private var incomingOffer: IncomingFileOffer?
    private var recentCompletedTransfers: [String: String] = [:]
    private var recentCompletedOrder: [String] = []

    private let offerTimeoutSeconds: TimeInterval = 30
    private let chunkAckTimeoutSeconds: TimeInterval = 60
    private let finishTimeoutSeconds: TimeInterval = 30

    // MARK: - Init

    init() {
        let defaults = UserDefaults.standard
        let storedName = defaults.string(forKey: DefaultsKey.deviceName)
        deviceName = (storedName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? storedName!
            : LANDeviceInfo.localDisplayName()
        if let storedDir = defaults.string(forKey: DefaultsKey.receiveDirectory), !storedDir.isEmpty {
            receiveDirectoryPath = storedDir
        } else {
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
            receiveDirectoryPath = downloads.path
        }

        QuarantineReceiver.purgeStaleQuarantineFiles()

        do {
            let identity = try identityStore.loadOrCreateIdentity()
            localPublicKey = identity.publicKey
            localDeviceID = try NoiseMessageEncoder.deviceID(fromStaticKey: identity.publicKey)
            identityReady = true
        } catch {
            identityError = error.localizedDescription
            identityReady = false
        }

        let listener = LANListener(port: LANProtocol.defaultPort) { [weak self] in
            let name = self?.deviceName ?? LANDeviceInfo.localDisplayName()
            return LANDeviceInfo.infoBody(port: LANProtocol.defaultPort, name: name, platform: "macos")
        }
        listener.onReady = { [weak self] port in
            self?.listenerState = .ready(port: port)
        }
        listener.onStateChange = { [weak self] message in
            self?.listenerState = .unavailable(message)
        }
        listener.onInboundNoise = { [weak self] connection, initial in
            self?.handleInboundConnection(connection, initialData: initial)
        }
        self.listener = listener
        listener.start()
    }

    // MARK: - Computed helpers

    var receiveDirectoryURL: URL {
        URL(fileURLWithPath: receiveDirectoryPath, isDirectory: true)
    }

    var isAuthenticated: Bool {
        if case .authenticated = connectionState { return true }
        return false
    }

    var connectedPeerName: String? {
        if case .authenticated(let name) = connectionState { return name }
        return nil
    }

    var selectedDevice: DiscoveredDevice? {
        guard let selectedDeviceID else { return nil }
        return devices.first(where: { $0.id == selectedDeviceID })
    }

    var isTransferActive: Bool {
        activeSender != nil || incomingOffer != nil
    }

    func platformLabel(_ platform: String) -> String {
        switch platform.lowercased() {
        case "macos": return "macOS"
        case "ios", "ipados": return "iOS"
        case "windows": return "Windows"
        case "android": return "Android"
        case "unknown", "unbekannt", "": return L10n.shared.t("device.unknownPlatform")
        default: return platform.prefix(1).uppercased() + platform.dropFirst()
        }
    }

    // MARK: - Settings / file picking

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L10n.shared.t("files.addFiles")
        if panel.runModal() == .OK {
            addFiles(panel.urls)
        }
    }

    func pickReceiveDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = receiveDirectoryURL
        panel.prompt = L10n.shared.t("common.chooseFolder")
        if panel.runModal() == .OK, let url = panel.url {
            receiveDirectoryPath = url.path
        }
    }

    func addFiles(_ urls: [URL]) {
        var firstMessage: String?
        for url in urls {
            let name = url.lastPathComponent
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                firstMessage = firstMessage ?? L10n.shared.f("files.notRegularFile", name)
                continue
            }
            guard FileTransferRules.isValidFileName(name) else {
                firstMessage = firstMessage ?? L10n.shared.f("files.invalidName", name)
                continue
            }
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            let size = UInt64(max(0, values?.fileSize ?? 0))
            guard size <= FileTransferRules.maxFileBytes else {
                firstMessage = firstMessage ?? L10n.shared.f("files.limitExceeded", name)
                continue
            }
            if outgoingQueue.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) {
                continue
            }
            outgoingQueue.append(QueuedFile(id: UUID(), url: url, name: name, size: size))
        }
        if let firstMessage {
            alertMessage = firstMessage
        }
    }

    func removeQueuedFile(_ id: UUID) {
        outgoingQueue.removeAll { $0.id == id }
    }

    func clearQueue() {
        guard activeSender == nil else { return }
        outgoingQueue.removeAll()
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Discovery

    func scan() {
        guard !isScanning else { return }
        isScanning = true
        LANDiscovery.scan { [weak self] found in
            guard let self else { return }
            self.isScanning = false
            self.devices = found
            if let selected = self.selectedDeviceID,
               self.connection == nil,
               !found.contains(where: { $0.id == selected }) {
                self.selectedDeviceID = nil
            }
        }
    }

    func select(device: DiscoveredDevice) {
        selectedDeviceID = device.id
    }

    // MARK: - Connection lifecycle

    func connect(to device: DiscoveredDevice) {
        guard identityReady else {
            alertMessage = L10n.shared.f("session.identityUnavailable", identityError ?? "")
            return
        }
        guard connection == nil, handshake == nil, pendingSession == nil, secureSession == nil else {
            return
        }
        guard attemptLimiter.tryAcquire(peerID: device.id) else {
            alertMessage = L10n.shared.t("session.tooManyAttempts")
            return
        }
        guard let channel = LANConnection(host: device.host, port: device.port) else {
            alertMessage = L10n.shared.t("session.connectTimeout")
            return
        }
        peerName = device.name
        peerPlatform = device.platform
        activePeer = device
        connectionRole = .initiator
        attach(channel: channel)
        connectionState = .connecting(device.name)
        channel.onReady = { [weak self] in
            guard let self, self.connection === channel else { return }
            self.connectionState = .handshaking(self.peerName)
            self.beginHandshake(role: .initiator)
        }
        channel.start()
        scheduleSessionTimeout(8, kind: .connect)
    }

    func connectSelectedDevice() {
        guard let device = selectedDevice else { return }
        connect(to: device)
    }

    func disconnect() {
        guard connection != nil || secureSession != nil || pendingSession != nil || handshake != nil else { return }
        closeConnection(reason: nil)
    }

    private func attach(channel: LANConnection) {
        connection = channel
        channel.onMessage = { [weak self] message in
            self?.handleInboundMessage(message)
        }
        channel.onClosed = { [weak self] reason in
            self?.handleTransportClosed(reason: reason)
        }
    }

    private func handleInboundConnection(_ nwConnection: NWConnection, initialData: Data) {
        guard connection == nil, handshake == nil, pendingSession == nil, secureSession == nil else {
            nwConnection.cancel()
            return
        }
        guard identityReady else {
            nwConnection.cancel()
            return
        }
        let endpointText = "\(nwConnection.endpoint)"
        let hostKey = endpointText.components(separatedBy: ":").first ?? endpointText
        guard attemptLimiter.tryAcquire(peerID: "lan-in-\(hostKey)") else {
            nwConnection.cancel()
            return
        }
        let channel = LANConnection(connection: nwConnection)
        peerName = hostKey.isEmpty ? "Ecosys-Gerät" : hostKey
        peerPlatform = "unknown"
        activePeer = DiscoveredDevice(
            id: DiscoveredDevice.identifier(host: hostKey, port: LANProtocol.defaultPort),
            name: peerName,
            platform: "unknown",
            host: hostKey,
            port: LANProtocol.defaultPort
        )
        connectionRole = .responder
        attach(channel: channel)
        connectionState = .handshaking(peerName)
        channel.start()
        beginHandshake(role: .responder)
        do {
            try channel.feed(initialData)
        } catch {
            closeConnection(reason: L10n.shared.f("session.handshakeFailed", L10n.shared.t("error.protocol_error")))
        }
    }

    private func beginHandshake(role: NoiseRole) {
        do {
            let hs = try NoiseHandshake(role: role, identityStore: identityStore)
            handshake = hs
            localPairingConfirmed = false
            remotePairingConfirmed = false
            scheduleSessionTimeout(30, kind: .handshake)
            if role == .initiator {
                let message = try hs.write()
                try sendControl(message)
            }
        } catch {
            closeConnection(reason: L10n.shared.f("session.handshakeFailed", error.localizedDescription))
        }
    }

    private func handleInboundMessage(_ data: Data) {
        guard !data.isEmpty else { return }

        if let session = secureSession {
            do {
                var plaintext = try session.decryptFrame(data)
                defer {
                    if !plaintext.isEmpty { plaintext.resetBytes(in: 0..<plaintext.count) }
                }
                try session.validateMessage(plaintext)
                handleAuthenticatedEnvelope(plaintext)
            } catch {
                closeConnection(reason: L10n.shared.f("session.invalidFrame", error.localizedDescription))
            }
            return
        }

        if let pending = pendingSession {
            do {
                try pending.receiveConfirmation(data)
            } catch {
                closeConnection(reason: L10n.shared.t("session.peerRejected"))
                return
            }
            remotePairingConfirmed = true
            if var prompt = pairingPrompt {
                prompt.remoteConfirmed = true
                pairingPrompt = prompt
            }
            authorizeIfReady()
            return
        }

        guard let hs = handshake, let role = connectionRole else {
            closeConnection(reason: L10n.shared.t("session.unexpectedData"))
            return
        }

        do {
            let payload = try hs.read(data)
            guard payload.isEmpty else {
                throw NoiseCoreError.invalidBuffer
            }
            if role == .responder && !hs.isFinished {
                let message2 = try hs.write()
                try sendControl(message2)
            } else if role == .initiator && !hs.isFinished {
                let message3 = try hs.write()
                try sendControl(message3)
                completeHandshake()
            } else if role == .responder && hs.isFinished {
                completeHandshake()
            }
        } catch {
            closeConnection(reason: L10n.shared.f("session.handshakeFailed", error.localizedDescription))
        }
    }

    private func completeHandshake() {
        guard let hs = handshake else { return }
        do {
            let pending = try hs.finish()
            handshake = nil
            pendingSession = pending
            localPairingConfirmed = false
            remotePairingConfirmed = false
            let isPinned = (try? identityStore.isTrusted(pending.remoteStaticKey)) ?? false
            cancelSessionTimeout()
            scheduleSessionTimeout(90, kind: .pairing)
            pairingPrompt = PairingPrompt(
                id: UUID(),
                deviceName: peerName,
                code: pending.pairingCode,
                localConfirmed: false,
                remoteConfirmed: false,
                isPinned: isPinned
            )
            connectionState = .pairing(deviceName: peerName)
        } catch {
            closeConnection(reason: L10n.shared.f("session.handshakeFailed", error.localizedDescription))
        }
    }

    /// Called by the pairing sheet. Sends the encrypted CONFIRM_PAIR control
    /// message only after the local user compared and confirmed the SAS code.
    func confirmPairing() {
        guard let pending = pendingSession, var prompt = pairingPrompt, !prompt.localConfirmed else { return }
        do {
            let confirmation = try pending.sendConfirmation(localUserConfirmed: true)
            try sendControl(confirmation)
            localPairingConfirmed = true
            prompt.localConfirmed = true
            pairingPrompt = prompt
            authorizeIfReady()
        } catch {
            closeConnection(reason: L10n.shared.f("session.handshakeFailed", error.localizedDescription))
        }
    }

    func rejectPairing() {
        let reason = L10n.shared.t("session.peerRejected")
        if let pending = pendingSession, let rejection = try? pending.sendRejection() {
            try? sendControl(rejection)
        }
        let channel = connection
        connection = nil
        channel?.onMessage = nil
        channel?.onClosed = nil
        cancelSessionTimeout()
        pendingSession = nil
        handshake = nil
        pairingPrompt = nil
        localPairingConfirmed = false
        remotePairingConfirmed = false
        connectionRole = nil
        pendingSendAfterAuth = false
        activePeer = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            channel?.cancel()
        }
        failActiveTransfers(reason: reason)
        connectionState = .closed(reason)
    }

    private func authorizeIfReady() {
        guard localPairingConfirmed, remotePairingConfirmed, let pending = pendingSession else { return }
        connectionState = .authenticating(peerName)
        do {
            let session = try pending.authorize(using: identityStore)
            pendingSession = nil
            secureSession = session
            cancelSessionTimeout()
            pairingPrompt = nil
            connectionState = .authenticated(peerName: peerName)
            if pendingSendAfterAuth {
                pendingSendAfterAuth = false
                beginNextOutgoingFile()
            }
        } catch {
            closeConnection(reason: L10n.shared.f("session.handshakeFailed", error.localizedDescription))
        }
    }

    private func handleTransportClosed(reason: String) {
        guard connection != nil || secureSession != nil || pendingSession != nil || handshake != nil else { return }
        closeConnection(reason: reason)
    }

    private func closeConnection(reason: String?) {
        cancelSessionTimeout()
        let channel = connection
        connection = nil
        channel?.onMessage = nil
        channel?.onClosed = nil
        channel?.cancel()
        failActiveTransfers(reason: reason ?? L10n.shared.t("error.connection_lost"))
        secureSession?.close()
        secureSession = nil
        pendingSession = nil
        handshake = nil
        pairingPrompt = nil
        localPairingConfirmed = false
        remotePairingConfirmed = false
        connectionRole = nil
        pendingSendAfterAuth = false
        activePeer = nil
        if let reason {
            connectionState = .closed(reason)
        } else {
            connectionState = .idle
        }
    }

    private func scheduleSessionTimeout(_ seconds: TimeInterval, kind: SessionTimeoutKind) {
        cancelSessionTimeout()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            switch kind {
            case .connect:
                self.closeConnection(reason: L10n.shared.t("session.connectTimeout"))
            case .handshake:
                self.closeConnection(reason: L10n.shared.t("session.handshakeTimeout"))
            case .pairing:
                self.closeConnection(reason: L10n.shared.t("session.pairingTimeout"))
            }
        }
        sessionTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func cancelSessionTimeout() {
        sessionTimeout?.cancel()
        sessionTimeout = nil
    }

    // MARK: - Low-level send helpers

    private func localPublicKeyOrThrow() throws -> Data {
        if let key = localPublicKey { return key }
        let identity = try identityStore.loadOrCreateIdentity()
        localPublicKey = identity.publicKey
        return identity.publicKey
    }

    private func sendControl(_ message: Data) throws {
        guard let connection else { throw NoiseCoreError.missingHandle }
        try connection.send(message)
    }

    private func sendEnvelope(_ envelope: Data) throws {
        guard let session = secureSession else { throw NoiseCoreError.missingHandle }
        let frame = try session.encryptFrame(envelope)
        try sendControl(frame)
    }

    // MARK: - Outgoing files

    func sendQueuedFiles() {
        guard !outgoingQueue.isEmpty else { return }
        if isAuthenticated {
            guard activeSender == nil, incomingOffer == nil else {
                alertMessage = L10n.shared.t("files.transferInProgress")
                return
            }
            beginNextOutgoingFile()
            return
        }
        if incomingOffer != nil || activeSender != nil {
            alertMessage = L10n.shared.t("files.transferInProgress")
            return
        }
        if connection != nil || pendingSession != nil || handshake != nil {
            pendingSendAfterAuth = true
            return
        }
        guard let device = selectedDevice else {
            alertMessage = L10n.shared.t("files.sendNoDevice")
            return
        }
        pendingSendAfterAuth = true
        connect(to: device)
    }

    func sendQueuedFiles(to device: DiscoveredDevice) {
        selectedDeviceID = device.id
        sendQueuedFiles()
    }

    private func beginNextOutgoingFile() {
        guard secureSession != nil, connection != nil else { return }
        guard activeSender == nil else { return }
        guard incomingOffer == nil, incomingReceiver == nil, incomingOfferPrompt == nil else {
            alertMessage = L10n.shared.t("files.transferInProgress")
            return
        }
        guard !outgoingQueue.isEmpty else { return }

        let queued = outgoingQueue.removeFirst()
        let source: FileChunkSource
        do {
            source = try FileChunkSource(url: queued.url)
        } catch {
            let message = (error as? FileChunkError)?.localizedMessage ?? L10n.shared.t("files.unreadable")
            appendTransfer(TransferRecord(
                id: UUID().uuidString.lowercased(),
                kind: .outgoing,
                fileName: queued.name,
                peerName: peerName,
                totalBytes: queued.size,
                transferredBytes: 0,
                state: .failed(message),
                startedAt: Date()
            ))
            alertMessage = message
            beginNextOutgoingFile()
            return
        }

        let offer = IncomingFileOffer(
            transferID: FileTransferRules.randomTransferID(),
            fileName: queued.name,
            size: source.size,
            chunks: source.chunks,
            sha256: source.sha256
        )
        var machine = FileSenderStateMachine(offer: offer)
        let effect = machine.handle(.start)
        activeSender = machine
        activeChunkSource = source
        appendTransfer(TransferRecord(
            id: offer.transferID,
            kind: .outgoing,
            fileName: offer.fileName,
            peerName: peerName,
            totalBytes: offer.size,
            transferredBytes: 0,
            state: .preparing,
            startedAt: Date()
        ))
        executeSenderEffect(effect, offer: offer)
    }

    private func executeSenderEffect(_ effect: FileSenderEffect, offer: IncomingFileOffer) {
        let recordID = offer.transferID
        switch effect {
        case .none:
            break
        case .sendOffer:
            do {
                let envelope = try NoiseMessageEncoder.offer(localPublicKey: try localPublicKeyOrThrow(), offer: offer)
                try sendEnvelope(envelope)
                updateTransfer(recordID) { $0.state = .waitingForAcceptance }
                scheduleTransferTimeout(offerTimeoutSeconds)
            } catch {
                finishOutgoing(code: "protocol_error", detail: error.localizedDescription)
            }
        case .sendChunk(let index):
            do {
                guard let source = activeChunkSource else { throw FileChunkError.unreadable }
                let data = try source.readChunk(at: index)
                let envelope = try NoiseMessageEncoder.chunk(
                    localPublicKey: try localPublicKeyOrThrow(),
                    transferID: offer.transferID,
                    index: index,
                    data: data
                )
                try sendEnvelope(envelope)
                updateTransfer(recordID) { $0.state = .transferring }
                scheduleTransferTimeout(chunkAckTimeoutSeconds)
            } catch {
                let message = (error as? FileChunkError)?.localizedMessage ?? error.localizedDescription
                finishOutgoing(code: "io_failure", detail: message)
            }
        case .sendFinish:
            do {
                let envelope = try NoiseMessageEncoder.finish(
                    localPublicKey: try localPublicKeyOrThrow(),
                    transferID: offer.transferID,
                    sha256: offer.sha256
                )
                try sendEnvelope(envelope)
                updateTransfer(recordID) { $0.state = .verifying }
                scheduleTransferTimeout(finishTimeoutSeconds)
            } catch {
                finishOutgoing(code: "protocol_error", detail: error.localizedDescription)
            }
        case .succeeded:
            cancelTransferTimeout()
            activeChunkSource?.close()
            activeChunkSource = nil
            activeSender = nil
            updateTransfer(recordID) {
                $0.transferredBytes = offer.size
                $0.state = .completed(savedPath: nil)
            }
            beginNextOutgoingFile()
        case .cancelled:
            finishOutgoing(code: "cancelled", detail: nil, sendCancel: false)
        case .failed(let code):
            finishOutgoing(code: code, detail: nil, sendCancel: true)
        }
    }

    private func handleSenderTimeout() {
        guard var machine = activeSender else { return }
        let offer = machine.offer
        let effect = machine.handle(.timeout)
        activeSender = machine
        cancelTransferTimeout()
        executeSenderEffect(effect, offer: offer)
    }

    private func finishOutgoing(code: String, detail: String?, sendCancel: Bool = true) {
        cancelTransferTimeout()
        guard let machine = activeSender else { return }
        let offer = machine.offer
        activeChunkSource?.close()
        activeChunkSource = nil
        activeSender = nil
        if sendCancel, secureSession != nil {
            sendCancelMessage(transferID: offer.transferID)
        }
        let message: String
        if code == "cancelled" {
            message = L10n.shared.f("files.cancelled", detail ?? L10n.shared.t("error.cancelled"))
        } else if let errorCode = FileTransferErrorCode(rawValue: code) {
            message = L10n.shared.f("files.failed", detail ?? errorCode.userMessage)
        } else {
            message = L10n.shared.f("files.failed", detail ?? L10n.shared.t("error.unknown"))
        }
        updateTransfer(offer.transferID) { record in
            if code == "cancelled" {
                record.state = .cancelled(message)
            } else {
                record.state = .failed(message)
            }
        }
        if code != "cancelled" {
            alertMessage = message
        }
    }

    private func cancelOutgoingByPeer(message: String) {
        guard var machine = activeSender else { return }
        let offer = machine.offer
        let effect = machine.handle(.cancel)
        activeSender = machine
        cancelTransferTimeout()
        activeChunkSource?.close()
        activeChunkSource = nil
        activeSender = nil
        if effect == .cancelled {
            updateTransfer(offer.transferID) { $0.state = .cancelled(L10n.shared.f("files.cancelled", message)) }
        }
    }

    private func handleIncomingAccept(_ transferID: String) {
        guard var machine = activeSender, machine.offer.transferID == transferID else {
            handleUnexpectedTransferID(transferID)
            return
        }
        let effect = machine.handle(.accepted)
        activeSender = machine
        guard effect != .none else { return }
        cancelTransferTimeout()
        executeSenderEffect(effect, offer: machine.offer)
    }

    private func handleIncomingAck(_ transferID: String, index: UInt32) {
        guard var machine = activeSender, machine.offer.transferID == transferID else {
            handleUnexpectedTransferID(transferID)
            return
        }
        let offer = machine.offer
        let effect = machine.handle(.ack(index: index))
        activeSender = machine
        guard effect != .none else {
            // Duplicate or stale ack: ignore without changing progress or timers.
            return
        }
        cancelTransferTimeout()
        if let length = FileTransferRules.chunkLength(forFileSize: offer.size, index: index) {
            let acknowledged = min(offer.size, UInt64(index) * UInt64(FileTransferRules.chunkBytes) + UInt64(length))
            updateTransfer(transferID) { $0.transferredBytes = acknowledged }
        }
        executeSenderEffect(effect, offer: offer)
    }

    private func handleIncomingComplete(_ transferID: String, sha256: String) {
        // Legacy senders close a transfer with file.complete instead of
        // file.finish; accept it for an active incoming file, still verifying
        // SHA-256 and byte count.
        if activeSender?.offer.transferID != transferID,
           let incoming = incomingOffer, incoming.transferID == transferID {
            handleIncomingFinish(transferID, sha256: sha256, acknowledge: false)
            return
        }
        guard var machine = activeSender, machine.offer.transferID == transferID else {
            handleUnexpectedTransferID(transferID)
            return
        }
        let effect = machine.handle(.complete(sha256: sha256))
        activeSender = machine
        guard effect != .none else { return }
        cancelTransferTimeout()
        executeSenderEffect(effect, offer: machine.offer)
    }

    private func handleUnexpectedTransferID(_ transferID: String) {
        if activeSender != nil {
            finishOutgoing(code: "protocol_error", detail: L10n.shared.t("error.invalid_transfer"), sendCancel: true)
        } else if incomingOffer != nil {
            failIncoming(message: L10n.shared.t("error.invalid_transfer"), code: .invalidTransfer, sendError: true)
        }
    }

    // MARK: - Incoming files

    private func handleIncomingOffer(_ offer: IncomingFileOffer) {
        guard secureSession != nil else { return }
        if let existing = incomingOffer {
            if existing.transferID == offer.transferID {
                if let receiver = incomingReceiver, receiver.isAccepted {
                    sendAccept(transferID: offer.transferID)
                }
            } else {
                sendFileError(transferID: offer.transferID, code: .busy, message: L10n.shared.t("receive.busy"))
            }
            return
        }
        if activeSender != nil || incomingOfferPrompt != nil {
            sendFileError(transferID: offer.transferID, code: .busy, message: L10n.shared.t("receive.busy"))
            return
        }
        incomingOffer = offer
        incomingOfferPrompt = IncomingOfferPrompt(id: offer.transferID, offer: offer, senderName: peerName)
        appendTransfer(TransferRecord(
            id: offer.transferID,
            kind: .incoming,
            fileName: offer.fileName,
            peerName: peerName,
            totalBytes: offer.size,
            transferredBytes: 0,
            state: .waitingForAcceptance,
            startedAt: Date()
        ))
    }

    func acceptIncomingOffer() {
        guard let offer = incomingOffer, incomingReceiver == nil, secureSession != nil else { return }
        let receiver: QuarantineReceiver
        do {
            receiver = try QuarantineReceiver(offer: offer, destinationDirectory: receiveDirectoryURL)
        } catch {
            sendFileError(transferID: offer.transferID, code: .invalidTransfer, message: L10n.shared.t("error.invalid_offer"))
            failIncoming(message: L10n.shared.t("error.invalid_offer"), sendError: false)
            return
        }
        do {
            try receiver.accept()
        } catch let error as QuarantineReceiver.StoreError where error == .insufficientSpace {
            sendFileError(transferID: offer.transferID, code: .noSpace, message: L10n.shared.t("error.no_space"))
            failIncoming(message: L10n.shared.t("error.no_space"), sendError: false)
            return
        } catch {
            sendFileError(transferID: offer.transferID, code: .ioFailure, message: nil)
            failIncoming(message: L10n.shared.t("error.io_failure"), sendError: false)
            return
        }
        incomingReceiver = receiver
        incomingOfferPrompt = nil
        updateTransfer(offer.transferID) { $0.state = .transferring }
        sendAccept(transferID: offer.transferID)
    }

    func declineIncomingOffer() {
        guard let offer = incomingOffer else {
            incomingOfferPrompt = nil
            return
        }
        sendReject(transferID: offer.transferID)
        incomingReceiver?.discard()
        incomingReceiver = nil
        incomingOffer = nil
        incomingOfferPrompt = nil
        updateTransfer(offer.transferID) { $0.state = .cancelled(L10n.shared.t("error.declined")) }
    }

    func cancelActiveTransfer() {
        if let offer = incomingOffer {
            if incomingReceiver != nil {
                sendCancelMessage(transferID: offer.transferID)
            } else {
                sendReject(transferID: offer.transferID)
            }
            incomingReceiver?.discard()
            incomingReceiver = nil
            incomingOffer = nil
            incomingOfferPrompt = nil
            updateTransfer(offer.transferID) { $0.state = .cancelled(L10n.shared.t("error.cancelled")) }
        }
        if let machine = activeSender {
            let offer = machine.offer
            sendCancelMessage(transferID: offer.transferID)
            cancelTransferTimeout()
            activeChunkSource?.close()
            activeChunkSource = nil
            activeSender = nil
            updateTransfer(offer.transferID) { $0.state = .cancelled(L10n.shared.t("error.cancelled")) }
        }
    }

    private func handleIncomingChunk(_ transferID: String, index: UInt32, data: Data) {
        guard let offer = incomingOffer else {
            sendFileError(transferID: transferID, code: .invalidTransfer, message: nil)
            return
        }
        guard transferID == offer.transferID else {
            failIncoming(message: L10n.shared.t("error.invalid_transfer"), code: .invalidTransfer, sendError: true)
            return
        }
        guard let receiver = incomingReceiver, receiver.isAccepted else {
            sendFileError(transferID: transferID, code: .declined, message: nil)
            failIncoming(message: L10n.shared.t("error.declined"), sendError: false)
            return
        }
        do {
            let isNew = try receiver.appendChunk(index: index, data: data)
            if isNew {
                let upperBound = UInt64(index + 1) * UInt64(FileTransferRules.chunkBytes)
                let acknowledged = min(upperBound, offer.size)
                updateTransfer(offer.transferID) { $0.transferredBytes = acknowledged }
            }
            sendAck(transferID: offer.transferID, index: index)
        } catch let error as QuarantineReceiver.StoreError where error == .invalidChunk {
            failIncoming(message: L10n.shared.t("error.invalid_chunk"), code: .invalidChunk, sendError: true)
        } catch let error as QuarantineReceiver.StoreError where error == .ioFailure {
            failIncoming(message: L10n.shared.t("error.io_failure"), code: .ioFailure, sendError: true)
        } catch {
            failIncoming(message: L10n.shared.t("error.invalid_chunk"), code: .invalidChunk, sendError: true)
        }
    }

    private func handleIncomingFinish(_ transferID: String, sha256: String, acknowledge: Bool) {
        guard let offer = incomingOffer, let receiver = incomingReceiver else {
            if acknowledge, let completed = recentCompletedTransfers[transferID], completed == sha256 {
                sendComplete(transferID: transferID, sha256: sha256)
            } else if acknowledge {
                sendFileError(transferID: transferID, code: .invalidTransfer, message: nil)
            }
            return
        }
        guard transferID == offer.transferID else {
            failIncoming(message: L10n.shared.t("error.invalid_transfer"), code: .invalidTransfer, sendError: true)
            return
        }
        guard sha256 == offer.sha256 else {
            failIncoming(message: L10n.shared.t("error.hash_mismatch"), code: .hashMismatch, sendError: true)
            return
        }
        guard receiver.isAccepted else {
            failIncoming(message: L10n.shared.t("error.protocol_error"), code: .protocolError, sendError: true)
            return
        }
        updateTransfer(transferID) { $0.state = .verifying }
        do {
            let url = try receiver.finish()
            incomingReceiver = nil
            incomingOffer = nil
            incomingOfferPrompt = nil
            rememberCompleted(transferID: transferID, sha256: offer.sha256)
            if acknowledge {
                sendComplete(transferID: offer.transferID, sha256: offer.sha256)
            }
            updateTransfer(transferID) {
                $0.transferredBytes = offer.size
                $0.state = .completed(savedPath: url.path)
            }
            receivedFiles.insert(
                ReceivedFile(id: UUID(), name: url.lastPathComponent, url: url, size: offer.size, date: Date()),
                at: 0
            )
            if receivedFiles.count > 50 {
                receivedFiles.removeLast(receivedFiles.count - 50)
            }
        } catch let error as QuarantineReceiver.StoreError where error == .invalidChunk {
            failIncoming(message: L10n.shared.t("error.hash_mismatch"), code: .hashMismatch, sendError: true)
        } catch {
            failIncoming(message: L10n.shared.t("error.io_failure"), code: .ioFailure, sendError: true)
        }
    }

    private func rememberCompleted(transferID: String, sha256: String) {
        recentCompletedTransfers[transferID] = sha256
        recentCompletedOrder.append(transferID)
        while recentCompletedOrder.count > 8 {
            let oldest = recentCompletedOrder.removeFirst()
            recentCompletedTransfers.removeValue(forKey: oldest)
        }
    }

    private func handleIncomingCancel(_ transferID: String, declined: Bool) {
        if let machine = activeSender, machine.offer.transferID == transferID {
            cancelOutgoingByPeer(message: declined ? L10n.shared.t("error.declined") : L10n.shared.t("error.cancelled"))
            return
        }
        if let offer = incomingOffer, offer.transferID == transferID {
            incomingReceiver?.discard()
            incomingReceiver = nil
            incomingOffer = nil
            incomingOfferPrompt = nil
            let message = declined ? L10n.shared.t("error.declined") : L10n.shared.t("error.cancelled")
            updateTransfer(offer.transferID) { $0.state = .cancelled(message) }
        }
    }

    private func handleIncomingError(_ transferID: String, code: FileTransferErrorCode, message: String?) {
        let text: String
        if let message, !message.isEmpty {
            text = "\(code.userMessage) (\(message))"
        } else {
            text = code.userMessage
        }
        if var machine = activeSender, machine.offer.transferID == transferID {
            let offer = machine.offer
            let effect = machine.handle(.peerError(code: code.rawValue))
            activeSender = machine
            switch effect {
            case .failed(_):
                cancelTransferTimeout()
                activeChunkSource?.close()
                activeChunkSource = nil
                activeSender = nil
                updateTransfer(offer.transferID) { $0.state = .failed(text) }
                alertMessage = text
            case .none:
                break
            default:
                cancelTransferTimeout()
                executeSenderEffect(effect, offer: offer)
            }
            return
        }
        if let offer = incomingOffer, offer.transferID == transferID {
            failIncoming(message: text, sendError: false)
            return
        }
        if activeSender == nil && incomingOffer == nil && (code == .busy || code == .unsupported) {
            alertMessage = text
        }
    }

    private func failIncoming(message: String, code: FileTransferErrorCode? = nil, sendError: Bool) {
        let offer = incomingOffer
        incomingReceiver?.discard()
        incomingReceiver = nil
        incomingOffer = nil
        incomingOfferPrompt = nil
        if let transferID = offer?.transferID {
            if sendError, let code, secureSession != nil {
                sendFileError(transferID: transferID, code: code, message: message)
            }
            updateTransfer(transferID) { $0.state = .failed(message) }
        }
        if sendError || code == nil {
            alertMessage = message
        }
    }

    // MARK: - Envelope dispatch

    private func handleAuthenticatedEnvelope(_ data: Data) {
        guard let type = envelopeType(data) else { return }
        switch type {
        case "file.offer", "file.start", "file.accept", "file.reject", "file.chunk",
             "file.ack", "file.finish", "file.complete", "file.cancel", "file.error":
            guard let wire = FileTransferWireParser.parse(envelopeData: data) else {
                closeConnection(reason: L10n.shared.t("session.invalidMessage"))
                return
            }
            handleFileWire(wire)
        default:
            // Other validated envelope types (hello, text, receipts, clipboard)
            // are not used by the macOS file client and are ignored safely.
            break
        }
    }

    private func envelopeType(_ data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return object["type"] as? String
    }

    private func handleFileWire(_ wire: FileTransferWire) {
        switch wire {
        case .offer(let offer):
            handleIncomingOffer(offer)
        case .accept(let transferID):
            handleIncomingAccept(transferID)
        case .reject(let transferID):
            handleIncomingCancel(transferID, declined: true)
        case .cancel(let transferID):
            handleIncomingCancel(transferID, declined: false)
        case .chunk(let transferID, let index, let data):
            handleIncomingChunk(transferID, index: index, data: data)
        case .ack(let transferID, let index):
            handleIncomingAck(transferID, index: index)
        case .finish(let transferID, let sha256):
            handleIncomingFinish(transferID, sha256: sha256, acknowledge: true)
        case .complete(let transferID, let sha256):
            handleIncomingComplete(transferID, sha256: sha256)
        case .error(let transferID, let code, let message):
            handleIncomingError(transferID, code: code, message: message)
        }
    }

    // MARK: - Envelope send helpers

    private func sendAccept(transferID: String) {
        guard secureSession != nil else { return }
        do {
            let envelope = try NoiseMessageEncoder.accept(localPublicKey: try localPublicKeyOrThrow(), transferID: transferID)
            try sendEnvelope(envelope)
        } catch {
            failIncoming(message: L10n.shared.t("error.protocol_error"), sendError: false)
        }
    }

    private func sendAck(transferID: String, index: UInt32) {
        guard secureSession != nil else { return }
        do {
            let envelope = try NoiseMessageEncoder.ack(localPublicKey: try localPublicKeyOrThrow(), transferID: transferID, index: index)
            try sendEnvelope(envelope)
        } catch {
            failIncoming(message: L10n.shared.t("error.protocol_error"), sendError: false)
        }
    }

    private func sendComplete(transferID: String, sha256: String) {
        guard secureSession != nil else { return }
        do {
            let envelope = try NoiseMessageEncoder.complete(localPublicKey: try localPublicKeyOrThrow(), transferID: transferID, sha256: sha256)
            try sendEnvelope(envelope)
        } catch {
            // The sender retries; the file is already verified and saved.
        }
    }

    private func sendReject(transferID: String) {
        guard secureSession != nil else { return }
        do {
            let envelope = try NoiseMessageEncoder.reject(localPublicKey: try localPublicKeyOrThrow(), transferID: transferID)
            try sendEnvelope(envelope)
        } catch {
            // Best effort; local cleanup still happens.
        }
    }

    private func sendCancelMessage(transferID: String) {
        guard secureSession != nil else { return }
        do {
            let envelope = try NoiseMessageEncoder.cancel(localPublicKey: try localPublicKeyOrThrow(), transferID: transferID)
            try sendEnvelope(envelope)
        } catch {
            // Best effort; local cleanup still happens.
        }
    }

    private func sendFileError(transferID: String, code: FileTransferErrorCode, message: String?) {
        guard secureSession != nil else { return }
        do {
            let envelope = try NoiseMessageEncoder.error(
                localPublicKey: try localPublicKeyOrThrow(),
                transferID: transferID,
                code: code,
                message: message
            )
            try sendEnvelope(envelope)
        } catch {
            // Best effort; the peer also sees the timeout or disconnect.
        }
    }

    // MARK: - Transfer records

    private func appendTransfer(_ record: TransferRecord) {
        var list = transfers
        list.insert(record, at: 0)
        if list.count > 60 {
            list.removeLast(list.count - 60)
        }
        transfers = list
    }

    private func updateTransfer(_ id: String, _ update: (inout TransferRecord) -> Void) {
        guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
        var list = transfers
        update(&list[index])
        transfers = list
    }

    /// Terminates any active outgoing or incoming transfer after a disconnect
    /// or rejected pairing, deletes quarantine data and updates the records.
    private func failActiveTransfers(reason: String) {
        cancelTransferTimeout()
        if let machine = activeSender {
            let offer = machine.offer
            activeChunkSource?.close()
            activeChunkSource = nil
            activeSender = nil
            updateTransfer(offer.transferID) { $0.state = .failed(reason) }
        }
        if let offer = incomingOffer {
            incomingReceiver?.discard()
            incomingReceiver = nil
            incomingOffer = nil
            incomingOfferPrompt = nil
            updateTransfer(offer.transferID) { record in
                if record.isActive { record.state = .failed(reason) }
            }
        }
    }

    private func scheduleTransferTimeout(_ seconds: TimeInterval) {
        cancelTransferTimeout()
        let work = DispatchWorkItem { [weak self] in
            self?.handleSenderTimeout()
        }
        transferTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func cancelTransferTimeout() {
        transferTimeout?.cancel()
        transferTimeout = nil
    }
}
