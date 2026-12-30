import Foundation
import CryptoKit

/// NFC token kinds. `pair` replaces the manual SAS comparison by a physical
/// tap, `send` is an explicit transfer trigger. The token never carries file
/// bytes; files always go over the existing Noise-authenticated transport.
enum NfcTokenKind: String, Sendable {
    case pair
    case send
}

/// Shared Ecosys NFC token (see docs/nfc-pairing.md).
///
/// Wire format (ASCII/UTF-8, 109 characters, six `|`-separated fields):
/// `ecosys-nfc/1|<kind>|<fp>|<sas>|<nonce>|<mac>`
///
/// - `fp`: first 8 bytes of the local Noise static public key as 16 lowercase hex chars
/// - `sas`: 8 decimal digits (`00000000` for `send`)
/// - `nonce`: 16 random bytes as 32 lowercase hex chars, new per NFC arming
/// - `mac`: first 16 bytes of HMAC-SHA256, 32 lowercase hex chars
///   key = UTF8("ecosys-nfc/1|mac|" + sas + "|" + fp)
///   msg = UTF8("ecosys-nfc/1|" + kind + "|" + fp + "|" + sas + "|" + nonce)
struct NfcToken: Equatable, Sendable {
    static let version = "ecosys-nfc/1"
    static let sendSAS = "00000000"

    let kind: NfcTokenKind
    let fingerprint: String
    let sas: String
    let nonceHex: String
    let macHex: String

    // MARK: - Format helpers

    static func isLowerHex(_ value: String, length: Int) -> Bool {
        guard value.utf8.count == length else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 48 && v <= 57) || (v >= 97 && v <= 102)
        }
    }

    static func isASCIIDigits(_ value: String, length: Int) -> Bool {
        guard value.utf8.count == length else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 48 && scalar.value <= 57
        }
    }

    /// Accepts the displayed form `"1234 5678"` or the compact form
    /// `"12345678"`. Returns exactly 8 ASCII digits, or nil.
    static func normalizedSAS(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let compact = trimmed.filter { $0 != " " }
        guard isASCIIDigits(compact, length: 8) else { return nil }
        return compact
    }

    /// Display form `"1234 5678"` for an 8-digit SAS. Returns the input
    /// unchanged when it cannot be normalized.
    static func formatSAS(_ raw: String) -> String {
        guard let digits = normalizedSAS(raw) else { return raw }
        return "\(digits.prefix(4)) \(digits.suffix(4))"
    }

    /// First 8 bytes of the 32-byte Noise static public key as lowercase hex.
    static func fingerprint(publicKey: Data) -> String {
        guard publicKey.count >= 8 else { return "" }
        return publicKey.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    static func randomNonceHex() -> String {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...255, using: &generator)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func macHex(kind: NfcTokenKind, fingerprint: String, sas: String, nonceHex: String) -> String {
        let key = SymmetricKey(data: Data("\(version)|mac|\(sas)|\(fingerprint)".utf8))
        let message = Data("\(version)|\(kind.rawValue)|\(fingerprint)|\(sas)|\(nonceHex)".utf8)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: key)
        return code.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison for equal-length hex strings.
    static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }

    // MARK: - Create / parse

    /// Builds the canonical token string. Returns an empty string when a field
    /// does not match the wire format; `parse` rejects empty input.
    static func make(kind: NfcTokenKind, fingerprint: String, sas: String, nonceHex: String) -> String {
        let normalizedSASValue: String
        if kind == .pair {
            guard let digits = normalizedSAS(sas) else { return "" }
            normalizedSASValue = digits
        } else {
            guard sas == sendSAS else { return "" }
            normalizedSASValue = sendSAS
        }
        guard isLowerHex(fingerprint, length: 16),
              isLowerHex(nonceHex, length: 32) else {
            return ""
        }
        let mac = macHex(kind: kind, fingerprint: fingerprint, sas: normalizedSASValue, nonceHex: nonceHex)
        guard isLowerHex(mac, length: 32) else { return "" }
        return "\(version)|\(kind.rawValue)|\(fingerprint)|\(normalizedSASValue)|\(nonceHex)|\(mac)"
    }

    /// Strict parser. Rejects wrong field count, wrong lengths, uppercase hex,
    /// non-ASCII input and a bad MAC. The caller still has to check the kind,
    /// the SAS for `pair` tokens and the replay cache.
    static func parse(_ raw: String) -> NfcToken? {
        guard raw.utf8.count == 109, raw.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) else {
            return nil
        }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 6 else { return nil }
        guard parts[0] == version else { return nil }
        guard let kind = NfcTokenKind(rawValue: parts[1]) else { return nil }
        let fingerprint = parts[2]
        let sas = parts[3]
        let nonceHex = parts[4]
        let macHex = parts[5]
        guard isLowerHex(fingerprint, length: 16),
              isLowerHex(nonceHex, length: 32),
              isLowerHex(macHex, length: 32) else {
            return nil
        }
        if kind == .pair {
            guard isASCIIDigits(sas, length: 8) else { return nil }
        } else {
            guard sas == sendSAS else { return nil }
        }
        let expected = NfcToken.macHex(kind: kind, fingerprint: fingerprint, sas: sas, nonceHex: nonceHex)
        guard constantTimeEquals(macHex, expected) else { return nil }
        return NfcToken(
            kind: kind,
            fingerprint: fingerprint,
            sas: sas,
            nonceHex: nonceHex,
            macHex: macHex
        )
    }
}

