import Foundation

/// Concrete cause for unavailable Core NFC. `NFCTagReaderSession.readingAvailable`
/// is also false when the app is signed without the NFC entitlement or when a
/// required Info.plist key is missing, so the UI must name the real cause
/// instead of blaming the device model.
enum NfcUnavailability: Equatable {
    case simulator
    case missingNFCReaderUsageDescription
    case missingISO7816SelectIdentifiers
    case notAvailable
    case sessionCreationFailed

    var message: String {
        switch self {
        case .simulator:
            return "NFC ist im Simulator nicht verfügbar. Bitte Ecosys auf einem iPhone installieren."
        case .missingNFCReaderUsageDescription:
            return "NFC ist nicht verfügbar: In der Info.plist fehlt der Schlüssel NFCReaderUsageDescription."
        case .missingISO7816SelectIdentifiers:
            return "NFC ist nicht verfügbar: In der Info.plist fehlt die Ecosys-AID \(NfcApdu.aidHex) unter com.apple.developer.nfc.readersession.iso7816.select-identifiers."
        case .notAvailable:
            return "NFC ist nicht verfügbar: Der App fehlt eventuell die NFC-Berechtigung im Signaturprofil (Entitlement com.apple.developer.nfc.readersession.formats mit TAG, Capability NFC Tag Reading). Sonst ist NFC auf diesem Gerät oder in den Systemeinstellungen eingeschränkt. Ecosys braucht ein iPhone mit Core NFC (iPhone 7 oder neuer). Signiere die App mit aktivierter NFC-Capability und installiere sie neu."
        case .sessionCreationFailed:
            return "NFC-Sitzung konnte nicht gestartet werden: NFC-Berechtigung oder Info.plist-Eintrag fehlt oder NFC ist gerade eingeschränkt."
        }
    }
}

/// Pure decision logic for the runtime availability diagnostics. It keeps the
/// CoreNFC call out so the rule is unit-testable.
enum NfcAvailabilityDiagnosis {
    static let usageDescriptionKey = "NFCReaderUsageDescription"
    static let selectIdentifiersKey = "com.apple.developer.nfc.readersession.iso7816.select-identifiers"

    /// Returns nil only when Core NFC reports `readingAvailable` and no
    /// configuration prerequisite is missing. Concrete causes win over the
    /// generic "not available" result because they are actionable.
    static func classify(
        isSimulator: Bool,
        readingAvailable: Bool,
        hasUsageDescription: Bool,
        hasSelectIdentifiers: Bool
    ) -> NfcUnavailability? {
        if isSimulator { return .simulator }
        if readingAvailable { return nil }
        if !hasUsageDescription { return .missingNFCReaderUsageDescription }
        if !hasSelectIdentifiers { return .missingISO7816SelectIdentifiers }
        return .notAvailable
    }
}
