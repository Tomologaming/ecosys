import Foundation
import Combine

/// Foreground-only transfer owner for the Share Extension ("small transfer
/// view"). It never uses an App Group: the imported files live in the
/// extension's own temporary session directory and are sent directly from
/// here over the authenticated Noise session.
///
/// Security is identical to the main app: same Rust core, Noise XX, SAS for
/// unknown/expired devices, explicit share button after authentication,
/// authenticated `file.offer`/`ack`/`finish`/`complete`, BLE fragmentation,
/// bounded timeouts and SHA-256 verification on the receiver.
@MainActor
final class ShareSheetTransferModel: ObservableObject {
    enum Phase: Equatable {
        case scanning
        case connecting(String)
        case awaitingSAS(code: String, deviceName: String)
        case ready(String)
        case transferring
        case completed
        case failed(String)
        case cancelled
    }

    struct ItemProgress: Identifiable, Equatable {
        enum State: Equatable {
            case pending
            case active
            case completed
            case failed
        }

        let id: String
        let fileName: String
        let byteCount: Int64
        var state: State
    }

    let bluetooth: BluetoothManager
    let job: ClaimedShareJob
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?

    @Published private(set) var phase: Phase = .scanning
    @Published private(set) var itemProgress: [ItemProgress] = []
    @Published private(set) var transferredBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var peerName: String?
    @Published private(set) var detailText: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var canRetry = false
    /// Explicit send path chosen by the user. Nil until Bluetooth or Netzwerk
    /// is chosen; there is no automatic decision or fallback.
    @Published private(set) var selectedRoute: EcosysSearchRoute?

    private var cancellables = Set<AnyCancellable>()
    private var hasStarted = false
    private var isTornDown = false
    private var completedItemIDs: Set<String> = []
    private var currentItemIndex: Int?
    private var currentChunkSource: IOSFileChunkSource?
    private var outgoingMachine: IOSFileSenderStateMachine?
    private var outgoingOffer: IOSIncomingFileOffer?
    private var currentChunkAcknowledgedBytes: Int64 = 0
    private var senderTimeoutTask: Task<Void, Never>?
    private var connectionTimeoutTask: Task<Void, Never>?

    private let offerTimeoutSeconds: TimeInterval = 30
    private let chunkAckTimeoutSeconds: TimeInterval = 60
    private let finishTimeoutSeconds: TimeInterval = 30
    private let connectionTimeoutSeconds: TimeInterval = 150