/// Bounded replay table for accepted peer nonces. A nonce is remembered for
/// five minutes; the table holds at most 256 entries and evicts the oldest.
final class NfcReplayCache {
    private let lock = NSLock()
    private var seen: [String: TimeInterval] = [:]
    private let window: TimeInterval
    private let maximumEntries: Int
    private let now: () -> TimeInterval

    init(
        window: TimeInterval = 300,
        maximumEntries: Int = 256,
        now: @escaping () -> TimeInterval = { Date().timeIntervalSince1970 }
    ) {
        self.window = window
        self.maximumEntries = max(1, maximumEntries)
        self.now = now
    }

    /// Returns true when the nonce is new and remembers it; false on replay.
    func accept(nonceHex: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let current = now()
        seen = seen.filter { current - $0.value < window && current >= $0.value }
        if seen[nonceHex] != nil {
            return false
        }
        if seen.count >= maximumEntries, let oldest = seen.min(by: { $0.value < $1.value }) {
            seen.removeValue(forKey: oldest.key)
        }
        seen[nonceHex] = current
        return true
    }

    func removeAll() {
        lock.lock()
        seen.removeAll()
        lock.unlock()
    }
}

/// ISO-DEP / HCE wire constants shared with Android and Windows
/// (see docs/nfc-pairing.md, "NFC wire protocol").
enum NfcApdu {
    static let aidHex = "F045434F5359534E4643"
    static let selectAID = Data([
        0x00, 0xA4, 0x04, 0x00, 0x0A,
        0xF0, 0x45, 0x43, 0x4F, 0x53, 0x59, 0x53, 0x4E, 0x46, 0x43,
    ])
    static let swSuccess: UInt16 = 0x9000
    static let swConditionsNotSatisfied: UInt16 = 0x6985
    static let swFileOrApplicationNotFound: UInt16 = 0x6A82

    /// `80 10 00 00 <Lc> <UTF8 token>`; returns empty Data for an invalid token
    /// length (the protocol token is 109 characters).
    static func exchangeAPDU(token: String) -> Data {
        let payload = Data(token.utf8)
        guard !payload.isEmpty, payload.count <= 255 else { return Data() }
        var apdu = Data([0x80, 0x10, 0x00, 0x00, UInt8(payload.count)])
        apdu.append(payload)
        return apdu
    }

    static func parseResponse(_ data: Data) -> (data: Data, sw1: UInt8, sw2: UInt8)? {
        guard data.count >= 2 else { return nil }
        let bytes = [UInt8](data)
        return (
            data: Data(bytes.dropLast(2)),
            sw1: bytes[bytes.count - 2],
            sw2: bytes[bytes.count - 1]
        )
    }

    static func statusWord(sw1: UInt8, sw2: UInt8) -> UInt16 {
        (UInt16(sw1) << 8) | UInt16(sw2)
    }
}
