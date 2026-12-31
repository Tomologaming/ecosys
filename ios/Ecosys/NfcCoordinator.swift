import Foundation
import Combine
import CoreNFC
import Security

/// Core NFC reader for explicit NFC actions in the main app.
///
/// iOS can only read ISO 7816 tags; it cannot emulate a card. An iPhone can
/// therefore confirm pairing or trigger a transfer against an Android phone
/// that runs Ecosys in NFC mode (Host Card Emulation). A Core NFC session is
/// started only after the user taps an NFC button in the UI, runs in the
/// foreground and ends after 60 seconds. Nothing runs in the background.
final class NfcCoordinator: NSObject, ObservableObject {
    @Published private(set) var isScanning = false
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?

    private var session: NFCTagReaderSession?
    private var expectedKind: NfcTokenKind?
    private var expectedSAS: String?
    private var localToken: String?
    private var onConfirmed: (() -> Void)?
    private var timeoutWorkItem: DispatchWorkItem?
    private var finished = false
    private let replayCache = NfcReplayCache()
    private let sessionTimeout: TimeInterval = 60

    deinit {
        timeoutWorkItem?.cancel()
    }

    // MARK: - Public API (explicit user actions only)

    /// Arms NFC to confirm the current SAS pairing. Only succeeds when the
    /// peer token carries the same `sasDigits` as the active pairing session.
    func scanForPairing(sasDigits: String, localFingerprint: String, onConfirmed: @escaping () -> Void) {
        guard let normalized = NfcToken.normalizedSAS(sasDigits) else {
            failBeforeStart("Der Sicherheitscode ist ungültig; NFC kann nicht gestartet werden.")
            return
        }
        startScan(kind: .pair, sas: normalized, localFingerprint: localFingerprint, onConfirmed: onConfirmed)
    }

    /// Arms NFC as a transfer trigger. The token carries the `send` kind and
    /// never confirms a SAS; the file flow still runs over the existing
    /// authenticated transport and keeps its consent step.
    func scanForSend(localFingerprint: String, onConfirmed: @escaping () -> Void) {
        startScan(kind: .send, sas: NfcToken.sendSAS, localFingerprint: localFingerprint, onConfirmed: onConfirmed)
    }

    func cancel() {
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        if isScanning {
            finished = true
            let active = session
            session = nil
            active?.invalidate()
            isScanning = false
            statusMessage = "NFC abgebrochen."
        }
        clearArming()
    }

    func clearMessages() {
        statusMessage = nil
        errorMessage = nil
    }

    func showError(_ message: String) {
        errorMessage = message
        statusMessage = nil
    }

    func setStatus(_ message: String) {
        statusMessage = message
        errorMessage = nil
    }

    // MARK: - Session lifecycle

    private func failBeforeStart(_ message: String) {
        errorMessage = message
        statusMessage = nil
    }

