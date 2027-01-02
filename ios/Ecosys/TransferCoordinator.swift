import Foundation
import Combine
import SwiftUI

enum TransferUIState: Equatable {
    case idle
    case claimed
    case scanning
    case deviceSelected(String)
    case connecting(String)
    case awaitingSAS(code: String, deviceName: String)
    case authenticated(String)
    case transferring
    case completed
    case failed(String)
    case cancelled
}

struct TransferItemProgress: Identifiable, Equatable {
    enum ItemState: Equatable {
        case pending
        case active
        case completed
        case failed
    }

    let id: String
    let fileName: String
    let byteCount: Int64
    var state: ItemState
}

enum IncomingTransferState: Equatable {
    case idle
    case offer(IOSIncomingFileOffer, senderName: String)
    case receiving(IOSIncomingFileOffer, receivedBytes: Int64)
    case saved(fileName: String, url: URL)
    case failed(String)
    case cancelled
}

private enum InAppStageResult: Sendable {
    case success(ClaimedShareJob)
    case failure(String)
}

/// Main-app owner of the secure iOS-to-iOS file transfer flow.
///
/// Outgoing jobs come from files picked inside the app and staged in a local
/// Application Support outbox (no App Group). The Share Extension runs its own
/// compact foreground transfer and does not hand jobs to this coordinator.
/// This coordinator drives device selection and Noise/SAS authentication
/// through `BluetoothManager`, sends/receives authenticated file messages
/// through the Rust encoder/receiver and keeps UI plus Live Activity in sync.
/// File bytes are never sent before `canSend` and a live authenticated Noise
/// session are both true, and only after the user taps the explicit share
/// button.
@MainActor
final class ShareTransferCoordinator: ObservableObject {
    @Published private(set) var state: TransferUIState = .idle
    @Published private(set) var manifest: ShareHandoffManifest?
    @Published private(set) var itemProgress: [TransferItemProgress] = []
    @Published private(set) var transferredBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var peerName: String?
    @Published private(set) var detailText: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var canRetry = false
    @Published private(set) var incomingState: IncomingTransferState = .idle
    @Published private(set) var isPreparingFiles = false
    @Published private(set) var prepareError: String?
    /// Explicit send path chosen by the user. Nil until the user chooses
    /// Bluetooth or Netzwerk; there is no automatic fallback or preselection.
    @Published private(set) var selectedRoute: EcosysSearchRoute?
    /// True while the active job targets a browser that connected to this
    /// iPhone's BLE peripheral (platform "web"). Browser jobs never start a
    /// normal device scan and never auto-send.
    @Published private(set) var isBrowserTarget = false

    let bluetooth: BluetoothManager
    private let outboxStore: ShareInboxStore?
    private let stateStore: TransferStateStore?
    private let liveActivity = TransferLiveActivityManager()
    private var cancellables = Set<AnyCancellable>()

    // Outgoing job state
    private var activeJob: ClaimedShareJob?
    private var completedItemIDs: Set<String> = []
    private var currentItemIndex: Int?
    private var currentChunkSource: IOSFileChunkSource?
    private var outgoingMachine: IOSFileSenderStateMachine?
    private var outgoingOffer: IOSIncomingFileOffer?
    private var currentChunkAcknowledgedBytes: Int64 = 0
    private var lastProgressPersist = Date.distantPast
    private var lastIncomingProgressUpdate = Date.distantPast
    private var senderTimeoutTask: Task<Void, Never>?
    private var connectionTimeoutTask: Task<Void, Never>?

    // Incoming job state
    private var incomingReceiver: IOSFileQuarantineReceiver?
    private var incomingOffer: IOSIncomingFileOffer?
    private var incomingSenderName = "Ecosys-Gerät"
    private var incomingReceivedBytes: Int64 = 0
    private var recentCompletedTransfers: [String: String] = [:]
    private var recentCompletedOrder: [String] = []

    // Live Activity identity
    private var liveJobID: String?

    private let offerTimeoutSeconds: TimeInterval = 30
    private let chunkAckTimeoutSeconds: TimeInterval = 60
    private let finishTimeoutSeconds: TimeInterval = 30
    private let connectionTimeoutSeconds: TimeInterval = 150

    init(bluetooth: BluetoothManager) {
        self.bluetooth = bluetooth
        self.outboxStore = try? ShareInboxStore.applicationSupportStore()
        self.stateStore = try? TransferStateStore()
        bindBluetooth()
        bindNotifications()
        bluetooth.onFileTransferMessage = { [weak self] message in
            Task { @MainActor [weak self] in
                self?.handleFileMessage(message)
            }
        }
        reconcileOnLaunch()
        consumePendingCancelIfNeeded()
    }

    // MARK: - Computed view helpers

    var headline: String {
        switch state {
        case .idle: return "Bereit für Dateiübertragungen"
        case .claimed: return "Dateien werden vorbereitet"
        case .scanning: return "Suche nach Geräten"
        case .deviceSelected(let name): return "Gerät ausgewählt: \(name)"
        case .connecting(let name): return "Verbindung wird aufgebaut: \(name)"
        case .awaitingSAS: return "SAS-Verifizierung erforderlich"
        case .authenticated: return "Bereit zum Teilen"
        case .transferring: return "Datei wird übertragen"
        case .completed: return "Transfer abgeschlossen"
        case .failed: return "Transfer fehlgeschlagen"
        case .cancelled: return "Transfer abgebrochen"
        }
    }

    var overallProgress: Double {
        guard totalBytes > 0 else {
            return state == .completed ? 1.0 : 0.0
        }
        return min(max(Double(transferredBytes) / Double(totalBytes), 0.0), 1.0)
    }

    var percent: Int {
        Int((overallProgress * 100.0).rounded(.down))
    }

    var currentFileName: String {
        if let index = currentItemIndex, let manifest, manifest.items.indices.contains(index) {
            return manifest.items[index].fileName
        }
        if let next = manifest?.items.first(where: { !completedItemIDs.contains($0.id) }) {
            return next.fileName
        }
        return manifest?.items.last?.fileName ?? ""
    }

    var isJobActive: Bool {
        activeJob != nil && state != .completed && state != .cancelled
    }

    var isManagingPairing: Bool {
        guard isJobActive else { return false }
        switch state {
        case .connecting, .awaitingSAS, .authenticated, .transferring, .deviceSelected:
            return true
        default:
            return false
        }
    }

    var hasPendingIncomingOffer: Bool {
        if case .offer = incomingState { return true }
        return false
    }

    var isTransferFlowActive: Bool {
        if isJobActive || incomingOffer != nil || incomingReceiver != nil { return true }
        switch incomingState {
        case .offer, .receiving: return true
        default: return false
        }
    }

    // MARK: - Lifecycle and external events

    func handleScenePhaseActive() {
        consumePendingCancelIfNeeded()
    }

    private func bindNotifications() {
        NotificationCenter.default.publisher(for: TransferActivityCancelChannel.notificationName)
            .receive(on: RunLoop.main)
            .sink { [weak self] notification in
                let jobID = notification.object as? String
                Task { @MainActor [weak self] in
                    guard let self, let jobID else { return }
                    self.handleCancelRequest(jobID: jobID)
                }
            }
            .store(in: &cancellables)
    }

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

        bluetooth.authenticatedPeerPlatformPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] platform in
                Task { @MainActor [weak self] in
                    guard let self, self.isBrowserTarget,
                          BluetoothManager.isBrowserPlatform(platform) else { return }
                    self.handleAuthenticatedSession(self.bluetooth.authenticatedSessionID)
                }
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
                    guard let self else { return }
                    if !ready {
                        // A network transfer does not depend on Bluetooth. Keep it
                        // running when Bluetooth is off or unavailable.
                        if self.selectedRoute == .network || self.bluetooth.isLANTransportActive { return }
                        if self.activeJob != nil, self.isOutgoingActiveState {
                            self.failOutgoing("Bluetooth ist ausgeschaltet oder nicht verfügbar.", keepJob: true, sendCancel: false)
                        }
                        if self.incomingOffer != nil || self.incomingReceiver != nil {
                            self.failIncoming(
                                "Bluetooth ist ausgeschaltet oder nicht verfügbar.",
                                transferID: self.incomingOffer?.transferID,
                                code: nil,
                                sendError: false
                            )
                        }
                        return
                    }
                    guard self.state == .scanning, self.activeJob != nil,
                          self.selectedRoute == .bluetooth else { return }
                    self.bluetooth.scanForTransfer(.bluetooth)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Job pickup and recovery

    private func reconcileOnLaunch() {
        outboxStore?.purgeStaleStagingDirectories()
        IOSFileQuarantineReceiver.purgeStaleQuarantineFiles()
        guard let stateStore else {
            liveActivity.endAllOrphans()
            return
        }
        guard let saved = stateStore.load() else {
            let unclaimed = outboxStore?.claimNextJob().job
            if let orphan = outboxStore?.firstProcessingJob() ?? unclaimed {
                activeJob = orphan
                manifest = orphan.manifest
                totalBytes = orphan.manifest.totalBytes
                transferredBytes = 0
                buildItemProgress()
                state = .failed(TransferStateStore.interruptMessage)
                errorMessage = TransferStateStore.interruptMessage
                detailText = "Unterbrochener Transfer wurde gefunden."
                canRetry = true
                persistState(.interrupted, error: TransferStateStore.interruptMessage)
                finishLiveActivity(status: .failed, detail: TransferStateStore.interruptMessage, keepVisibleFor: nil)
            } else {
                liveActivity.endAllOrphans()
            }
            return
        }

        let reconciled = TransferStateStore.reconcileAfterRelaunch(saved)
        switch reconciled.phase {
        case .completed, .cancelled:
            stateStore.clear()
            outboxStore?.deleteJob(transferId: saved.jobTransferID)
            liveActivity.endAllOrphans()
            return
        case .failed, .interrupted:
            guard let job = outboxStore?.loadProcessingJob(transferId: saved.jobTransferID) else {
                stateStore.clear()
                outboxStore?.deleteJob(transferId: saved.jobTransferID)
                liveActivity.endAllOrphans()
                return
            }
            activeJob = job
            manifest = job.manifest
            completedItemIDs = Set(saved.completedItemIDs)
            totalBytes = job.manifest.totalBytes
            transferredBytes = min(max(0, saved.bytesTransferred), totalBytes)
            peerName = saved.peerName
            buildItemProgress()
            let message = reconciled.errorMessage ?? saved.errorMessage ?? "Der vorherige Transfer wurde unterbrochen."
            state = .failed(message)
            errorMessage = message
            detailText = "Letzter Transferzustand wurde wiederhergestellt."
            canRetry = true
            persistState(reconciled.phase == .failed ? .failed : .interrupted, error: message)
            finishLiveActivity(status: .failed, detail: message, keepVisibleFor: nil)
        case .claimed, .scanning, .deviceSelected, .connecting, .awaitingSAS, .authenticated, .transferring:
            // reconcileAfterRelaunch converts these to .interrupted; this branch is defensive.
            guard let job = outboxStore?.loadProcessingJob(transferId: saved.jobTransferID) else {
                stateStore.clear()
                liveActivity.endAllOrphans()
                return
            }
            activeJob = job
            manifest = job.manifest
            completedItemIDs = Set(saved.completedItemIDs)
            totalBytes = job.manifest.totalBytes
            transferredBytes = min(max(0, saved.bytesTransferred), totalBytes)
            peerName = saved.peerName
            buildItemProgress()
            state = .failed(TransferStateStore.interruptMessage)
            errorMessage = TransferStateStore.interruptMessage
            canRetry = true
            persistState(.interrupted, error: TransferStateStore.interruptMessage)
            finishLiveActivity(status: .failed, detail: TransferStateStore.interruptMessage, keepVisibleFor: nil)
        }
    }

    /// Stages files picked from the Files app in the local outbox and starts
    /// the normal device-selection flow. Hashing/copying runs off the main
    /// thread so large selections do not freeze the UI.
    func prepareInAppFiles(_ urls: [URL]) {
        guard !isPreparingFiles else { return }
        prepareError = nil
        guard !urls.isEmpty else {
            prepareError = "Es wurden keine Dateien ausgewählt."
            return
        }
        guard activeJob == nil, incomingOffer == nil, incomingReceiver == nil else {
            prepareError = "Es läuft bereits eine Übertragung. Bitte schließe sie zuerst ab."
            return
        }
        isPreparingFiles = true
        Task { @MainActor [weak self] in
            let staged: InAppStageResult = await Task.detached(priority: .userInitiated) {
                do {
                    let store = try ShareInboxStore.applicationSupportStore()
                    let job = try ShareOutgoingJobBuilder.stageFiles(urls: urls, store: store, limits: .app)
                    return .success(job)
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    return .failure(message)
                }
            }.value
            guard let self else { return }
            self.isPreparingFiles = false
            switch staged {
            case .success(let job):
                self.prepareError = nil
                self.activateJob(job)
            case .failure(let message):
                self.prepareError = message
            }
        }
    }

    /// Stages files picked for the browser and waits for the explicitly
    /// authenticated browser session. Nothing is sent until the user taps
    /// "An Browser senden".
    func prepareBrowserFiles(_ urls: [URL]) {
        guard !isPreparingFiles else { return }
        prepareError = nil
        guard !urls.isEmpty else {
            prepareError = "Es wurden keine Dateien ausgewählt."
            return
        }
        guard activeJob == nil, incomingOffer == nil, incomingReceiver == nil else {
            prepareError = "Es läuft bereits eine Übertragung. Bitte schließe sie zuerst ab."
            return
        }
        if bluetooth.isTransportConnected && !bluetooth.isBrowserPeerAuthenticated {
            let platform = bluetooth.authenticatedPeerPlatform
            if platform != nil && !BluetoothManager.isBrowserPlatform(platform) {
                prepareError = "Es ist bereits ein anderes Gerät verbunden. Trenne es zuerst, um an einen Browser zu senden."
                return
            }
        }
        isPreparingFiles = true
        Task { @MainActor [weak self] in
            let staged: InAppStageResult = await Task.detached(priority: .userInitiated) {
                do {
                    let store = try ShareInboxStore.applicationSupportStore()
                    let job = try ShareOutgoingJobBuilder.stageFiles(urls: urls, store: store, limits: .app)
                    return .success(job)
                } catch {
                    let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    return .failure(message)
                }
            }.value
            guard let self else { return }
            self.isPreparingFiles = false
            switch staged {
            case .success(let job):
                self.prepareError = nil
                self.activateJob(job, browserTarget: true)
            case .failure(let message):
                self.prepareError = message
            }
        }
    }

    private func activateJob(_ job: ClaimedShareJob, browserTarget: Bool = false) {
        activeJob = job
        isBrowserTarget = browserTarget
        selectedRoute = nil
        manifest = job.manifest
        completedItemIDs = []
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        outgoingMachine = nil
        outgoingOffer = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        peerName = nil
        errorMessage = nil
        canRetry = false
        totalBytes = job.manifest.totalBytes
        transferredBytes = 0
        buildItemProgress()
        state = .claimed
        detailText = "\(job.manifest.items.count) Datei(en) ausgewählt. Die sichere Übergabe wird vorbereitet."
        persistState(.claimed)
        beginLiveActivity(jobID: job.manifest.transferId, status: .connecting, detail: "Dateien werden vorbereitet")
        let jobID = job.manifest.transferId
        if browserTarget {
            detailText = "\(job.manifest.items.count) Datei(en) für den Browser vorbereitet. Warte auf die sichere Browser-Verbindung."
            updateBrowserConnectionState()
            return
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard let self, self.activeJob?.manifest.transferId == jobID, self.state == .claimed else { return }
            self.beginScanForDevice()
        }
    }

    /// Mirrors the live browser session into the normal transfer state machine
    /// without ever starting a normal Bluetooth/network device scan.
    private func updateBrowserConnectionState() {
        guard isBrowserTarget, let job = activeJob else { return }
        manifest = job.manifest
        totalBytes = job.manifest.totalBytes
        buildItemProgress()
        if bluetooth.isBrowserPeerAuthenticated && canSendFileData {
            let name = sanitizedPeerName(bluetooth.authenticatedPeerName ?? "Browser", fallback: "Browser")
            peerName = name
            state = .authenticated(name)
            detailText = "Sichere Noise-XX-Sitzung mit dem Browser authentifiziert. Tippe auf „An Browser senden“, um die Übertragung zu starten."
            updateLiveActivity(status: .readyToShare, detail: "Bereit für Browser", force: true)
            return
        }
        if let code = bluetooth.pendingPairingCode {
            peerName = "Browser"
            state = .awaitingSAS(code: code, deviceName: "Browser")
            detailText = "Vergleiche den SAS-Code auf beiden Geräten. Bestätige nur, wenn beide Geräte exakt denselben Code anzeigen."
            updateLiveActivity(status: .awaitingConfirmation, detail: "SAS-Code auf beiden Geräten vergleichen", force: true)
            return
        }
        if bluetooth.isTransportConnected {
            peerName = "Browser"
            state = .connecting("Browser")
            detailText = "Browser verbunden. Noise-XX-Handshake und SAS-Prüfung laufen …"
            updateLiveActivity(status: .connecting, detail: "Browser-Verbindung wird geprüft", force: true)
            return
        }
        peerName = "Browser"
        state = .scanning
        detailText = "Warte auf Browser: Öffne https://ecosys.devs.surf/web/ in Chrome oder Edge und wähle dieses iPhone."
        updateLiveActivity(status: .connecting, detail: "Warte auf Browser-Verbindung", force: true)
    }

    private func beginScanForDevice(resetRoute: Bool = false) {
        guard activeJob != nil else { return }
        connectionTimeoutTask?.cancel()
        senderTimeoutTask?.cancel()
        if resetRoute { selectedRoute = nil }
        state = .scanning
        errorMessage = nil
        canRetry = false
        bluetooth.stopScan()
        if let route = selectedRoute {
            detailText = route == .bluetooth
                ? "Suche per Bluetooth nach einem Ecosys-Gerät…"
                : "Suche im selben Netzwerk nach einem Ecosys-Gerät…"
            persistState(.scanning)
            updateLiveActivity(status: .connecting, detail: "Suche über \(route.title)…", force: true)
            bluetooth.scanForTransfer(route)
        } else {
            detailText = "Wähle zuerst den Weg: Bluetooth oder Netzwerk."
            persistState(.scanning)
            updateLiveActivity(status: .connecting, detail: "Weg wählen: Bluetooth oder Netzwerk", force: true)
        }
    }

    /// Explicit user choice of the send path. Starts only the discovery for
    /// that path and never falls back to the other transport.
    func chooseRoute(_ route: EcosysSearchRoute) {
        guard !isBrowserTarget else { return }
        guard activeJob != nil else { return }
        switch state {
        case .scanning, .deviceSelected, .failed, .cancelled:
            break
        default:
            return
        }
        if case .failed = state {
            errorMessage = nil
            canRetry = false
        } else if state == .cancelled {
            errorMessage = nil
            canRetry = false
        }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        senderTimeoutTask?.cancel()
        senderTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        peerName = nil
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        bluetooth.stopScan()
        selectedRoute = route
        errorMessage = nil
        canRetry = false
        buildItemProgress()
        transferredBytes = completedBytesExcludingCurrent()
        totalBytes = activeJob?.manifest.totalBytes ?? 0
        beginScanForDevice()
    }

    // MARK: - Device selection and SAS

    func selectDevice(_ device: EcosysDevice) {
        guard activeJob != nil else { return }
        // The device must belong to the explicitly chosen send path.
        guard let selectedRoute, device.route == selectedRoute else { return }
        switch state {
        case .scanning, .deviceSelected:
            break
        default:
            return
        }
        bluetooth.stopScan()
        let name = sanitizedPeerName(device.name)
        peerName = name
        state = .deviceSelected(name)
        detailText = "Gerät ausgewählt: \(name). Verbindung wird aufgebaut…"
        persistState(.deviceSelected)
        scheduleConnectionTimeout()
        updateLiveActivity(status: .connecting, detail: "Verbinde mit \(name)…", force: true)

        Task { @MainActor [weak self] in
            // Keep "Gerät ausgewählt" visible long enough to be read; cancel or
            // disconnect changes the state and aborts this transition.
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, self.activeJob != nil, case .deviceSelected = self.state else { return }
            self.state = .connecting(name)
            self.persistState(.connecting)
            self.detailText = "Verbindung und Noise-XX-Handshake werden aufgebaut…"
            self.updateLiveActivity(status: .connecting, detail: "Verbindung wird hergestellt…", force: true)
            self.bluetooth.connect(to: device)
            if self.bluetooth.status.contains("Zu viele Pairing") {
                self.failOutgoing(self.bluetooth.status, keepJob: true, sendCancel: false)
            }
        }
    }

    private func handlePairingCode(_ code: String?) {
        guard activeJob != nil, let code else { return }
        let deviceName = isBrowserTarget
            ? "Browser"
            : sanitizedPeerName(peerName ?? bluetooth.connectedName ?? "Ecosys-iPhone")
        state = .awaitingSAS(code: code, deviceName: deviceName)
        persistState(.awaitingSAS)
        errorMessage = nil
        canRetry = false
        detailText = "Vergleiche den Code auf beiden Geräten. Bestätige nur, wenn beide Geräte exakt denselben Code anzeigen."
        updateLiveActivity(status: .awaitingConfirmation, detail: "SAS-Code auf beiden Geräten vergleichen", force: true)
    }

    func confirmSAS() {
        guard case .awaitingSAS = state else { return }
        let deviceName = isBrowserTarget
            ? "Browser"
            : sanitizedPeerName(peerName ?? bluetooth.connectedName ?? "Ecosys-iPhone")
        bluetooth.confirmPairing()
        state = .connecting(deviceName)
        persistState(.connecting)
        detailText = "Eigene SAS-Bestätigung gesendet. Warte auf die verschlüsselte Gegenbestätigung…"
        updateLiveActivity(status: .connecting, detail: "Warte auf Gegenbestätigung…", force: true)
    }

    func rejectSAS() {
        guard case .awaitingSAS = state else { return }
        connectionTimeoutTask?.cancel()
        bluetooth.rejectPairing()
        bluetooth.disconnect()
        failOutgoing("SAS-Verifizierung abgelehnt. Es wurde keine Datei übertragen.", keepJob: true, sendCancel: false)
    }

    /// Starts the transfer only after the user explicitly taps the share button.
    func beginTransferFromUser() {
        guard case .authenticated = state, activeJob != nil, outgoingMachine == nil else { return }
        guard canSendOutgoingFileData else {
            failOutgoing("Sichere Sitzung ist nicht bereit oder nutzt einen anderen Weg; es wurde keine Datei gesendet.", keepJob: true, sendCancel: false)
            return
        }
        errorMessage = nil
        canRetry = false
        beginSendingActiveJob()
    }

    /// Explicit user action for a browser target. Starts the signed offer flow
    /// over the already authenticated browser session; no automatic send.
    func beginBrowserSend() {
        guard isBrowserTarget, activeJob != nil, outgoingMachine == nil else { return }
        guard bluetooth.isBrowserPeerAuthenticated, canSendOutgoingFileData else {
            failOutgoing("Der Browser ist nicht sicher verbunden; es wurde keine Datei gesendet.", keepJob: true, sendCancel: false)
            return
        }
        if case .authenticated = state {} else {
            let name = sanitizedPeerName(bluetooth.authenticatedPeerName ?? "Browser", fallback: "Browser")
            peerName = name
            state = .authenticated(name)
        }
        errorMessage = nil
        canRetry = false
        beginSendingActiveJob()
    }

    /// Lets the user pick another nearby device before the first file is sent.
    func rescanForDevice() {
        guard !isBrowserTarget else { return }
        guard case .authenticated = state, activeJob != nil, outgoingMachine == nil else { return }
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        cancelSenderTimeout()
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        errorMessage = nil
        canRetry = false
        peerName = nil
        buildItemProgress()
        transferredBytes = completedBytesExcludingCurrent()
        totalBytes = activeJob?.manifest.totalBytes ?? 0
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        bluetooth.stopScan()
        beginScanForDevice(resetRoute: true)
    }

    private func handleAuthenticatedSession(_ sessionID: UUID?) {
        guard let sessionID else { return }
        guard activeJob != nil, outgoingMachine == nil else { return }
        if isBrowserTarget {
            // The browser connects as a BLE central to this iPhone's peripheral
            // role. It is identified by its authenticated "web" platform.
            guard bluetooth.isBrowserPeerAuthenticated else { return }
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
            let name = sanitizedPeerName(bluetooth.authenticatedPeerName ?? "Browser", fallback: "Browser")
            peerName = name
            state = .authenticated(name)
            persistState(.authenticated)
            errorMessage = nil
            canRetry = false
            detailText = "Sichere Noise-XX-Sitzung mit dem Browser authentifiziert. Tippe auf „An Browser senden“, um die Übertragung zu starten."
            updateLiveActivity(status: .readyToShare, detail: "Bereit für Browser", force: true)
            bluetooth.stopScan()
            return
        }
        // Only accept a session that uses the explicitly selected send path.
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
        let name = sanitizedPeerName(bluetooth.connectedName ?? peerName ?? "Ecosys-iPhone")
        peerName = name
        state = .authenticated(name)
        persistState(.authenticated)
        errorMessage = nil
        canRetry = false
        detailText = "Sichere Noise-XX-Sitzung über \(bluetooth.activeTransportName) authentifiziert. Tippe auf „Jetzt teilen“, um die Übertragung zu starten."
        updateLiveActivity(status: .readyToShare, detail: "Bereit zum Teilen", force: true)
        bluetooth.stopScan()
    }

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
        guard activeJob != nil else { return }
        if isOutgoingActiveState {
            failOutgoing("Verbindung oder SAS-Bestätigung hat das Zeitlimit überschritten.", keepJob: true, sendCancel: false)
        }
        if incomingOffer != nil || incomingReceiver != nil {
            failIncoming("Verbindung oder Bestätigung hat das Zeitlimit überschritten.", transferID: incomingOffer?.transferID, code: nil, sendError: false)
        }
    }

    private func handleSecurityError(_ message: String?) {
        guard let message, !message.isEmpty else { return }
        if activeJob != nil, isOutgoingActiveState {
            failOutgoing(message, keepJob: true, sendCancel: false)
        }
        if incomingOffer != nil || incomingReceiver != nil {
            failIncoming(message, transferID: incomingOffer?.transferID, code: nil, sendError: false)
        }
    }

    private func handleTransportConnected(_ connected: Bool) {
        guard !connected else { return }
        if activeJob != nil, isOutgoingActiveState {
            failOutgoing("Verbindung wurde während des Transfers getrennt.", keepJob: true, sendCancel: false)
        }
        if incomingOffer != nil || incomingReceiver != nil {
            failIncoming("Verbindung wurde während des Empfangs getrennt.", transferID: incomingOffer?.transferID, code: nil, sendError: false)
        }
    }

    private var isOutgoingActiveState: Bool {
        switch state {
        case .deviceSelected, .connecting, .awaitingSAS, .authenticated, .transferring:
            return true
        default:
            return false
        }
    }

    // MARK: - Outgoing transfer

    private func beginSendingActiveJob() {
        guard let job = activeJob else { return }
        guard IOSFileTransferAuthorization.canExchangeFileData(
            canSend: bluetooth.canSend,
            isNoiseAuthenticated: bluetooth.isNoiseAuthenticated,
            areApplicationFramesReady: bluetooth.areApplicationFramesReady,
            hasAuthenticatedSession: bluetooth.authenticatedSessionID != nil
        ) else {
            failOutgoing("Sichere Sitzung ist nicht bereit; es wurde keine Datei gesendet.", keepJob: true, sendCancel: false)
            return
        }
        guard outgoingMachine == nil else { return }
        guard let nextIndex = nextPendingItemIndex(in: job.manifest) else {
            completeJob()
            return
        }
        state = .transferring
        persistState(.transferring)
        startFile(at: nextIndex)
    }

    private func nextPendingItemIndex(in manifest: ShareHandoffManifest) -> Int? {
        manifest.items.enumerated().first(where: { !completedItemIDs.contains($0.element.id) })?.offset
    }

    private func startFile(at index: Int) {
        guard let job = activeJob, job.manifest.items.indices.contains(index), job.itemURLs.indices.contains(index) else {
            failOutgoing("Der Share-Auftrag ist nicht mehr verfügbar.", keepJob: true, sendCancel: false)
            return
        }
        cancelSenderTimeout()
        let item = job.manifest.items[index]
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
            lastProgressPersist = .distantPast
            completedItemIDs.remove(item.id)
            markItem(index, .active)
            buildItemProgress(preservingActiveIndex: index)
            transferredBytes = completedBytesExcludingCurrent()
            totalBytes = job.manifest.totalBytes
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
            updateLiveActivity(status: .waitingForAccept, detail: "Warte auf Annahme durch Empfänger", force: true)
            try executeSenderEffect(effect)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failOutgoing("Datei konnte nicht vorbereitet werden: \(message)", keepJob: true, sendCancel: true)
        }
    }

    private func executeSenderEffect(_ effect: IOSFileSenderEffect) throws {
        guard let offer = outgoingOffer, var machine = outgoingMachine else {
            if case .succeeded = effect {
                completeJob()
            }
            return
        }
        switch effect {
        case .none:
            return

        case .sendOffer:
            guard canSendOutgoingFileData else { throw IOSNoiseError.missingHandle }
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
            guard canSendOutgoingFileData else { throw IOSNoiseError.missingHandle }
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
            updateLiveActivity(status: .transferring, detail: detailText, force: false)

        case .sendFinish:
            guard canSendOutgoingFileData else { throw IOSNoiseError.missingHandle }
            let envelope = try IOSFileMessageEncoder.finish(
                localPublicKey: try localPublicKey(),
                transferID: offer.transferID,
                sha256: offer.sha256
            )
            try bluetooth.sendAuthenticatedEnvelope(envelope)
            scheduleSenderTimeout(seconds: finishTimeoutSeconds)
            detailText = "Alle Datenblöcke bestätigt. Warte auf SHA-256-Abschlussprüfung des Empfängers…"
            updateLiveActivity(status: .verifying, detail: "Abschluss wird geprüft", force: true)

        case .succeeded:
            try handleCurrentFileSucceeded()
            return

        case .cancelled:
            failOutgoing("Übertragung abgebrochen.", keepJob: true, sendCancel: true)
            return

        case .failed(let code):
            let message = senderFailureMessage(code)
            outgoingMachine = machine
            failOutgoing(message, keepJob: true, sendCancel: true)
            return
        }

        outgoingMachine = machine
    }

    private func handleCurrentFileSucceeded() throws {
        cancelSenderTimeout()
        guard let manifest, let index = currentItemIndex, manifest.items.indices.contains(index) else {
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
        persistState(.transferring)
        updateLiveActivity(status: .transferring, detail: "\(item.fileName) abgeschlossen", force: true)

        if nextPendingItemIndex(in: manifest) != nil {
            beginSendingActiveJob()
        } else {
            completeJob()
        }
    }

    private func completeJob() {
        guard let job = activeJob else { return }
        cancelSenderTimeout()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        completedItemIDs = Set(job.manifest.items.map { $0.id })
        buildItemProgress()
        transferredBytes = job.manifest.totalBytes
        stateStore?.clear()
        outboxStore?.deleteJob(transferId: job.manifest.transferId)
        activeJob = nil
        state = .completed
        errorMessage = nil
        canRetry = false
        detailText = isBrowserTarget
            ? "Alle Dateien wurden an den Browser übertragen und per authentifizierter Abschlussbestätigung bestätigt."
            : "Alle Dateien wurden sicher übertragen und vom Empfänger per authentifizierter Abschlussbestätigung bestätigt."
        finishLiveActivity(status: .completed, detail: "Alle Dateien übertragen", keepVisibleFor: 4)
        bluetooth.stopScan()
        if isBrowserTarget {
            // Keep the browser connection open so the user can select more files.
            return
        }
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
    }

    private func failOutgoing(_ message: String, keepJob: Bool, sendCancel: Bool) {
        cancelSenderTimeout()
        if sendCancel, let transferID = outgoingOffer?.transferID, canSendOutgoingFileData {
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
        state = .failed(message)
        canRetry = activeJob != nil
        detailText = "Es wurde keine Datei als erfolgreich übertragen markiert."
        if keepJob, activeJob != nil {
            persistState(.failed, error: message)
        } else if let job = activeJob {
            outboxStore?.deleteJob(transferId: job.manifest.transferId)
            stateStore?.clear()
            activeJob = nil
            canRetry = false
        }
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        finishLiveActivity(status: .failed, detail: message, keepVisibleFor: 5)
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
        state = .cancelled
        canRetry = activeJob != nil
        detailText = "Die Übertragung wurde vom anderen Gerät abgebrochen. Es wurde keine Datei als erfolgreich markiert."
        if activeJob != nil {
            persistState(.failed, error: message)
        }
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        finishLiveActivity(status: .cancelled, detail: message, keepVisibleFor: 4)
    }

    private func senderFailureMessage(_ code: String) -> String {
        switch code {
        case "timeout":
            return "Zeitüberschreitung: Das andere Gerät hat nicht rechtzeitig bestätigt."
        case "hash_mismatch":
            return "Die Datei ist beschädigt oder manipuliert: Die SHA-256-Prüfsumme stimmt nicht überein."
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
                failOutgoing("Wiederholung fehlgeschlagen: \(message)", keepJob: true, sendCancel: true)
            }
        case .failed:
            do {
                try executeSenderEffect(effect)
            } catch {
                failOutgoing(senderFailureMessage("timeout"), keepJob: true, sendCancel: true)
            }
        default:
            break
        }
    }

    // MARK: - Incoming file messages on sender side

    private func handleIncomingAccept(_ transferID: String) {
        guard let offer = outgoingOffer, offer.transferID == transferID,
              var machine = outgoingMachine else {
            handleUnexpectedTransferID(transferID)
            return
        }
        let effect = machine.handle(.accepted)
        guard effect != .none else { return }
        cancelSenderTimeout()
        outgoingMachine = machine
        detailText = "Annahme empfangen. Übertragung startet…"
        updateLiveActivity(status: .transferring, detail: "Übertragung startet", force: true)
        do {
            try executeSenderEffect(effect)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failOutgoing("Übertragung konnte nicht gestartet werden: \(message)", keepJob: true, sendCancel: true)
        }
    }

    private func handleIncomingAck(_ transferID: String, index: UInt32) {
        guard let offer = outgoingOffer, offer.transferID == transferID,
              var machine = outgoingMachine else {
            handleUnexpectedTransferID(transferID)
            return
        }
        let effect = machine.handle(.ack(index: index))
        if case .failed = effect {
            outgoingMachine = machine
            do { try executeSenderEffect(effect) } catch { failOutgoing(senderFailureMessage("protocol_error"), keepJob: true, sendCancel: true) }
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
        // Persist progress at most once per second; a state write per 32 KiB
        // chunk dominated fast WLAN transfers on the main actor.
        let now = Date()
        if now.timeIntervalSince(lastProgressPersist) >= 1.0 {
            lastProgressPersist = now
            persistState(.transferring)
        }
        updateLiveActivity(status: .transferring, detail: "Block \(Int(index) + 1) von \(max(1, Int(offer.chunks))) bestätigt", force: false)
        do {
            try executeSenderEffect(effect)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            failOutgoing("Nächster Block konnte nicht gesendet werden: \(message)", keepJob: true, sendCancel: true)
        }
    }

    private func handleIncomingComplete(_ transferID: String, sha256: String) {
        // Legacy Windows/Android senders close a transfer with file.complete
        // instead of file.finish and wait for no confirmation. Accept it as the
        // completion signal for an active incoming file; the SHA-256 and byte
        // count are still verified by the quarantine receiver and Rust core.
        if outgoingOffer?.transferID != transferID,
           let incoming = incomingOffer, incoming.transferID == transferID {
            handleIncomingFinish(transferID, sha256: sha256, acknowledge: false)
            return
        }
        guard let offer = outgoingOffer, offer.transferID == transferID,
              var machine = outgoingMachine else {
            handleUnexpectedTransferID(transferID)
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
            failOutgoing(message, keepJob: true, sendCancel: false)
        }
    }

    private func handleUnexpectedTransferID(_ transferID: String) {
        if activeJob != nil, isOutgoingActiveState {
            failOutgoing("Ungültige Transfer-ID empfangen. Die Übertragung wurde sicher abgebrochen.", keepJob: true, sendCancel: true)
        } else if incomingOffer != nil {
            failIncoming(
                "Ungültige Transfer-ID empfangen. Die Übertragung wurde sicher abgebrochen.",
                transferID: transferID,
                code: .invalidTransfer,
                sendError: canSendFileData
            )
        }
    }

    // MARK: - Incoming transfer (receiver)

    private func handleIncomingOffer(_ offer: IOSIncomingFileOffer) {
        guard canSendFileData else { return }

        // The Rust validator already verified the signature is self-consistent.
        // Here the signer must also match the device signing key pinned for the
        // authenticated Noise peer. A mismatch marks the offer as manipulated.
        guard IOSClientIntegrity.isLowercaseHex(offer.signer, bytes: 32),
              IOSClientIntegrity.isLowercaseHex(offer.signature, bytes: 64),
              IOSClientIntegrity.verifyFileSignature(
                  signer: offer.signer, transferID: offer.transferID,
                  fileName: offer.fileName, size: offer.size, chunks: offer.chunks,
                  sha256: offer.sha256, signature: offer.signature
              ) else {
            errorMessage = "Dateiangebot verworfen: Die Signatur ist ungültig – die Datei ist möglicherweise manipuliert."
            detailText = errorMessage
            sendFileError(transferID: offer.transferID, code: .invalidTransfer, message: "Ungültige Dateisignatur.")
            return
        }
        guard let peerID = bluetooth.authenticatedPeerDeviceID,
              let pinnedSigner = bluetooth.pinnedSigningKey(for: peerID) else {
            errorMessage = "Dateiangebot verworfen: Der Geräteschlüssel des Absenders ist nicht bekannt."
            detailText = errorMessage
            sendFileError(transferID: offer.transferID, code: .invalidTransfer, message: "Unbekannter Geräteschlüssel.")
            return
        }
        guard pinnedSigner == offer.signer else {
            errorMessage = "Dateiangebot verworfen: Die Signatur passt nicht zum Geräteschlüssel – die Datei ist manipuliert."
            detailText = errorMessage
            sendFileError(transferID: offer.transferID, code: .invalidTransfer, message: "Signatur passt nicht zum Geräteschlüssel.")
            return
        }

        if let existing = incomingOffer {
            if existing.transferID == offer.transferID {
                if let receiver = incomingReceiver, receiver.isAccepted {
                    // Accept was lost; re-send it for the already accepted offer.
                    sendFileAccept(transferID: offer.transferID)
                }
            } else {
                sendFileError(transferID: offer.transferID, code: .busy, message: "Auf diesem Gerät läuft bereits eine Übertragung.")
            }
            return
        }
        if activeJob != nil || backupOutgoingActive {
            sendFileError(transferID: offer.transferID, code: .busy, message: "Auf diesem Gerät läuft bereits eine Übertragung.")
            return
        }
        do {
            let receiver = try IOSFileQuarantineReceiver(offer: offer)
            incomingOffer = offer
            incomingReceiver = receiver
            incomingSenderName = sanitizedPeerName(bluetooth.connectedName ?? "Ecosys-Gerät", fallback: "Ecosys-Gerät")
            incomingReceivedBytes = 0
            lastIncomingProgressUpdate = .distantPast
            incomingState = .offer(offer, senderName: incomingSenderName)
            detailText = "Eingehendes Dateiangebot von \(incomingSenderName): \(offer.fileName)."
            startIncomingLiveActivity(offer: offer, status: .awaitingConfirmation, detail: "Wartet auf deine Bestätigung", canCancel: true)
        } catch {
            sendFileError(transferID: offer.transferID, code: .invalidTransfer, message: "Das Dateiangebot ist ungültig.")
        }
    }

    private var backupOutgoingActive: Bool {
        outgoingMachine != nil || isOutgoingActiveState
    }

    private var canSendFileData: Bool {
        IOSFileTransferAuthorization.canExchangeFileData(
            canSend: bluetooth.canSend,
            isNoiseAuthenticated: bluetooth.isNoiseAuthenticated,
            areApplicationFramesReady: bluetooth.areApplicationFramesReady,
            hasAuthenticatedSession: bluetooth.authenticatedSessionID != nil
        )
    }

    /// Outgoing file data may only flow over the explicitly selected route.
    /// A browser session is valid only when the authenticated peer is the
    /// browser for a browser-targeted job.
    private var canSendOutgoingFileData: Bool {
        if isBrowserTarget {
            return canSendFileData && bluetooth.isBrowserPeerAuthenticated
        }
        guard let selectedRoute, bluetooth.activeTransportRoute == selectedRoute else { return false }
        return canSendFileData
    }

    func acceptIncomingOffer() {
        guard let offer = incomingOffer, let receiver = incomingReceiver else { return }
        guard case .offer = incomingState else { return }
        guard canSendFileData else {
            failIncoming("Sichere Sitzung ist nicht bereit. Die Datei wurde nicht angenommen.", transferID: offer.transferID, code: .protocolError, sendError: false)
            return
        }
        do {
            try receiver.accept()
        } catch let error as IOSFileQuarantineReceiver.StoreError where error == .insufficientSpace {
            sendFileError(transferID: offer.transferID, code: .noSpace, message: "Nicht genügend Speicherplatz.")
            failIncoming("Auf diesem Gerät ist nicht genügend Speicherplatz frei.", transferID: offer.transferID, code: nil, sendError: false)
            return
        } catch {
            sendFileError(transferID: offer.transferID, code: .ioFailure, message: "Quarantäne konnte nicht erstellt werden.")
            failIncoming("Die Datei konnte nicht in Quarantäne vorbereitet werden.", transferID: offer.transferID, code: nil, sendError: false)
            return
        }
        incomingState = .receiving(offer, receivedBytes: 0)
        lastIncomingProgressUpdate = Date()
        updateIncomingLiveActivity(status: .transferring, detail: "Empfange \(offer.fileName)…")
        errorMessage = nil
        sendFileAccept(transferID: offer.transferID)
    }

    func rejectIncomingOffer() {
        guard let offer = incomingOffer else { return }
        sendFileCancel(transferID: offer.transferID)
        let bytes = incomingReceivedBytes
        incomingReceiver?.discard()
        incomingReceiver = nil
        incomingOffer = nil
        incomingReceivedBytes = 0
        incomingState = .cancelled
        finishLiveActivity(status: .cancelled, detail: "Dateiangebot abgelehnt", keepVisibleFor: 2, incomingOfferOverride: offer, incomingBytesOverride: bytes)
    }

    func cancelIncomingTransfer() {
        let offer = incomingOffer
        let bytes = incomingReceivedBytes
        if let offer {
            sendFileCancel(transferID: offer.transferID)
        }
        incomingReceiver?.discard()
        incomingReceiver = nil
        incomingOffer = nil
        incomingReceivedBytes = 0
        incomingState = .cancelled
        if activeJob == nil && (bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil) {
            bluetooth.disconnect()
        }
        finishLiveActivity(status: .cancelled, detail: "Empfang abgebrochen", keepVisibleFor: 2, incomingOfferOverride: offer, incomingBytesOverride: bytes)
    }

    private func handleIncomingChunk(_ transferID: String, index: UInt32, data: Data) {
        guard let offer = incomingOffer, let receiver = incomingReceiver else {
            sendFileError(transferID: transferID, code: .invalidTransfer, message: "Keine aktive Übertragung.")
            return
        }
        guard transferID == offer.transferID else {
            failIncoming(
                "Ungültige Transfer-ID empfangen.",
                transferID: transferID,
                code: .invalidTransfer,
                sendError: canSendFileData
            )
            return
        }
        guard case .receiving = incomingState else {
            failIncoming(
                "Datenblock vor ausdrücklicher Annahme empfangen.",
                transferID: offer.transferID,
                code: .declined,
                sendError: canSendFileData
            )
            return
        }
        do {
            let wrote = try receiver.appendChunk(index: index, base64: data.base64EncodedString())
            if wrote {
                let upperBound = UInt64(index + 1) * UInt64(IOSFileTransferRules.chunkBytes)
                incomingReceivedBytes = Int64(min(upperBound, offer.size))
            }
            // Acknowledge immediately, then refresh SwiftUI progress at most
            // ten times per second so WLAN bursts do not re-render the view
            // for every 32 KiB chunk.
            sendFileAck(transferID: offer.transferID, index: index)
            let now = Date()
            if now.timeIntervalSince(lastIncomingProgressUpdate) >= 0.1 {
                lastIncomingProgressUpdate = now
                incomingState = .receiving(offer, receivedBytes: incomingReceivedBytes)
                updateIncomingLiveActivity(status: .transferring, detail: "Empfange \(offer.fileName)…")
            }
        } catch {
            let code: IOSFileTransferErrorCode = (error as? IOSFileQuarantineReceiver.StoreError) == .invalidChunk ? .invalidChunk : .ioFailure
            failIncoming(
                "Datenblock ungültig oder nicht in der richtigen Reihenfolge. Die Quarantänedatei wurde gelöscht.",
                transferID: offer.transferID,
                code: code,
                sendError: canSendFileData
            )
        }
    }

    private func handleIncomingFinish(_ transferID: String, sha256: String, acknowledge: Bool = true) {
        guard let offer = incomingOffer, let receiver = incomingReceiver else {
            if acknowledge, let completedSha = recentCompletedTransfers[transferID], completedSha == sha256, canSendFileData {
                sendFileComplete(transferID: transferID, sha256: sha256)
            } else if acknowledge {
                sendFileError(transferID: transferID, code: .invalidTransfer, message: "Keine aktive Übertragung.")
            }
            return
        }
        guard transferID == offer.transferID else {
            failIncoming("Ungültige Transfer-ID empfangen.", transferID: transferID, code: .invalidTransfer, sendError: canSendFileData)
            return
        }
        guard sha256 == offer.sha256 else {
            failIncoming("Die Datei ist beschädigt oder manipuliert: Die angekündigte SHA-256-Prüfsumme stimmt nicht mit dem Angebot überein.", transferID: offer.transferID, code: .hashMismatch, sendError: canSendFileData)
            return
        }
        guard case .receiving = incomingState else {
            failIncoming("Abschluss vor Annahme empfangen.", transferID: offer.transferID, code: .protocolError, sendError: canSendFileData)
            return
        }
        do {
            let url = try receiver.finish()
            rememberCompletedTransfer(transferID: offer.transferID, sha256: offer.sha256)
            if acknowledge {
                sendFileComplete(transferID: offer.transferID, sha256: offer.sha256)
            }
            incomingReceivedBytes = Int64(offer.size)
            incomingReceiver = nil
            incomingOffer = nil
            incomingState = .saved(fileName: offer.fileName, url: url)
            detailText = "Datei verifiziert und in „Received Files“ gespeichert: \(offer.fileName)"
            finishLiveActivity(
                status: .completed,
                detail: "Datei gespeichert: \(offer.fileName)",
                keepVisibleFor: 4,
                incomingOfferOverride: offer,
                incomingBytesOverride: Int64(offer.size)
            )
        } catch {
            let isVerificationFailure = (error as? IOSFileQuarantineReceiver.StoreError) == .invalidChunk
            let code: IOSFileTransferErrorCode = isVerificationFailure ? .hashMismatch : .ioFailure
            let message = isVerificationFailure
                ? "Datei konnte nicht verifiziert werden. Die Quarantänedatei wurde gelöscht."
                : "Datei konnte nicht sicher veröffentlicht werden. Die Quarantänedatei wurde gelöscht."
            failIncoming(
                message,
                transferID: offer.transferID,
                code: code,
                sendError: canSendFileData
            )
        }
    }

    private func rememberCompletedTransfer(transferID: String, sha256: String) {
        recentCompletedTransfers[transferID] = sha256
        recentCompletedOrder.append(transferID)
        while recentCompletedOrder.count > 8 {
            let oldest = recentCompletedOrder.removeFirst()
            recentCompletedTransfers.removeValue(forKey: oldest)
        }
    }

    private func handleIncomingCancel(_ transferID: String) {
        if let offer = outgoingOffer, offer.transferID == transferID {
            cancelOutgoingByPeer("Der Empfänger hat die Übertragung abgebrochen.")
            return
        }
        if let offer = incomingOffer, offer.transferID == transferID {
            let bytes = incomingReceivedBytes
            incomingReceiver?.discard()
            incomingReceiver = nil
            incomingOffer = nil
            incomingReceivedBytes = 0
            incomingState = .cancelled
            finishLiveActivity(status: .cancelled, detail: "Vom anderen Gerät abgebrochen", keepVisibleFor: 3, incomingOfferOverride: offer, incomingBytesOverride: bytes)
            return
        }
    }

    private func handleIncomingError(_ transferID: String, code: IOSFileTransferErrorCode, message: String?) {
        let text = message?.isEmpty == false ? "\(code.userMessage) (\(message!))" : code.userMessage
        if let offer = outgoingOffer, offer.transferID == transferID {
            if code == .cancelled || code == .declined {
                cancelOutgoingByPeer(text)
            } else {
                failOutgoing(text, keepJob: true, sendCancel: false)
            }
            return
        }
        if let offer = incomingOffer, offer.transferID == transferID {
            failIncoming(text, transferID: transferID, code: nil, sendError: false)
            return
        }
        if code == .busy || code == .unsupported {
            detailText = text
        }
    }

    private func failIncoming(
        _ message: String,
        transferID: String?,
        code: IOSFileTransferErrorCode?,
        sendError: Bool
    ) {
        let offerForLive = incomingOffer
        let bytesForLive = incomingReceivedBytes
        incomingReceiver?.discard()
        incomingReceiver = nil
        incomingOffer = nil
        incomingReceivedBytes = 0
        incomingState = .failed(message)
        errorMessage = message
        if sendError, let transferID, let code, canSendFileData {
            sendFileError(transferID: transferID, code: code, message: message)
        }
        finishLiveActivity(
            status: .failed,
            detail: message,
            keepVisibleFor: 4,
            incomingOfferOverride: offerForLive,
            incomingBytesOverride: bytesForLive
        )
    }

    // MARK: - Message dispatch

    private func handleFileMessage(_ message: IOSFileTransferWire) {
        switch message {
        case .offer(let offer):
            handleIncomingOffer(offer)
        case .accept(let transferID):
            handleIncomingAccept(transferID)
        case .reject(let transferID), .cancel(let transferID):
            handleIncomingCancel(transferID)
        case .chunk(let transferID, let index, let data):
            handleIncomingChunk(transferID, index: index, data: data)
        case .ack(let transferID, let index):
            handleIncomingAck(transferID, index: index)
        case .finish(let transferID, let sha256):
            handleIncomingFinish(transferID, sha256: sha256)
        case .complete(let transferID, let sha256):
            handleIncomingComplete(transferID, sha256: sha256)
        case .error(let transferID, let code, let message):
            handleIncomingError(transferID, code: code, message: message)
        }
    }

    // MARK: - Outgoing envelope helpers

    private func localPublicKey() throws -> Data {
        try IOSNoiseIdentityStore().loadOrCreateIdentity().publicKey
    }

    private func localPrivateKey() throws -> Data {
        try IOSNoiseIdentityStore().withPrivateKey { Data($0) }
    }

    private func sendFileAccept(transferID: String) {
        guard canSendFileData else { return }
        do {
            let envelope = try IOSFileMessageEncoder.accept(localPublicKey: try localPublicKey(), transferID: transferID)
            try bluetooth.sendAuthenticatedEnvelope(envelope)
        } catch {
            failIncoming("Annahme konnte nicht sicher gesendet werden.", transferID: transferID, code: .protocolError, sendError: false)
        }
    }

    private func sendFileAck(transferID: String, index: UInt32) {
        guard canSendFileData else { return }
        do {
            let envelope = try IOSFileMessageEncoder.ack(localPublicKey: try localPublicKey(), transferID: transferID, index: index)
            try bluetooth.sendAuthenticatedEnvelope(envelope)
        } catch {
            failIncoming("Bestätigung konnte nicht sicher gesendet werden.", transferID: transferID, code: .protocolError, sendError: false)
        }
    }

    private func sendFileComplete(transferID: String, sha256: String) {
        guard canSendFileData else { return }
        do {
            let envelope = try IOSFileMessageEncoder.complete(localPublicKey: try localPublicKey(), transferID: transferID, sha256: sha256)
            try bluetooth.sendAuthenticatedEnvelope(envelope)
        } catch {
            // The sender will time out and retry; the file is already verified.
            detailText = "Abschlussbestätigung konnte nicht gesendet werden."
        }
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

    private func sendFileError(transferID: String, code: IOSFileTransferErrorCode, message: String?) {
        guard canSendFileData else { return }
        do {
            let envelope = try IOSFileMessageEncoder.error(
                localPublicKey: try localPublicKey(),
                transferID: transferID,
                code: code,
                message: message
            )
            try bluetooth.sendAuthenticatedEnvelope(envelope)
        } catch {
            // Best effort; the peer also sees the timeout/disconnect.
        }
    }

    // MARK: - User actions

    func cancelTransfer() {
        // If only an incoming offer/transfer is active, handle that path.
        if activeJob == nil {
            if incomingOffer != nil || incomingReceiver != nil {
                cancelIncomingTransfer()
            } else {
                state = .cancelled
                detailText = "Kein aktiver Transfer."
            }
            return
        }
        let transferID = outgoingOffer?.transferID
        if let transferID, canSendOutgoingFileData {
            sendFileCancel(transferID: transferID)
        }
        if let offer = incomingOffer {
            sendFileCancel(transferID: offer.transferID)
            incomingReceiver?.discard()
            incomingReceiver = nil
            incomingOffer = nil
            incomingState = .cancelled
        }
        cancelSenderTimeout()
        connectionTimeoutTask?.cancel()
        connectionTimeoutTask = nil
        currentChunkSource?.close()
        currentChunkSource = nil
        outgoingMachine = nil
        outgoingOffer = nil
        currentItemIndex = nil
        currentChunkAcknowledgedBytes = 0
        let job = activeJob
        activeJob = nil
        selectedRoute = nil
        state = .cancelled
        errorMessage = nil
        canRetry = false
        detailText = "Transfer abgebrochen. Temporäre Übergabedaten wurden gelöscht."
        if let job {
            outboxStore?.deleteJob(transferId: job.manifest.transferId)
        }
        stateStore?.clear()
        bluetooth.stopScan()
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        finishLiveActivity(status: .cancelled, detail: "Transfer abgebrochen", keepVisibleFor: 2)
    }

    func retryTransfer() {
        guard let job = activeJob else { return }
        if isBrowserTarget {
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
            completedItemIDs = []
            transferredBytes = 0
            totalBytes = job.manifest.totalBytes
            buildItemProgress()
            detailText = "Erneuter Versuch: Warte auf die sichere Browser-Verbindung."
            updateBrowserConnectionState()
            return
        }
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
        peerName = nil
        buildItemProgress()
        transferredBytes = completedBytesExcludingCurrent()
        totalBytes = job.manifest.totalBytes
        if bluetooth.isTransportConnected || bluetooth.isNoiseAuthenticated || bluetooth.pendingPairingCode != nil {
            bluetooth.disconnect()
        }
        bluetooth.stopScan()
        beginScanForDevice(resetRoute: true)
    }

    func dismissFinishedTransfer() {
        guard activeJob == nil else { return }
        switch state {
        case .completed, .failed, .cancelled:
            state = .idle
            manifest = nil
            itemProgress = []
            completedItemIDs = []
            transferredBytes = 0
            totalBytes = 0
            peerName = nil
            detailText = nil
            errorMessage = nil
            canRetry = false
            selectedRoute = nil
            isBrowserTarget = false
        default:
            break
        }
    }

    func dismissIncomingResult() {
        switch incomingState {
        case .saved, .failed, .cancelled:
            incomingState = .idle
        default:
            break
        }
    }

    func handleCancelRequest(jobID: String) {
        guard !jobID.isEmpty else { return }
        if let manifest, manifest.transferId == jobID, activeJob != nil {
            cancelTransfer()
            return
        }
        if let offer = incomingOffer, offer.transferID == jobID {
            cancelIncomingTransfer()
            return
        }
        // Stale cancel requests for older jobs must never cancel a newer job.
    }

    private func consumePendingCancelIfNeeded() {
        if let jobID = TransferActivityCancelChannel.consumePendingCancel() {
            handleCancelRequest(jobID: jobID)
        }
    }

    // MARK: - Persistence helpers

    private func persistState(_ phase: PersistedTransferState.Phase, error: String? = nil) {
        guard let stateStore, let job = activeJob else { return }
        let snapshot = PersistedTransferState(
            jobTransferID: job.manifest.transferId,
            phase: phase,
            completedItemIDs: Array(completedItemIDs).sorted(),
            currentItemIndex: currentItemIndex ?? 0,
            bytesTransferred: min(max(0, transferredBytes), max(0, totalBytes)),
            totalBytes: max(0, totalBytes),
            peerName: peerName.map { sanitizedPeerName($0, fallback: "Ecosys-Gerät") },
            errorMessage: error ?? errorMessage
        )
        try? stateStore.save(snapshot)
    }

    // MARK: - UI progress helpers

    private func buildItemProgress(preservingActiveIndex: Int? = nil) {
        guard let manifest else {
            itemProgress = []
            return
        }
        itemProgress = manifest.items.enumerated().map { index, item in
            let itemState: TransferItemProgress.ItemState
            if completedItemIDs.contains(item.id) {
                itemState = .completed
            } else if let active = preservingActiveIndex, active == index {
                itemState = .active
            } else if let active = currentItemIndex, active == index, outgoingMachine != nil {
                itemState = .active
            } else {
                itemState = .pending
            }
            return TransferItemProgress(id: item.id, fileName: item.fileName, byteCount: item.byteCount, state: itemState)
        }
    }

    private func markItem(_ index: Int, _ state: TransferItemProgress.ItemState) {
        guard itemProgress.indices.contains(index) else { return }
        itemProgress[index].state = state
    }

    private func completedBytesExcludingCurrent() -> Int64 {
        guard let manifest else { return 0 }
        var sum: Int64 = 0
        for (index, item) in manifest.items.enumerated() where completedItemIDs.contains(item.id) {
            if currentItemIndex == index && outgoingMachine != nil { continue }
            sum += item.byteCount
        }
        return sum
    }

    private func sanitizedPeerName(_ raw: String, fallback: String = "Ecosys-iPhone") -> String {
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

    // MARK: - Live Activity helpers

    private func outgoingLiveState(
        status: TransferActivityStatus,
        detail: String?,
        canCancel: Bool = true,
        transferred: Int64? = nil,
        fileName: String? = nil,
        fullCompletion: Bool = false
    ) -> TransferActivityAttributes.ContentState {
        let total = max(0, totalBytes)
        let rawTransferred = transferred ?? transferredBytes
        let bytes = fullCompletion ? total : min(max(0, rawTransferred), total)
        let items = manifest?.items ?? []
        let currentIndex = fullCompletion ? max(0, items.count - 1) : (currentItemIndex ?? 0)
        let name = fileName ?? (currentFileName.isEmpty ? "Ecosys-Datei" : currentFileName)
        return TransferActivityAttributes.ContentState(
            status: status,
            peerName: peerName ?? "Ecosys-Gerät",
            fileName: name,
            transferredBytes: bytes,
            totalBytes: total,
            itemIndex: currentIndex,
            itemCount: max(1, items.count),
            detail: detail,
            canCancel: canCancel
        )
    }

    private func beginLiveActivity(jobID: String, status: TransferActivityStatus, detail: String?) {
        let content = outgoingLiveState(status: status, detail: detail, canCancel: true)
        liveJobID = jobID
        liveActivity.start(jobID: jobID, state: content)
    }

    private func updateLiveActivity(status: TransferActivityStatus, detail: String?, force: Bool = false) {
        guard let jobID = manifest?.transferId else { return }
        let content = outgoingLiveState(status: status, detail: detail, canCancel: true)
        if liveJobID == jobID {
            liveActivity.update(state: content, force: force)
        } else {
            liveJobID = jobID
            liveActivity.start(jobID: jobID, state: content)
        }
    }

    private func startIncomingLiveActivity(
        offer: IOSIncomingFileOffer,
        status: TransferActivityStatus,
        detail: String?,
        canCancel: Bool
    ) {
        let content = TransferActivityAttributes.ContentState(
            status: status,
            peerName: incomingSenderName,
            fileName: offer.fileName,
            transferredBytes: incomingReceivedBytes,
            totalBytes: Int64(offer.size),
            itemIndex: 0,
            itemCount: 1,
            detail: detail,
            canCancel: canCancel
        )
        liveJobID = offer.transferID
        liveActivity.start(jobID: offer.transferID, state: content)
    }

    private func updateIncomingLiveActivity(status: TransferActivityStatus, detail: String?) {
        guard let jobID = liveJobID else { return }
        let offer = incomingOffer
        let content = TransferActivityAttributes.ContentState(
            status: status,
            peerName: incomingSenderName,
            fileName: offer?.fileName ?? currentFileName,
            transferredBytes: incomingReceivedBytes,
            totalBytes: Int64(offer?.size ?? UInt64(max(0, totalBytes))),
            itemIndex: 0,
            itemCount: 1,
            detail: detail,
            canCancel: incomingOffer != nil
        )
        liveActivity.update(state: content, force: false)
    }

    private func finishLiveActivity(
        status: TransferActivityStatus,
        detail: String?,
        keepVisibleFor: TimeInterval?,
        incomingOfferOverride: IOSIncomingFileOffer? = nil,
        incomingBytesOverride: Int64? = nil
    ) {
        let total = max(0, totalBytes)
        let content: TransferActivityAttributes.ContentState
        if let offer = incomingOfferOverride ?? incomingOffer {
            content = TransferActivityAttributes.ContentState(
                status: status,
                peerName: incomingSenderName,
                fileName: offer.fileName,
                transferredBytes: incomingBytesOverride ?? incomingReceivedBytes,
                totalBytes: Int64(offer.size),
                itemIndex: 0,
                itemCount: 1,
                detail: detail,
                canCancel: false
            )
        } else {
            content = outgoingLiveState(
                status: status,
                detail: detail,
                canCancel: false,
                transferred: status == .completed ? total : transferredBytes,
                fullCompletion: status == .completed
            )
        }
        liveJobID = nil
        liveActivity.finish(state: content, keepVisibleFor: keepVisibleFor)
    }
}