    init(job: ClaimedShareJob, bluetooth: BluetoothManager) {
        self.job = job
        self.bluetooth = bluetooth
        self.totalBytes = job.manifest.totalBytes
        self.itemProgress = job.manifest.items.map {
            ItemProgress(id: $0.id, fileName: $0.fileName, byteCount: $0.byteCount, state: .pending)
        }
        bindBluetooth()
        bluetooth.onFileTransferMessage = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.handleFileMessage(message)
            }
        }
    }

    // MARK: - Computed view helpers

    var manifest: ShareHandoffManifest { job.manifest }

    var overallProgress: Double {
        guard totalBytes > 0 else {
            return phase == .completed ? 1.0 : 0.0
        }
        return min(max(Double(transferredBytes) / Double(totalBytes), 0.0), 1.0)
    }

    var percent: Int {
        Int((overallProgress * 100.0).rounded(.down))
    }

    var currentFileName: String {
        if let index = currentItemIndex, manifest.items.indices.contains(index) {
            return manifest.items[index].fileName
        }
        if let next = manifest.items.first(where: { !completedItemIDs.contains($0.id) }) {
            return next.fileName
        }
        return manifest.items.last?.fileName ?? ""
    }

    private var isActiveTransferPhase: Bool {
        switch phase {
        case .connecting, .awaitingSAS, .ready, .transferring:
            return true
        default:
            return false
        }
    }

    private var canSendFileData: Bool {
        guard let selectedRoute, bluetooth.activeTransportRoute == selectedRoute else { return false }
        return IOSFileTransferAuthorization.canExchangeFileData(
            canSend: bluetooth.canSend,
            isNoiseAuthenticated: bluetooth.isNoiseAuthenticated,
            areApplicationFramesReady: bluetooth.areApplicationFramesReady,
            hasAuthenticatedSession: bluetooth.authenticatedSessionID != nil
        )
    }

    // MARK: - Lifecycle

    func start() {
        guard !hasStarted, !isTornDown else { return }
        hasStarted = true
        beginScanning()
    }

    /// Releases Bluetooth and callbacks. The caller removes the session files.
    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        cancelSenderTimeout()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        bluetooth.onFileTransferMessage = nil
        bluetooth.stopScan()
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
    }

    func requestDone() {
        onDone?()
    }

    func requestCancel() {
        onCancel?()
    }

    // MARK: - Bluetooth binding

    private func bindBluetooth() {
        bluetooth.pairingCodePublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] code in
                Task { @MainActor [weak self] in self?.handlePairingCode(code) }
            }
            .store(in: &cancellables)

        bluetooth.authenticatedSessionPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] sessionID in
                Task { @MainActor [weak self] in self?.handleAuthenticatedSession(sessionID) }
            }
            .store(in: &cancellables)

        bluetooth.transportConnectionPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.handleTransportConnected(self.bluetooth.isTransportConnected)
                }
            }
            .store(in: &cancellables)

        bluetooth.securityErrorPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] message in
                Task { @MainActor [weak self] in self?.handleSecurityError(message) }
            }
            .store(in: &cancellables)

        bluetooth.readyPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] ready in
                Task { @MainActor [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if !ready {
                        // The network path does not depend on Bluetooth.
                        if self.selectedRoute == .network || self.bluetooth.isLANTransportActive { return }
                        if self.isActiveTransferPhase {
                            self.failOutgoing("Bluetooth ist ausgeschaltet oder nicht verfügbar.", sendCancel: false)
                        }
                        return
                    }
                    if self.phase == .scanning, self.selectedRoute == .bluetooth {
                        self.bluetooth.scanForTransfer(.bluetooth)
                        self.detailText = "Suche per Bluetooth nach einem Ecosys-Gerät…"
                    }
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Scanning and device selection

    private func beginScanning() {
        guard !isTornDown else { return }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        senderTimeoutTask?.cancel()
        senderTimeoutTask = nil
        phase = .scanning
        errorMessage = nil
        canRetry = false
        if let route = selectedRoute {
            detailText = route == .bluetooth
                ? "Suche per Bluetooth nach einem Ecosys-Gerät…"
                : "Suche im selben Netzwerk nach einem Ecosys-Gerät…"
            bluetooth.scanForTransfer(route)
        } else {
            detailText = "Wähle zuerst den Weg: Bluetooth oder Netzwerk."
        }
    }

    /// Explicit user choice of the send path. Starts only the discovery for
    /// that path and never falls back to the other transport.
    func chooseRoute(_ route: EcosysSearchRoute) {
        guard phase == .scanning, !isTornDown else { return }
        if selectedRoute != route {
            resetConnectionState()
        } else {
            bluetooth.stopScan()
        }
        selectedRoute = route
        phase = .scanning
        errorMessage = nil
        canRetry = false
        peerName = nil
        buildItemProgress()
        transferredBytes = completedBytesExcludingCurrent()
        totalBytes = manifest.totalBytes
        beginScanning()
    }

    func rescan() {
        guard phase == .scanning, !isTornDown, let route = selectedRoute else { return }
        detailText = route == .bluetooth
            ? "Suche per Bluetooth nach einem Ecosys-Gerät…"
            : "Suche im selben Netzwerk nach einem Ecosys-Gerät…"
        bluetooth.scanForTransfer(route)
    }

    func selectDevice(_ device: EcosysDevice) {
        guard phase == .scanning, !isTornDown else { return }
        // Only devices found over the explicitly chosen route are selectable.
        guard let selectedRoute, device.route == selectedRoute else { return }
        bluetooth.stopScan()
        let name = sanitizedPeerName(device.name)
        peerName = name
        phase = .connecting(name)
        errorMessage = nil
        canRetry = false
        detailText = "Verbinde mit \(name). Noise-XX-Handshake läuft…"
        scheduleConnectionTimeout()
        bluetooth.connect(to: device)
        if bluetooth.status.contains("Zu viele Pairing") {
            failOutgoing(bluetooth.status, sendCancel: false)
        }
    }

    func changeDevice() {
        guard case .ready = phase, !isTornDown else { return }
        phase = .scanning
        resetConnectionState()
        peerName = nil
        selectedRoute = nil
        buildItemProgress()
        beginScanning()
    }

    // MARK: - SAS handling

    private func handlePairingCode(_ code: String?) {
        guard let code, !isTornDown, outgoingMachine == nil else { return }
        guard case .connecting = phase else { return }
        let deviceName = sanitizedPeerName(peerName ?? bluetooth.connectedName ?? "Ecosys-Gerät")
        phase = .awaitingSAS(code: code, deviceName: deviceName)
        errorMessage = nil
        canRetry = false
        detailText = "Vergleiche den Code auf beiden Geräten. Bestätige nur, wenn beide Geräte exakt denselben Code anzeigen."
    }

    func confirmSAS() {
        guard case .awaitingSAS = phase else { return }
        let deviceName = sanitizedPeerName(peerName ?? bluetooth.connectedName ?? "Ecosys-Gerät")
        bluetooth.confirmPairing()
        phase = .connecting(deviceName)
        detailText = "Eigene Bestätigung gesendet. Warte auf die verschlüsselte Gegenbestätigung…"
    }

    func rejectSAS() {
        guard case .awaitingSAS = phase else { return }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        bluetooth.rejectPairing()
        failOutgoing("SAS-Verifizierung abgelehnt. Es wurde keine Datei übertragen.", sendCancel: false)
    }

    private func handleAuthenticatedSession(_ sessionID: UUID?) {
        guard let sessionID, !isTornDown, outgoingMachine == nil else { return }
        guard case .connecting = phase else { return }
        guard let selectedRoute, bluetooth.activeTransportRoute == selectedRoute else { return }
        guard IOSFileTransferAuthorization.canExchangeFileData(
            canSend: bluetooth.canSend,
            isNoiseAuthenticated: bluetooth.isNoiseAuthenticated,
            areApplicationFramesReady: bluetooth.areApplicationFramesReady,
            hasAuthenticatedSession: bluetooth.authenticatedSessionID == sessionID
        ) else {
            return
        }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        let name = sanitizedPeerName(bluetooth.connectedName ?? peerName ?? "Ecosys-Gerät")
        peerName = name
        phase = .ready(name)
        errorMessage = nil
        canRetry = false
        detailText = "Sichere Verbindung über \(bluetooth.activeTransportName) hergestellt. Tippe auf „Jetzt teilen“, um zu starten."
        bluetooth.stopScan()
    }

    // MARK: - Connection lifecycle

    private func scheduleConnectionTimeout() {
        connectionTimeoutTask?.cancel()
        let nanoseconds = UInt64(connectionTimeoutSeconds * 1_000_000_000)
        connectionTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.handleConnectionTimeout()
        }
    }

    private func handleConnectionTimeout() {
        guard isActiveTransferPhase, !isTornDown else { return }
        failOutgoing("Verbindung oder Bestätigung hat das Zeitlimit überschritten.", sendCancel: false)
    }

    private func handleSecurityError(_ message: String?) {
        guard let message, !message.isEmpty, !isTornDown, isActiveTransferPhase else { return }
        failOutgoing(message, sendCancel: false)
    }

    private func handleTransportConnected(_ connected: Bool) {
        guard !connected, !isTornDown, isActiveTransferPhase else { return }
        failOutgoing("Verbindung wurde unterbrochen.", sendCancel: false)
    }

    private func resetConnectionState() {
        cancelSenderTimeout()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        errorMessage = nil
        canRetry = false
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        bluetooth.stopScan()
    }

    // MARK: - User actions

    /// Starts the transfer only after the user explicitly taps „Jetzt teilen“.
    func share() {
        guard case .ready = phase, outgoingMachine == nil else { return }
        guard canSendFileData else {
            failOutgoing("Sichere Sitzung ist nicht bereit; es wurde keine Datei gesendet.", sendCancel: false)
            return
        }
        errorMessage = nil
        canRetry = false
        phase = .transferring
        beginSendingNextFile()
    }

    func cancelTransfer() {
        guard isActiveTransferPhase else { return }
        if let transferID = outgoingOffer?.transferID, canSendFileData {
            sendFileCancel(transferID: transferID)
        }
        phase = .cancelled
        resetConnectionState()
        canRetry = true
        detailText = "Transfer abgebrochen. Es wurde keine Datei als erfolgreich übertragen markiert."
    }

    func retry() {
        switch phase {
        case .failed, .cancelled:
            break
        default:
            return
        }
        guard !isTornDown else { return }
        phase = .scanning
        resetConnectionState()
        peerName = nil
        selectedRoute = nil
        buildItemProgress()
        transferredBytes = completedBytesExcludingCurrent()
        totalBytes = manifest.totalBytes
        // Every retry starts with an explicit route choice again.
        beginScanning()
    }

    // MARK: - Outgoing transfer

    private func beginSendingNextFile() {
        guard canSendFileData else {
            failOutgoing("Sichere Sitzung ist nicht bereit; es wurde keine Datei gesendet.", sendCancel: false)
            return
        }
        guard outgoingMachine == nil else { return }
        guard let nextIndex = nextPendingItemIndex() else {
            completeJob()
            return
        }
        phase = .transferring
        startFile(at: nextIndex)
    }

    private func nextPendingItemIndex() -> Int? {
        manifest.items.enumerated().first(where: { !completedItemIDs.contains($0.element.id) })?.offset
    }

    private func startFile(at index: Int) {
        guard manifest.items.indices.contains(index), job.itemURLs.indices.contains(index) else {
            failOutgoing("Die ausgewählten Dateien sind nicht mehr verfügbar.", sendCancel: false)
            return
        }
        cancelSenderTimeout()
        let item = manifest.items[index]
        do {
            let source = try IOSFileChunkSource(url: job.itemURLs[index])
            guard source.size == UInt64(item.byteCount) else {
                throw ShareHandoffError.sizeMismatch
            }
            guard source.sha256 == item.sha256 else {
                throw ShareHandoffError.hashMismatch
            }
            currentChunkSource?.close()
            currentChunkSource = source
            currentItemIndex = index
            currentChunkAcknowledgedBytes = 0
            completedItemIDs.remove(item.id)
            markItem(index, .active)
            buildItemProgress(preservingActiveIndex: index)
            transferredBytes = completedBytesExcludingCurrent()
            totalBytes = manifest.totalBytes
            let offer = IOSIncomingFileOffer(
                transferID: IOSFileTransferRules.randomTransferID(),
                fileName: item.fileName,
                size: source.size,
                chunks: source.chunks,
                sha256: source.sha256
            )
            var machine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 3)
            let effect = machine.handle(.start)
            outgoingMachine = machine
            outgoingOffer = offer
            errorMessage = nil
            canRetry = false
            detailText = "Biete \(item.fileName) an (\(formatBytes(Int64(source.size)))). Warte auf Annahme durch den Empfänger…"
            try executeSenderEffect(effect)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failOutgoing("Datei konnte nicht vorbereitet werden: \(message)", sendCancel: true)
        }
    }

    private func executeSenderEffect(_ effect: IOSFileSenderEffect) throws {
        guard let offer = outgoingOffer, let machine = outgoingMachine else {
            if case .succeeded = effect {
                completeJob()
            }
            return
        }
        switch effect {
        case .none:
            return

        case .sendOffer:
            guard canSendFileData else { throw IOSNoiseError.missingHandle }
            var privateKey = try localPrivateKey()
            defer { privateKey.resetBytes(in: 0..<privateKey.count) }
            let envelope = try IOSFileMessageEncoder.offer(
                localPublicKey: try localPublicKey(),
                localPrivateKey: privateKey,
                offer: offer
            )
            try bluetooth.sendAuthenticatedEnvelope(envelope)
            scheduleSenderTimeout(seconds: offerTimeoutSeconds)
            detailText = "Biete \(offer.fileName) an. Warte auf Annahme…"

        case .sendChunk(let index):
            guard canSendFileData else { throw IOSNoiseError.missingHandle }
            guard let source = currentChunkSource, index < offer.chunks else {
                throw IOSFileChunkError.invalidIndex
            }
            let data = try source.readChunk(at: index)
            let envelope = try IOSFileMessageEncoder.chunk(
                localPublicKey: try localPublicKey(),
                transferID: offer.transferID,
                index: index,
                data: data
            )
            try bluetooth.sendAuthenticatedEnvelope(envelope)
            scheduleSenderTimeout(seconds: chunkAckTimeoutSeconds)
            let totalChunks = max(1, Int(offer.chunks))
            detailText = "Übertrage \(offer.fileName) · Block \(Int(index) + 1) von \(totalChunks)"

        case .sendFinish:
            guard canSendFileData else { throw IOSNoiseError.missingHandle }
            let envelope = try IOSFileMessageEncoder.finish(
                localPublicKey: try localPublicKey(),
                transferID: offer.transferID,
                sha256: offer.sha256
            )
            try bluetooth.sendAuthenticatedEnvelope(envelope)
            scheduleSenderTimeout(seconds: finishTimeoutSeconds)
            detailText = "Alle Datenblöcke bestätigt. Warte auf SHA-256-Abschlussprüfung des Empfängers…"

        case .succeeded:
            handleCurrentFileSucceeded()
            return

        case .cancelled:
            failOutgoing("Übertragung abgebrochen.", sendCancel: true)
            return

        case .failed(let code):
            failOutgoing(senderFailureMessage(code), sendCancel: true)
            return
        }
        outgoingMachine = machine
    }

    private func handleCurrentFileSucceeded() {
        cancelSenderTimeout()
        let index = currentItemIndex
        guard let index, manifest.items.indices.contains(index) else {
            completeJob()
            return
        }
        let item = manifest.items[index]
        completedItemIDs.insert(item.id)
        markItem(index, .completed)
        currentChunkSource?.close()
        currentChunkSource = nil
        currentChunkAcknowledgedBytes = 0
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        transferredBytes = completedBytesExcludingCurrent()
        detailText = "\(item.fileName) wurde vom Empfänger bestätigt."
        if nextPendingItemIndex() != nil {
            beginSendingNextFile()
        } else {
            completeJob()
        }
    }

    private func completeJob() {
        cancelSenderTimeout()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        completedItemIDs = Set(manifest.items.map { $0.id })
        buildItemProgress()
        transferredBytes = manifest.totalBytes
        totalBytes = manifest.totalBytes
        phase = .completed
        errorMessage = nil
        canRetry = false
        detailText = "Alle Dateien wurden sicher übertragen und vom Empfänger per authentifizierter Abschlussbestätigung bestätigt."
        bluetooth.stopScan()
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
    }

    private func failOutgoing(_ message: String, sendCancel: Bool) {
        cancelSenderTimeout()
        if sendCancel, let transferID = outgoingOffer?.transferID, canSendFileData {
            sendFileCancel(transferID: transferID)
        }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        if let activeIndex = itemProgress.firstIndex(where: { $0.state == .active }) {
            itemProgress[activeIndex].state = .failed
        }
        errorMessage = message
        phase = .failed(message)
        canRetry = true
        detailText = "Es wurde keine Datei als erfolgreich übertragen markiert."
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        bluetooth.stopScan()
    }

    private func cancelOutgoingByPeer(_ message: String) {
        cancelSenderTimeout()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        errorMessage = message
        phase = .cancelled
        canRetry = true
        detailText = "Die Übertragung wurde vom anderen Gerät abgebrochen. Es wurde keine Datei als erfolgreich markiert."
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        bluetooth.stopScan()
    }

    // MARK: - Incoming sender-side messages

    private func handleIncomingAccept(_ transferID: String) {
        guard let offer = outgoingOffer, offer.transferID == transferID, var machine = outgoingMachine else {
            handleUnexpectedTransferID()
            return
        }
        let effect = machine.handle(.accepted)
        guard effect != .none else { return }
        cancelSenderTimeout()
        outgoingMachine = machine
        detailText = "Annahme empfangen. Übertragung startet…"
        do {
            try executeSenderEffect(effect)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failOutgoing("Übertragung konnte nicht gestartet werden: \(message)", sendCancel: true)
        }
    }

    private func handleIncomingAck(_ transferID: String, index: UInt32) {
        guard let offer = outgoingOffer, offer.transferID == transferID, var machine = outgoingMachine else {
            handleUnexpectedTransferID()
            return
        }
        let effect = machine.handle(.ack(index: index))
        if case .failed = effect {
            outgoingMachine = machine
            do {
                try executeSenderEffect(effect)
            } catch {
                failOutgoing(senderFailureMessage("protocol_error"), sendCancel: true)
            }
            return
        }
        guard effect != .none else {
            // Duplicate/stale ack: ignore without advancing bytes or
            // cancelling the active timeout for the current chunk.
            return
        }
        cancelSenderTimeout()
        outgoingMachine = machine
        if let length = IOSFileTransferRules.chunkLength(forFileSize: offer.size, index: index) {
            currentChunkAcknowledgedBytes += Int64(length)
        }
        transferredBytes = min(totalBytes, completedBytesExcludingCurrent() + currentChunkAcknowledgedBytes)
        detailText = "Block \(Int(index) + 1) von \(max(1, Int(offer.chunks))) bestätigt"
        do {
            try executeSenderEffect(effect)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failOutgoing("Nächster Block konnte nicht gesendet werden: \(message)", sendCancel: true)
        }
    }

    private func handleIncomingComplete(_ transferID: String, sha256: String) {
        guard let offer = outgoingOffer, offer.transferID == transferID, var machine = outgoingMachine else {
            handleUnexpectedTransferID()
            return
        }
        let effect = machine.handle(.complete(sha256: sha256))
        guard effect != .none else { return }
        cancelSenderTimeout()
        outgoingMachine = machine
        do {
            try executeSenderEffect(effect)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failOutgoing(message, sendCancel: false)
        }
    }

    private func handleIncomingCancel(_ transferID: String) {
        guard let offer = outgoingOffer, offer.transferID == transferID else { return }
        cancelOutgoingByPeer("Das andere Gerät hat die Übertragung abgebrochen.")
    }

    private func handleIncomingError(_ transferID: String, code: IOSFileTransferErrorCode, message: String?) {
        let text = message?.isEmpty == false ? "\(code.userMessage) (\(message!))" : code.userMessage
        guard let offer = outgoingOffer, offer.transferID == transferID else {
            detailText = text
            return
        }
        if code == .cancelled || code == .declined {
            cancelOutgoingByPeer(text)
        } else {
            failOutgoing(text, sendCancel: false)
        }
    }

    private func handleUnexpectedTransferID() {
        guard outgoingMachine != nil else { return }
        failOutgoing("Ungültige Transfer-ID empfangen. Die Übertragung wurde sicher abgebrochen.", sendCancel: true)
    }

    private func handleFileMessage(_ message: IOSFileTransferWire) {
        guard !isTornDown else { return }
        switch message {
        case .offer:
            return
        case .accept(let transferID):
            handleIncomingAccept(transferID)
        case .reject(let transferID), .cancel(let transferID):
            handleIncomingCancel(transferID)
        case .chunk, .finish:
            return
        case .ack(let transferID, let index):
            handleIncomingAck(transferID, index: index)
        case .complete(let transferID, let sha256):
            handleIncomingComplete(transferID, sha256: sha256)
        case .error(let transferID, let code, let message):
            handleIncomingError(transferID, code: code, message: message)
        }
    }

    // MARK: - Timeouts

    private func scheduleSenderTimeout(seconds: TimeInterval) {
        cancelSenderTimeout()
        let nanoseconds = UInt64(seconds * 1_000_000_000)
        senderTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.senderTimedOut()
        }
    }

    private func cancelSenderTimeout() {
        senderTimeoutTask?.cancel()
        senderTimeoutTask = nil
    }

    private func senderTimedOut() {
        guard var machine = outgoingMachine else { return }
        let effect = machine.handle(.timeout)
        outgoingMachine = machine
        switch effect {
        case .none:
            return
        case .sendOffer, .sendChunk, .sendFinish:
            detailText = "Keine Bestätigung empfangen. Begrenzter Wiederholungsversuch…"
            do {
                try executeSenderEffect(effect)
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                failOutgoing("Wiederholung fehlgeschlagen: \(message)", sendCancel: true)
            }
        case .failed:
            do {
                try executeSenderEffect(effect)
            } catch {
                failOutgoing(senderFailureMessage("timeout"), sendCancel: true)
            }
        default:
            break
        }
    }

    // MARK: - Envelope helpers

    private func localPublicKey() throws -> Data {
        try IOSNoiseIdentityStore().loadOrCreateIdentity().publicKey
    }

    private func localPrivateKey() throws -> Data {
        try IOSNoiseIdentityStore().withPrivateKey { Data($0) }
    }

    private func sendFileCancel(transferID: String) {
        guard canSendFileData else { return }
        do {
            let envelope = try IOSFileMessageEncoder.cancel(localPublicKey: try localPublicKey(), transferID: transferID)
            try bluetooth.sendAuthenticatedEnvelope(envelope)
        } catch {
            // Best effort; local cleanup still happens.
        }
    }

    private func senderFailureMessage(_ code: String) -> String {
        switch code {
        case "timeout":
            return "Zeitüberschreitung: Das andere Gerät hat nicht rechtzeitig bestätigt."
        case "hash_mismatch":
            return "Die SHA-256-Prüfsumme stimmt nicht überein."
        case "protocol_error":
            return "Die Gegenstelle hat gegen das Übertragungsprotokoll verstoßen."
        case "connection_lost":
            return "Die Verbindung wurde getrennt."
        case "invalid_offer":
            return "Das Dateiangebot ist ungültig."
        default:
            return IOSFileTransferErrorCode(rawValue: code)?.userMessage ?? "Transferfehler: \(code)"
        }
    }

    // MARK: - Progress helpers

    private func buildItemProgress(preservingActiveIndex: Int? = nil) {
        itemProgress = manifest.items.enumerated().map { index, item in
            let state: ItemProgress.State
            if completedItemIDs.contains(item.id) {
                state = .completed
            } else if let active = preservingActiveIndex, active == index {
                state = .active
            } else if let active = currentItemIndex, active == index, outgoingMachine != nil {
                state = .active
            } else {
                state = .pending
            }
            return ItemProgress(id: item.id, fileName: item.fileName, byteCount: item.byteCount, state: state)
        }
    }

    private func markItem(_ index: Int, _ state: ItemProgress.State) {
        guard itemProgress.indices.contains(index) else { return }
        itemProgress[index].state = state
    }

    private func completedBytesExcludingCurrent() -> Int64 {
        var sum: Int64 = 0
        for (index, item) in manifest.items.enumerated() where completedItemIDs.contains(item.id) {
            if currentItemIndex == index && outgoingMachine != nil { continue }
            sum += item.byteCount
        }
        return sum
    }

    private func sanitizedPeerName(_ raw: String, fallback: String = "Ecosys-Gerät") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        for character in trimmed {
            let piece = String(character)
            if result.utf8.count + piece.utf8.count > 128 { break }
            result.append(character)
        }
        return result.isEmpty ? fallback : result
    }

    private func formatBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: max(0, bytes))
    }
}