    private func startScan(
        kind: NfcTokenKind,
        sas: String,
        localFingerprint: String,
        onConfirmed: @escaping () -> Void
    ) {
        guard !isScanning else { return }
        errorMessage = nil
        statusMessage = nil
        if let unavailability = Self.currentUnavailability() {
            failBeforeStart(unavailability.message)
            return
        }
        guard NfcToken.isLowerHex(localFingerprint, length: 16) else {
            failBeforeStart("NFC kann nicht gestartet werden: Die lokale Geräte-ID ist nicht verfügbar.")
            return
        }
        let nonce = NfcToken.randomNonceHex()
        let token = NfcToken.make(kind: kind, fingerprint: localFingerprint, sas: sas, nonceHex: nonce)
        guard NfcToken.parse(token) != nil else {
            failBeforeStart("NFC-Token konnte nicht erzeugt werden.")
            return
        }

        expectedKind = kind
        expectedSAS = sas
        localToken = token
        self.onConfirmed = onConfirmed
        finished = false

        guard let reader = NFCTagReaderSession(pollingOption: [.iso14443], delegate: self, queue: .main) else {
            failBeforeStart(NfcUnavailability.sessionCreationFailed.message)
            return
        }
        reader.alertMessage = kind == .pair
            ? "Halte das iPhone an das Android-Gerät, um den Sicherheitscode per NFC zu bestätigen."
            : "Halte das iPhone an das Android-Gerät, das den NFC-Modus eingeschaltet hat."
        session = reader
        isScanning = true
        statusMessage = kind == .pair
            ? "NFC aktiv: Geräte aneinanderhalten, um den SAS-Code zu bestätigen."
            : "NFC aktiv: Geräte aneinanderhalten, um die Übertragung zu starten."
        reader.begin()

        let timeout = DispatchWorkItem { [weak self] in
            self?.failSession(reason: "NFC-Zeitüberschreitung. Bitte erneut versuchen.")
        }
        timeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + sessionTimeout, execute: timeout)
    }

    private func clearArming() {
        expectedKind = nil
        expectedSAS = nil
        localToken = nil
        onConfirmed = nil
    }

    private func finishSuccess(session activeSession: NFCTagReaderSession? = nil, message: String) {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        let callback = onConfirmed
        let target = activeSession ?? session
        clearArming()
        session = nil
        isScanning = false
        errorMessage = nil
        statusMessage = message
        target?.alertMessage = message
        target?.invalidate()
        if let callback {
            DispatchQueue.main.async {
                callback()
            }
        }
    }

    private func failSession(reason: String, session activeSession: NFCTagReaderSession? = nil) {
        guard !finished else { return }
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        clearArming()
        let target = activeSession ?? session
        session = nil
        isScanning = false
        statusMessage = nil
        errorMessage = reason
        target?.alertMessage = reason
        target?.invalidate(errorMessage: reason)
    }

    // MARK: - Token validation

    private func validatePeerToken(_ tokenString: String) -> String? {
        guard let kind = expectedKind else { return "NFC ist nicht aktiv." }
        guard let peer = NfcToken.parse(tokenString) else {
            return "NFC-Antwort ungültig (Format oder Prüfsumme stimmt nicht)."
        }
        guard peer.kind == kind else {
            return "NFC-Antwort hat den falschen Typ; die Aktion wurde nicht bestätigt."
        }
        if kind == .pair {
            guard let expected = expectedSAS, peer.sas == expected else {
                return "NFC-Bestätigung abgelehnt: Der Sicherheitscode stimmt nicht überein."
            }
        }
        guard replayCache.accept(nonceHex: peer.nonceHex) else {
            return "NFC-Antwort wurde bereits verwendet (Replay erkannt)."
        }
        return nil
    }
}

// MARK: - Availability diagnostics

extension NfcCoordinator {
    /// Checks the concrete runtime prerequisites for Core NFC so a missing
    /// entitlement or Info.plist key is reported as such instead of blaming
    /// the device model. Returns nil when NFC can be started.
    static func currentUnavailability() -> NfcUnavailability? {
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif
        return NfcAvailabilityDiagnosis.classify(
            isSimulator: isSimulator,
            readingAvailable: NFCTagReaderSession.readingAvailable,
            hasEntitlement: hasNFCEntitlement(),
            hasUsageDescription: hasNFCUsageDescription(),
            hasSelectIdentifiers: hasNFCAIDSelection()
        )
    }

    /// True only when the signed app carries the NFC tag-reading entitlement
    /// (`com.apple.developer.nfc.readersession.formats` with `TAG`). Built
    /// unsigned or with a profile without the NFC capability, this is false
    /// and Core NFC reports `readingAvailable == false`.
    private static func hasNFCEntitlement() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(
                  task,
                  NfcAvailabilityDiagnosis.entitlementKey as CFString,
                  nil
              ) else {
            return false
        }
        if let formats = value as? NSArray {
            return formats.contains { ($0 as? String) == "TAG" }
        }
        return false
    }

    private static func hasNFCUsageDescription() -> Bool {
        guard let value = Bundle.main.object(
            forInfoDictionaryKey: NfcAvailabilityDiagnosis.usageDescriptionKey
        ) as? String else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func hasNFCAIDSelection() -> Bool {
        guard let value = Bundle.main.object(
            forInfoDictionaryKey: NfcAvailabilityDiagnosis.selectIdentifiersKey
        ) as? [String] else {
            return false
        }
        let aid = NfcApdu.aidHex.uppercased()
        return value.contains { $0.uppercased() == aid }
    }
}

// MARK: - NFCTagReaderSessionDelegate

