import Combine
import Foundation
import UIKit

/// Main-app-only owner of the platform clipboard integration.
///
/// The Share Extension never creates this object. Clipboard text stays in memory
/// only; UserDefaults stores solely the set of authenticated peer device IDs
/// that the user explicitly allowed to share a text clipboard.
@MainActor
final class ClipboardCoordinator: ObservableObject {
    static let allowedPeersKey = "ecosys.clipboard.allowedPeerIDs.v1"

    private static let pollInterval: TimeInterval = 0.6
    private static let maxAllowedPeers = 128

    @Published private(set) var isSharingEnabled = false
    @Published private(set) var canConfigureSharing = false
    @Published private(set) var canSendNow = false
    @Published private(set) var statusText = "Mit einem gekoppelten Gerät verbinden, um Text zu teilen."
    @Published private(set) var eventText: String?
    @Published private(set) var errorText: String?

    private let bluetooth: BluetoothManager
    private let defaults: UserDefaults
    private let sync = ClipboardSyncState()
    private var allowedPeerIDs: Set<String>
    private var observedSessionID: UUID?
    private var observedPeerID: String?
    private var remoteEnabled = false
    private var remoteMaxChars = 0
    private var isActive = false
    private var pendingIncoming: ClipboardUpdate?
    /// One volatile retry after a transient automatic-send failure.
    private var pendingRetry: ClipboardUpdate?
    private var pollTimer: Timer?
    private var eventDismissTask: Task<Void, Never>?
    private var lastChangeCount: Int?
    private var cancellables = Set<AnyCancellable>()

    init(bluetooth: BluetoothManager, defaults: UserDefaults = .standard) {
        self.bluetooth = bluetooth
        self.defaults = defaults
        let stored = defaults.stringArray(forKey: Self.allowedPeersKey) ?? []
        self.allowedPeerIDs = Set(stored.filter(Self.isValidPeerID))

        bluetooth.onClipboardEnvelope = { [weak self] data in
            Task { @MainActor [weak self] in
                self?.handleEnvelope(data)
            }
        }

        Publishers.CombineLatest3(
            bluetooth.$authenticatedPeerDeviceID,
            bluetooth.$authenticatedSessionID,
            bluetooth.$areApplicationFramesReady
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] _, _, _ in
            Task { @MainActor [weak self] in
                self?.refreshFromBluetooth()
            }
        }
        .store(in: &cancellables)

