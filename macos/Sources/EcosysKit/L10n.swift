import Combine
import Foundation

/// Language selection for the macOS app. The default follows the system
/// preferred language (German for `de*`, English otherwise). Every user-facing
/// string lives in the two tables below so the app works offline in both
/// languages without resource bundles.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case de
    case en

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return L10n.shared.t("settings.languageSystem")
        case .de: return "Deutsch"
        case .en: return "English"
        }
    }
}

final class L10n: ObservableObject {
    static let shared = L10n()
    static let defaultsKey = "ecosys.language"

    @Published var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Self.defaultsKey) }
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: Self.defaultsKey) ?? AppLanguage.system.rawValue
        language = AppLanguage(rawValue: raw) ?? .system
    }

    var resolvedLanguage: String {
        switch language {
        case .de: return "de"
        case .en: return "en"
        case .system:
            let preferred = Locale.preferredLanguages.first ?? "en"
            return preferred.lowercased().hasPrefix("de") ? "de" : "en"
        }
    }

    func t(_ key: String) -> String {
        let table = resolvedLanguage == "de" ? Self.german : Self.english
        return table[key] ?? Self.english[key] ?? key
    }

    /// Replaces `{1}`, `{2}`, ... placeholders in the localized format string.
    func f(_ key: String, _ arguments: String...) -> String {
        var result = t(key)
        for (index, argument) in arguments.enumerated() {
            result = result.replacingOccurrences(of: "{\(index + 1)}", with: argument)
        }
        return result
    }

    // MARK: - English

    private static let english: [String: String] = [
        "common.cancel": "Cancel",
        "common.close": "Close",
        "common.remove": "Remove",
        "common.retry": "Retry",
        "common.chooseFolder": "Choose folder…",
        "common.showInFinder": "Show in Finder",
        "common.error": "Error",

        "sidebar.receive": "Receive",
        "sidebar.devices": "Devices",
        "sidebar.files": "Files",
        "sidebar.thisMac": "This Mac",
        "sidebar.listening": "Ready · port {1}",
        "sidebar.listenerUnavailable": "Receive unavailable",
        "sidebar.scan": "Search for devices",
        "sidebar.scanning": "Searching…",
        "sidebar.noDevices": "No devices found. Make sure both devices are on the same Wi-Fi and Ecosys is open on the other device.",
        "sidebar.rescan": "Search again",
        "sidebar.filesBadge": "Files to send",

        "toolbar.scan": "Scan",
        "toolbar.addFiles": "Add files",
        "toolbar.disconnect": "Disconnect",

        "receive.title": "Receive",
        "receive.subtitle": "This Mac is visible as an Ecosys device on the local network. Incoming files appear on the other device after the security code is confirmed on both sides.",
        "receive.ready": "Ready to receive on port {1}",
        "receive.unavailable": "Receive unavailable: {1}",
        "receive.deviceName": "Device name",
        "receive.deviceID": "Device ID",
        "receive.folder": "Save folder",
        "receive.folderHint": "Accepted files are written to private quarantine first and moved here only after the byte count and SHA-256 checksum match.",
        "receive.identityTitle": "Security",
        "receive.identityReady": "Noise identity is stored in the macOS Keychain (this Mac only).",
        "receive.identityMissing": "Noise identity unavailable: {1}",
        "receive.receivedTitle": "Received files",
        "receive.receivedEmpty": "No files received yet.",
        "receive.offerTitle": "Incoming file offer",
        "receive.offerDetail": "{1} wants to send “{2}” ({3}).",
        "receive.offerHint": "Nothing is written to disk before you accept. The file is verified with SHA-256 after the transfer and then saved to your receive folder.",
        "receive.accept": "Accept",
        "receive.decline": "Decline",
        "receive.receiving": "Receiving “{1}” · {2} of {3}",
        "receive.verifying": "Verifying “{1}” (SHA-256)…",
        "receive.saved": "Saved and verified: {1}",
        "receive.failed": "Receive failed: {1}",
        "receive.busy": "Another transfer is already active on this Mac.",

        "files.title": "Files",
        "files.queueTitle": "Files to send",
        "files.queueEmpty": "Drag files into this window or choose “Add files…”. Files up to 100 MiB are supported.",
        "files.dropHint": "Drop files to send",
        "files.addFiles": "Add files…",
        "files.clearQueue": "Clear list",
        "files.send": "Send to {1}",
        "files.sendNoDevice": "Select a device in the sidebar to send files.",
        "files.connectFirst": "If no secure connection exists, Ecosys connects and shows the security code for confirmation on both devices.",
        "files.sendOnDevice": "Send files",
        "files.preparing": "Preparing “{1}”…",
        "files.waitingOffer": "Waiting for {2} to accept “{1}”…",
        "files.sending": "Sending “{1}” · chunk {2} of {3}",
        "files.verifyingOut": "Waiting for the recipient’s SHA-256 confirmation for “{1}”…",
        "files.completed": "“{1}” was confirmed by the recipient (SHA-256 verified).",
        "files.failed": "Transfer failed: {1}",
        "files.cancelled": "Transfer cancelled: {1}",
        "files.transfersTitle": "Transfers",
        "files.transfersEmpty": "No transfers yet.",
        "files.cancelTransfer": "Cancel transfer",
        "files.limitExceeded": "“{1}” is larger than the 100 MiB limit.",
        "files.invalidName": "The file name “{1}” is not supported by the protocol.",
        "files.notRegularFile": "“{1}” is not a regular file.",
        "files.unreadable": "“{1}” cannot be read.",
        "files.transferInProgress": "A transfer is already running. Wait for it to finish or cancel it first.",

        "device.title": "Device",
        "device.connect": "Connect",
        "device.disconnect": "Disconnect",
        "device.sendFiles": "Send files ({1})",
        "device.status": "Status",
        "device.platform": "Platform",
        "device.address": "Address",
        "device.port": "Port",
        "device.idle": "Not connected",
        "device.connecting": "Connecting to {1}…",
        "device.handshaking": "Secure Noise XX handshake running…",
        "device.pairing": "Compare the security code on both devices.",
        "device.authenticating": "Both sides confirmed. Authorizing the encrypted session…",
        "device.authenticated": "Securely connected to {1}",
        "device.authenticatedHint": "Noise XX authenticated. Files are sent end-to-end encrypted and verified with SHA-256.",
        "device.closed": "Connection closed: {1}",
        "device.unknownPlatform": "unknown",
        "device.pinnedHint": "Previously confirmed device (Noise key is pinned). The security code is still shown and must be confirmed on both sides.",
        "device.sendHint": "Files are queued under “Files”. Sending starts after the security code is confirmed on both sides.",

        "pairing.title": "Confirm security code",
        "pairing.device": "Device: {1}",
        "pairing.codeLabel": "SAS code",
        "pairing.instruction": "Check that the other device shows exactly the same code. Confirm only if both codes match. Never confirm a code you did not see on the other device.",
        "pairing.confirm": "Code matches – confirm",
        "pairing.reject": "Reject",
        "pairing.waiting": "Waiting for confirmation on the other device…",
        "pairing.localConfirmed": "Your device confirmed. The transfer starts only after the other device also confirms.",
        "pairing.remoteConfirmed": "The other device confirmed. Confirm here too.",
        "pairing.note": "The code is derived from the Noise XX handshake. No file data is exchanged before both devices have sent an encrypted confirmation.",

        "settings.title": "Settings",
        "settings.general": "General",
        "settings.deviceName": "Device name",
        "settings.deviceNameHint": "Shown to other devices during local network discovery. Not an identity.",
        "settings.language": "Language",
        "settings.languageSystem": "System language",
        "settings.receiveFolder": "Receive folder",
        "settings.security": "Security",
        "settings.securityInfo": "The Noise identity and pinned device keys are stored in the macOS Keychain (this Mac only). Private keys are never shown, logged or transmitted. Every connection requires the visible SAS code to be confirmed on both sides.",
        "settings.network": "Network",
        "settings.networkInfo": "Ecosys listens on TCP port 53318 in the local network. Device discovery is a small unauthenticated probe; every real connection then authenticates with Noise XX and the SAS code. macOS may ask for local network permission on first launch.",

        "error.busy": "The other device is already running a transfer.",
        "error.declined": "The other device declined the transfer.",
        "error.cancelled": "The transfer was cancelled.",
        "error.no_space": "The other device does not have enough free space.",
        "error.io_failure": "The file could not be stored safely on the other device.",
        "error.invalid_transfer": "The transfer ID is invalid or does not belong to this transfer.",
        "error.invalid_chunk": "A data chunk was invalid or out of order. The partial file was deleted.",
        "error.hash_mismatch": "The SHA-256 checksum does not match. The file was not saved.",
        "error.size_mismatch": "The file size does not match the offer.",
        "error.timeout": "The transfer timed out.",
        "error.protocol_error": "The other device violated the transfer protocol.",
        "error.unsupported": "The other device does not support secure file transfer.",
        "error.connection_lost": "The connection was closed.",
        "error.invalid_offer": "The file offer is invalid.",
        "error.unknown": "Unknown transfer error.",

        "session.peerRejected": "The other device rejected or invalidated the security code confirmation. The connection was closed.",
        "session.invalidFrame": "Authenticated frame rejected: {1}",
        "session.unexpectedData": "Unexpected data without an active handshake. Connection closed.",
        "session.handshakeFailed": "Noise XX handshake failed: {1}",
        "session.handshakeTimeout": "Noise XX handshake timed out. Please connect again.",
        "session.pairingTimeout": "Security code confirmation timed out. Please connect again.",
        "session.connectTimeout": "Connection attempt timed out.",
        "session.tooManyAttempts": "Too many pairing attempts with this device. Please wait ten minutes.",
        "session.busy": "Connection rejected: another device is already connected.",
        "session.notAuthenticated": "Not connected to an authenticated device.",
        "session.identityUnavailable": "Noise identity is not available: {1}",
        "session.invalidMessage": "Invalid file message received. The secure session was closed.",

        "menu.file.addFiles": "Add Files…",
        "menu.file.chooseFolder": "Choose Receive Folder…",
        "menu.device.scan": "Search for Devices",
        "menu.device.disconnect": "Disconnect"
    ]

    // MARK: - German

    private static let german: [String: String] = [
        "common.cancel": "Abbrechen",
        "common.close": "Schließen",
        "common.remove": "Entfernen",
        "common.retry": "Erneut versuchen",
        "common.chooseFolder": "Ordner wählen…",
        "common.showInFinder": "Im Finder zeigen",
        "common.error": "Fehler",

        "sidebar.receive": "Empfangen",
        "sidebar.devices": "Geräte",
        "sidebar.files": "Dateien",
        "sidebar.thisMac": "Dieser Mac",
        "sidebar.listening": "Empfangsbereit · Port {1}",
        "sidebar.listenerUnavailable": "Empfang nicht verfügbar",
        "sidebar.scan": "Nach Geräten suchen",
        "sidebar.scanning": "Suche läuft…",
        "sidebar.noDevices": "Keine Geräte gefunden. Prüfe, ob beide Geräte im selben WLAN sind und Ecosys auf dem anderen Gerät geöffnet ist.",
        "sidebar.rescan": "Erneut suchen",
        "sidebar.filesBadge": "Sendedateien",

        "toolbar.scan": "Suchen",
        "toolbar.addFiles": "Dateien hinzufügen",
        "toolbar.disconnect": "Trennen",

        "receive.title": "Empfangen",
        "receive.subtitle": "Dieser Mac ist im lokalen Netz als Ecosys-Gerät sichtbar. Eingehende Dateien erscheinen auf dem anderen Gerät, nachdem der Sicherheitscode auf beiden Seiten bestätigt wurde.",
        "receive.ready": "Empfangsbereit auf Port {1}",
        "receive.unavailable": "Empfang nicht verfügbar: {1}",
        "receive.deviceName": "Gerätename",
        "receive.deviceID": "Geräte-ID",
        "receive.folder": "Zielordner",
        "receive.folderHint": "Angenommene Dateien landen zuerst in einer privaten Quarantäne und werden erst hierher verschoben, wenn Bytezahl und SHA-256-Prüfsumme übereinstimmen.",
        "receive.identityTitle": "Sicherheit",
        "receive.identityReady": "Die Noise-Identität liegt im macOS-Schlüsselbund (nur auf diesem Mac).",
        "receive.identityMissing": "Noise-Identität nicht verfügbar: {1}",
        "receive.receivedTitle": "Empfangene Dateien",
        "receive.receivedEmpty": "Noch keine Dateien empfangen.",
        "receive.offerTitle": "Eingehendes Dateiangebot",
        "receive.offerDetail": "{1} möchte „{2}“ ({3}) senden.",
        "receive.offerHint": "Vor deiner Zustimmung wird nichts auf die Festplatte geschrieben. Die Datei wird nach der Übertragung per SHA-256 geprüft und dann in deinem Empfangsordner gespeichert.",
        "receive.accept": "Annehmen",
        "receive.decline": "Ablehnen",
        "receive.receiving": "Empfange „{1}“ · {2} von {3}",
        "receive.verifying": "„{1}“ wird geprüft (SHA-256)…",
        "receive.saved": "Gespeichert und geprüft: {1}",
        "receive.failed": "Empfang fehlgeschlagen: {1}",
        "receive.busy": "Auf diesem Mac läuft bereits eine Übertragung.",

        "files.title": "Dateien",
        "files.queueTitle": "Sendedateien",
        "files.queueEmpty": "Ziehe Dateien in dieses Fenster oder wähle „Dateien hinzufügen…“. Dateien bis 100 MiB werden unterstützt.",
        "files.dropHint": "Dateien zum Senden hier ablegen",
        "files.addFiles": "Dateien hinzufügen…",
        "files.clearQueue": "Liste leeren",
        "files.send": "An {1} senden",
        "files.sendNoDevice": "Wähle links in der Seitenleiste ein Gerät aus, um zu senden.",
        "files.connectFirst": "Besteht noch keine sichere Verbindung, stellt Ecosys sie her und zeigt den Sicherheitscode zur Bestätigung auf beiden Geräten.",
        "files.sendOnDevice": "Dateien senden",
        "files.preparing": "„{1}“ wird vorbereitet…",
        "files.waitingOffer": "Warte auf Annahme von „{1}“ durch {2}…",
        "files.sending": "Sende „{1}“ · Block {2} von {3}",
        "files.verifyingOut": "Warte auf die SHA-256-Abschlussbestätigung des Empfängers für „{1}“…",
        "files.completed": "„{1}“ wurde vom Empfänger bestätigt (SHA-256 geprüft).",
        "files.failed": "Übertragung fehlgeschlagen: {1}",
        "files.cancelled": "Übertragung abgebrochen: {1}",
        "files.transfersTitle": "Übertragungen",
        "files.transfersEmpty": "Noch keine Übertragungen.",
        "files.cancelTransfer": "Übertragung abbrechen",
        "files.limitExceeded": "„{1}“ ist größer als das Limit von 100 MiB.",
        "files.invalidName": "Der Dateiname „{1}“ wird vom Protokoll nicht unterstützt.",
        "files.notRegularFile": "„{1}“ ist keine reguläre Datei.",
        "files.unreadable": "„{1}“ kann nicht gelesen werden.",
        "files.transferInProgress": "Es läuft bereits eine Übertragung. Warte, bis sie fertig ist, oder brich sie zuerst ab.",

        "device.title": "Gerät",
        "device.connect": "Verbinden",
        "device.disconnect": "Trennen",
        "device.sendFiles": "Dateien senden ({1})",
        "device.status": "Status",
        "device.platform": "Plattform",
        "device.address": "Adresse",
        "device.port": "Port",
        "device.idle": "Nicht verbunden",
        "device.connecting": "Verbinde mit {1}…",
        "device.handshaking": "Sichere Noise-XX-Aushandlung läuft…",
        "device.pairing": "Vergleiche den Sicherheitscode auf beiden Geräten.",
        "device.authenticating": "Beide Seiten haben bestätigt. Verschlüsselte Sitzung wird freigeschaltet…",
        "device.authenticated": "Sicher verbunden mit {1}",
        "device.authenticatedHint": "Noise XX authentifiziert. Dateien werden Ende-zu-Ende verschlüsselt übertragen und per SHA-256 geprüft.",
        "device.closed": "Verbindung getrennt: {1}",
        "device.unknownPlatform": "unbekannt",
        "device.pinnedHint": "Bereits früher bestätigtes Gerät (Noise-Schlüssel ist gespeichert). Der Sicherheitscode wird trotzdem angezeigt und muss auf beiden Seiten bestätigt werden.",
        "device.sendHint": "Dateien werden unter „Dateien“ ausgewählt. Das Senden startet, nachdem der Sicherheitscode auf beiden Seiten bestätigt wurde.",

        "pairing.title": "Sicherheitscode bestätigen",
        "pairing.device": "Gerät: {1}",
        "pairing.codeLabel": "SAS-Code",
        "pairing.instruction": "Prüfe, ob auf dem anderen Gerät genau derselbe Code angezeigt wird. Bestätige nur, wenn beide Codes übereinstimmen. Bestätige nie einen Code, den du auf dem anderen Gerät nicht gesehen hast.",
        "pairing.confirm": "Code stimmt – bestätigen",
        "pairing.reject": "Ablehnen",
        "pairing.waiting": "Warte auf die Bestätigung auf dem anderen Gerät…",
        "pairing.localConfirmed": "Dein Gerät hat bestätigt. Die Übertragung startet erst, wenn auch das andere Gerät bestätigt.",
        "pairing.remoteConfirmed": "Das andere Gerät hat bestätigt. Bestätige jetzt auch hier.",
        "pairing.note": "Der Code wird aus dem Noise-XX-Handshake abgeleitet. Erst nachdem beide Geräte eine verschlüsselte Bestätigung gesendet haben, werden Dateidaten akzeptiert.",

        "settings.title": "Einstellungen",
        "settings.general": "Allgemein",
        "settings.deviceName": "Gerätename",
        "settings.deviceNameHint": "Wird anderen Geräten bei der Suche im lokalen Netz angezeigt. Keine Identität.",
        "settings.language": "Sprache",
        "settings.languageSystem": "Systemsprache",
        "settings.receiveFolder": "Empfangsordner",
        "settings.security": "Sicherheit",
        "settings.securityInfo": "Die Noise-Identität und gespeicherte Geräteschlüssel liegen im macOS-Schlüsselbund (nur auf diesem Mac). Private Schlüssel werden nie angezeigt, protokolliert oder übertragen. Jede Verbindung erfordert den sichtbaren SAS-Code, der auf beiden Seiten bestätigt werden muss.",
        "settings.network": "Netzwerk",
        "settings.networkInfo": "Ecosys lauscht auf TCP-Port 53318 im lokalen Netz. Die Gerätesuche ist ein kleiner unauthentifizierter Probe; jede echte Verbindung authentifiziert sich danach über Noise XX und den SAS-Code. macOS kann beim ersten Start die Berechtigung für das lokale Netzwerk abfragen.",

        "error.busy": "Auf dem anderen Gerät läuft bereits eine Übertragung.",
        "error.declined": "Das andere Gerät hat die Übertragung abgelehnt.",
        "error.cancelled": "Die Übertragung wurde abgebrochen.",
        "error.no_space": "Auf dem anderen Gerät ist nicht genügend Speicherplatz frei.",
        "error.io_failure": "Die Datei konnte auf dem anderen Gerät nicht sicher gespeichert werden.",
        "error.invalid_transfer": "Die Transfer-ID ist ungültig oder gehört nicht zu dieser Übertragung.",
        "error.invalid_chunk": "Ein Datenblock war ungültig oder nicht in der richtigen Reihenfolge. Die unvollständige Datei wurde gelöscht.",
        "error.hash_mismatch": "Die SHA-256-Prüfsumme stimmt nicht überein. Die Datei wurde nicht gespeichert.",
        "error.size_mismatch": "Die Dateigröße stimmt nicht mit dem Angebot überein.",
        "error.timeout": "Die Übertragung hat das Zeitlimit überschritten.",
        "error.protocol_error": "Die Gegenstelle hat gegen das Übertragungsprotokoll verstoßen.",
        "error.unsupported": "Die Gegenstelle unterstützt die sichere Dateiübertragung nicht.",
        "error.connection_lost": "Die Verbindung wurde getrennt.",
        "error.invalid_offer": "Das Dateiangebot ist ungültig.",
        "error.unknown": "Unbekannter Übertragungsfehler.",

        "session.peerRejected": "Das andere Gerät hat die Bestätigung des Sicherheitscodes abgelehnt oder ungültig gemacht. Die Verbindung wurde getrennt.",
        "session.invalidFrame": "Authentifizierter Frame abgelehnt: {1}",
        "session.unexpectedData": "Unerwartete Daten ohne aktive Aushandlung. Verbindung wurde getrennt.",
        "session.handshakeFailed": "Noise-XX-Handshake fehlgeschlagen: {1}",
        "session.handshakeTimeout": "Noise-XX-Handshake abgelaufen. Bitte erneut verbinden.",
        "session.pairingTimeout": "Bestätigung des Sicherheitscodes abgelaufen. Bitte erneut verbinden.",
        "session.connectTimeout": "Verbindungsaufbau hat das Zeitlimit überschritten.",
        "session.tooManyAttempts": "Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten.",
        "session.busy": "Verbindung abgelehnt: Es ist bereits ein anderes Gerät verbunden.",
        "session.notAuthenticated": "Keine authentifizierte Verbindung zu einem Gerät.",
        "session.identityUnavailable": "Noise-Identität nicht verfügbar: {1}",
        "session.invalidMessage": "Ungültige Datei-Nachricht empfangen. Die sichere Sitzung wurde geschlossen.",

        "menu.file.addFiles": "Dateien hinzufügen…",
        "menu.file.chooseFolder": "Empfangsordner wählen…",
        "menu.device.scan": "Nach Geräten suchen",
        "menu.device.disconnect": "Verbindung trennen"
    ]
}