extension NfcCoordinator: NFCTagReaderSessionDelegate {
    func tagReaderSessionDidBecomeActive(_ session: NFCTagReaderSession) {
        // The system NFC sheet is visible; waiting for a tag.
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didInvalidateWithError error: Error) {
        guard !finished else { return }
        // Session ended without our success/failure path (user cancel, timeout,
        // system busy). Clear the armed action so no stale token stays around.
        finished = true
        timeoutWorkItem?.cancel()
        timeoutWorkItem = nil
        clearArming()
        self.session = nil
        isScanning = false
        if let nfcError = error as? NFCReaderError {
            switch nfcError.code {
            case .readerSessionInvalidationErrorUserCanceled:
                statusMessage = "NFC abgebrochen."
                errorMessage = nil
                return
            case .readerSessionInvalidationErrorSessionTimeout:
                statusMessage = nil
                errorMessage = "NFC-Zeitüberschreitung. Bitte erneut versuchen."
                return
            case .readerSessionInvalidationErrorSystemIsBusy:
                statusMessage = nil
                errorMessage = "NFC ist gerade belegt. Bitte kurz warten und erneut versuchen."
                return
            default:
                break
            }
        }
        statusMessage = nil
        errorMessage = "NFC wurde beendet: \(error.localizedDescription)"
    }

    func tagReaderSession(_ session: NFCTagReaderSession, didDetect tags: [NFCTag]) {
        guard !finished else { return }
        guard let first = tags.first else { return }
        if tags.count > 1 {
            session.alertMessage = "Mehrere NFC-Geräte erkannt. Bitte nur ein Gerät annähern."
            session.restartPolling()
            return
        }
        guard case .iso7816(let tag) = first else {
            failSession(reason: "Dieses NFC-Gerät wird nicht unterstützt. Ecosys braucht ein Android-Gerät mit NFC-Modus.", session: session)
            return
        }
        session.connect(to: first) { [weak self] error in
            guard let self else { return }
            if let error {
                self.failSession(reason: "NFC-Verbindung fehlgeschlagen: \(error.localizedDescription)", session: session)
                return
            }
            self.exchange(on: tag, session: session)
        }
    }
}

// MARK: - ISO 7816 exchange

private extension NfcCoordinator {
    func exchange(on tag: NFCISO7816Tag, session: NFCTagReaderSession) {
        guard !finished, let token = localToken else { return }
        guard let selectAPDU = NFCISO7816APDU(data: NfcApdu.selectAID) else {
            failSession(reason: "NFC-Protokoll konnte nicht vorbereitet werden.", session: session)
            return
        }
        tag.sendCommand(apdu: selectAPDU) { [weak self] _, sw1, sw2, error in
            guard let self else { return }
            if let error {
                self.failSession(reason: "NFC-Verbindung fehlgeschlagen: \(error.localizedDescription)", session: session)
                return
            }
            let selectStatus = NfcApdu.statusWord(sw1: sw1, sw2: sw2)
            if selectStatus == NfcApdu.swFileOrApplicationNotFound {
                self.failSession(reason: "Das andere Gerät hat den NFC-Modus nicht eingeschaltet.", session: session)
                return
            }
            guard selectStatus == NfcApdu.swSuccess else {
                self.failSession(reason: String(format: "NFC-Auswahl abgelehnt (Status %04X).", selectStatus), session: session)
                return
            }
            let exchangeData = NfcApdu.exchangeAPDU(token: token)
            guard !exchangeData.isEmpty, let exchangeAPDU = NFCISO7816APDU(data: exchangeData) else {
                self.failSession(reason: "NFC-Token konnte nicht gesendet werden.", session: session)
                return
            }
            tag.sendCommand(apdu: exchangeAPDU) { [weak self] responseData, rsw1, rsw2, receiveError in
                guard let self else { return }
                if let receiveError {
                    self.failSession(reason: "NFC-Austausch fehlgeschlagen: \(receiveError.localizedDescription)", session: session)
                    return
                }
                let status = NfcApdu.statusWord(sw1: rsw1, sw2: rsw2)
                if status == NfcApdu.swConditionsNotSatisfied {
                    self.failSession(reason: "NFC abgelehnt: Der Sicherheitscode passt nicht oder der NFC-Modus ist nicht richtig eingeschaltet.", session: session)
                    return
                }
                guard status == NfcApdu.swSuccess,
                      let tokenString = String(data: responseData, encoding: .utf8) else {
                    self.failSession(reason: String(format: "NFC-Antwort abgelehnt (Status %04X).", status), session: session)
                    return
                }
                if let validationError = self.validatePeerToken(tokenString) {
                    self.failSession(reason: validationError, session: session)
                    return
                }
                let kind = self.expectedKind
                self.finishSuccess(
                    session: session,
                    message: kind == .pair ? "Per NFC bestätigt." : "NFC bestätigt – Gerät erkannt."
                )
            }
        }
    }
}