        bluetooth.$authenticatedPeerName
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updatePublishedState()
                }
            }
            .store(in: &cancellables)

        refreshFromBluetooth()
    }

    deinit {
        pollTimer?.invalidate()
        eventDismissTask?.cancel()
    }

    /// Called by the main view when the scene becomes active or leaves the foreground.
    func setActive(_ active: Bool) {
        isActive = active
        if active {
            refreshFromBluetooth()
            lastChangeCount = UIPasteboard.general.changeCount
            if sync.enabled, currentPeerIsReady, let pending = pendingIncoming {
                pendingIncoming = nil
                applyIncoming(pending)
            }
            updatePolling()
        } else {
            pendingRetry = nil
            stopPolling()
        }
    }

    /// Persists explicit clipboard consent for the currently authenticated peer only.
    func setSharing(_ enabled: Bool) {
        refreshFromBluetooth()
        guard currentPeerIsReady, let peer = observedPeerID else {
            errorText = "Erst mit einem gekoppelten Gerät verbinden."
            updatePublishedState()
            return
        }
        if enabled {
            if !allowedPeerIDs.contains(peer), allowedPeerIDs.count >= Self.maxAllowedPeers {
                errorText = "Zu viele Geräte für die Zwischenablage freigegeben."
                updatePublishedState()
                return
            }
            allowedPeerIDs.insert(peer)
        } else {
            allowedPeerIDs.remove(peer)
        }
        persistAllowlist()
        sync.setEnabled(enabled)
        pendingRetry = nil
        if !enabled { pendingIncoming = nil }
        errorText = nil
        clearEventText()
        sendState(enabled)
        updatePublishedState()
        updatePolling()
    }

    /// Explicit user action: resend the current text clipboard even if it was sent before.
    func sendNow() {
        refreshFromBluetooth()
        guard currentPeerIsReady, let peer = observedPeerID,
              allowedPeerIDs.contains(peer), sync.enabled else {
            errorText = "Aktiviere zuerst „Zwischenablage teilen“ für dieses Gerät."
            updatePublishedState()
            return
        }
        guard remoteEnabled, remoteMaxChars > 0 else {
            errorText = "Das andere Gerät hat das Teilen der Zwischenablage nicht aktiviert."
            updatePublishedState()
            return
        }
        let pasteboard = UIPasteboard.general
        guard pasteboard.hasStrings, let text = pasteboard.string, !text.isEmpty else {
            errorText = "Keine Text-Zwischenablage vorhanden."
            updatePublishedState()
            return
        }
        guard ClipboardSyncState.create(text) != nil else {
            errorText = "Die Zwischenablage ist zu groß für die Übertragung."
            updatePublishedState()
            return
        }
        lastChangeCount = pasteboard.changeCount
        pendingRetry = nil
        sync.allowResend()
        guard let update = sync.outgoing(text) else {
            errorText = "Die Zwischenablage enthält keinen sendbaren Text."
            updatePublishedState()
            return
        }
        send(update, allowAutomaticRetry: false)
    }

    // MARK: - Session state

    private static func isValidPeerID(_ value: String) -> Bool {
        value.hasPrefix("noise-") && value.count <= 128
    }

    /// True only while the cached peer/session still equal the live authenticated session.
    private var currentPeerIsReady: Bool {
        guard let session = observedSessionID, let peer = observedPeerID else { return false }
        return bluetooth.canSend
            && bluetooth.authenticatedSessionID == session
            && bluetooth.authenticatedPeerDeviceID == peer
    }

    private func persistAllowlist() {
        defaults.set(allowedPeerIDs.sorted(), forKey: Self.allowedPeersKey)
    }

    /// Reconciles cached consent/remote state with the live Bluetooth session.
    /// Runs synchronously on the main actor; per-session state is dropped on any
    /// session or peer change so a stale consent cannot leak into a new session.
    private func refreshFromBluetooth() {
        let framesReady = bluetooth.canSend
        let session = framesReady ? bluetooth.authenticatedSessionID : nil
        let activePeer = framesReady ? bluetooth.authenticatedPeerDeviceID : nil

        if session != observedSessionID || activePeer != observedPeerID {
            if session != observedSessionID {
                errorText = nil
                clearEventText()
            }
            observedSessionID = session
            observedPeerID = nil
            remoteEnabled = false
            remoteMaxChars = 0
            pendingIncoming = nil
            pendingRetry = nil
            sync.setEnabled(false)
            stopPolling()

            if let session, let activePeer {
                observedPeerID = activePeer
                let allowed = allowedPeerIDs.contains(activePeer)
                sync.setEnabled(allowed)
                if allowed {
                    sendStateOnCurrentSession(true, session: session, peer: activePeer)
                }
            }
        }

        let sessionReady = framesReady && session != nil && activePeer != nil
        let currentlyAllowed = observedPeerID.map { allowedPeerIDs.contains($0) } ?? false
        let enabledNow = sessionReady && currentPeerIsReady && currentlyAllowed
        if sync.enabled != enabledNow {
            sync.setEnabled(enabledNow)
            if !enabledNow {
                pendingIncoming = nil
                pendingRetry = nil
                stopPolling()
            }
        }
        updatePublishedState()
        updatePolling()
    }

    private func updatePublishedState() {
        canConfigureSharing = currentPeerIsReady
        isSharingEnabled = canConfigureSharing && (observedPeerID.map { allowedPeerIDs.contains($0) } ?? false)

        let peerName = bluetooth.authenticatedPeerName ?? bluetooth.connectedName ?? "gekoppeltes Gerät"
        if !canConfigureSharing {
            statusText = "Mit einem gekoppelten Gerät verbinden, um Text zu teilen."
            canSendNow = false
        } else if !isSharingEnabled {
            statusText = "Mit \(peerName) · Teilen ist für dieses Gerät aus."
            canSendNow = false
        } else if !remoteEnabled || remoteMaxChars <= 0 {
            statusText = "Mit \(peerName) · warte auf Freigabe auf dem anderen Gerät."
            canSendNow = false
        } else {
            statusText = "Mit \(peerName) · beide Geräte teilen Text-Zwischenablage."
            canSendNow = true
        }
    }

    private func sendState(_ enabled: Bool) {
        refreshFromBluetooth()
        guard currentPeerIsReady, let session = observedSessionID, let peer = observedPeerID else { return }
        if enabled, !allowedPeerIDs.contains(peer) { return }
        sendStateOnCurrentSession(enabled, session: session, peer: peer)
    }

    /// Sends only if the captured peer and session are still the live encrypted
    /// session. Does not refresh, so it is safe to call from refreshFromBluetooth.
    private func sendStateOnCurrentSession(_ enabled: Bool, session: UUID, peer: String) {
        guard currentPeerIsReady,
              observedSessionID == session,
              observedPeerID == peer,
              bluetooth.authenticatedSessionID == session,
              bluetooth.authenticatedPeerDeviceID == peer
        else { return }
        do {
            try bluetooth.sendClipboardState(enabled: enabled, maxChars: ClipboardSyncState.maxChars)
        } catch {
            errorText = "Die Freigabe konnte nicht sicher gesendet werden."
            updatePublishedState()
        }
    }

    // MARK: - Incoming authenticated envelopes

    private func handleEnvelope(_ data: Data) {
        guard
            bluetooth.canSend,
            let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let kind = envelope["type"] as? String,
            let payload = envelope["payload"] as? [String: Any],
            let sender = envelope["sender"] as? String,
            Self.isValidPeerID(sender)
        else { return }

        // The first envelope of a fresh session may arrive before the Combine
        // observer has run. Reconcile synchronously so state and peer ID match.
        refreshFromBluetooth()
        guard currentPeerIsReady, let session = observedSessionID,
              observedPeerID == sender,
              bluetooth.authenticatedPeerDeviceID == sender,
              bluetooth.authenticatedSessionID == session
        else { return }

        switch kind {
        case "clipboard.state":
            // State carries no clipboard content. Remember it even before this
            // device enables sharing, so the later toggle has the remote status.
            guard
                let enabled = payload["enabled"] as? Bool,
                let maxChars = payload["maxChars"] as? Int,
                maxChars >= 0, maxChars <= ClipboardSyncState.maxChars
            else { return }
            remoteEnabled = enabled
            remoteMaxChars = enabled ? maxChars : 0
            errorText = nil
            updatePublishedState()
            updatePolling()
        case "clipboard.set":
            guard allowedPeerIDs.contains(sender), sync.enabled else { return }
            guard let format = payload["format"] as? String, format == ClipboardSyncState.format else { return }
            guard
                let text = payload["text"] as? String,
                let hash = payload["hash"] as? String,
                let bytes = payload["bytes"] as? Int
            else { return }
            guard let update = sync.incoming(text: text, hash: hash, bytes: bytes) else { return }
            pendingRetry = nil
            if isActive {
                applyIncoming(update)
            } else {
                // Volatile only: at most one pending value until the app is active again.
                pendingIncoming = update
            }
        default:
            break
        }
    }

    /// Writes a validated remote value only while the app is active. The resulting
    /// pasteboard change is recorded so polling does not echo it back.
    private func applyIncoming(_ update: ClipboardUpdate) {
        let pasteboard = UIPasteboard.general
        pasteboard.string = update.text
        lastChangeCount = pasteboard.changeCount
        pendingRetry = nil
        errorText = nil
        showReceivedNotice()
        updatePublishedState()
    }

    /// Short, content-free notice for a value actually written to the pasteboard.
    private static var receivedNoticeText: String {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("en") == true
            ? "Text received from clipboard"
            : "Text aus der Zwischenablage empfangen"
    }

    private func showReceivedNotice() {
        eventDismissTask?.cancel()
        eventText = Self.receivedNoticeText
        eventDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            self?.eventDismissTask = nil
            self?.eventText = nil
        }
    }

    private func clearEventText() {
        eventDismissTask?.cancel()
        eventDismissTask = nil
        eventText = nil
    }

    // MARK: - Local clipboard polling

    private func updatePolling() {
        let shouldPoll = isActive
            && currentPeerIsReady
            && sync.enabled
            && remoteEnabled
            && remoteMaxChars > 0
        if shouldPoll {
            startPollingIfNeeded()
        } else {
            stopPolling()
        }
    }

    private func startPollingIfNeeded() {
        guard pollTimer == nil else { return }
        if lastChangeCount == nil {
            lastChangeCount = UIPasteboard.general.changeCount
        }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pollPasteboard()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
        lastChangeCount = nil
    }

    private func pollPasteboard() {
        refreshFromBluetooth()
        guard
            isActive, currentPeerIsReady, sync.enabled,
            remoteEnabled, remoteMaxChars > 0
        else {
            stopPolling()
            return
        }
        if let retry = pendingRetry {
            pendingRetry = nil
            send(retry, allowAutomaticRetry: false)
            return
        }
        let pasteboard = UIPasteboard.general
        let changeCount = pasteboard.changeCount
        guard let previous = lastChangeCount else {
            lastChangeCount = changeCount
            return
        }
        guard changeCount != previous else { return }
        lastChangeCount = changeCount
        guard pasteboard.hasStrings, let text = pasteboard.string else { return }
        guard ClipboardSyncState.create(text) != nil else {
            errorText = "Die Zwischenablage ist zu groß für die Übertragung."
            updatePublishedState()
            return
        }
        guard let update = sync.outgoing(text) else { return }
        send(update, allowAutomaticRetry: true)
    }

    @discardableResult
    private func send(_ update: ClipboardUpdate, allowAutomaticRetry: Bool) -> Bool {
        refreshFromBluetooth()
        guard let session = observedSessionID, let peer = observedPeerID,
              allowedPeerIDs.contains(peer), sync.enabled, remoteEnabled,
              currentPeerIsReady,
              bluetooth.authenticatedSessionID == session,
              bluetooth.authenticatedPeerDeviceID == peer
        else {
            sync.sendFailed()
            pendingRetry = nil
            errorText = "Die sichere Sitzung ist nicht mehr aktiv."
            updatePublishedState()
            return false
        }
        guard update.text.unicodeScalars.count <= remoteMaxChars else {
            sync.sendFailed()
            pendingRetry = nil
            errorText = "Die Zwischenablage ist zu groß für dieses Gerät."
            updatePublishedState()
            return false
        }
        do {
            try bluetooth.sendClipboardSet(update.text)
            pendingRetry = nil
            errorText = nil
            updatePublishedState()
            return true
        } catch {
            // Clear only the sent marker so the next poll can retry once. A remote
            // value that was merely echoed locally stays suppressed.
            sync.sendFailed()
            pendingRetry = allowAutomaticRetry ? update : nil
            // Never include clipboard content in an error or log message.
            errorText = "Die Zwischenablage konnte nicht gesendet werden. Möglicherweise ist sie zu groß."
            updatePublishedState()
            return false
        }
    }
}
