import Foundation

/// Concrete cause for unavailable Core NFC. `NFCTagReaderSession.readingAvailable`
/// is also false when the app is signed without the NFC entitlement or when a
/// required Info.plist key is missing, so the UI must name the real cause
/// instead of blaming the device model.
enum NfcUnavailability: Equatable {
    case simulator
    case missingNFCReaderUsageDescription
    case missingISO7816SelectIdentifiers
    case missingEntitlement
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
        case .missingEntitlement:
            return "NFC ist nicht verfügbar: Der App fehlt die NFC-Berechtigung (Entitlement com.apple.developer.nfc.readersession.formats mit TAG). Die App muss mit aktivierter NFC-Capability (NFC Tag Reading) im Provisioning-Profil signiert und neu installiert werden."
        case .notAvailable:
            return "NFC ist auf diesem Gerät nicht verfügbar oder in den Systemeinstellungen eingeschränkt. Ecosys braucht ein iPhone mit Core NFC (iPhone 7 oder neuer)."
        case .sessionCreationFailed:
            return "NFC-Sitzung konnte nicht gestartet werden: NFC-Berechtigung oder Info.plist-Eintrag fehlt oder NFC ist gerade eingeschränkt."
        }
    }
}

/// Pure decision logic for the runtime availability diagnostics. It keeps the
/// CoreNFC call out so the rule is unit-testable.
enum NfcAvailabilityDiagnosis {
    static let entitlementKey = "com.apple.developer.nfc.readersession.formats"
    static let usageDescriptionKey = "NFCReaderUsageDescription"
    static let selectIdentifiersKey = "com.apple.developer.nfc.readersession.iso7816.select-identifiers"

    /// Returns nil only when Core NFC reports `readingAvailable` and no
    /// configuration prerequisite is missing. Concrete causes win over the
    /// generic "not available" result because they are actionable.
    static func classify(
        isSimulator: Bool,
        readingAvailable: Bool,
        hasEntitlement: Bool,
        hasUsageDescription: Bool,
        hasSelectIdentifiers: Bool
    ) -> NfcUnavailability? {
        if isSimulator { return .simulator }
        if readingAvailable { return nil }
        if !hasEntitlement { return .missingEntitlement }
        if !hasUsageDescription { return .missingNFCReaderUsageDescription }
        if !hasSelectIdentifiers { return .missingISO7816SelectIdentifiers }
        return .notAvailable
    }
}
