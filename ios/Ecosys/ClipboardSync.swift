import CryptoKit
import Foundation

/// A clipboard value that passed validation, with the fields `clipboard.set` carries.
struct ClipboardUpdate: Equatable {
    let text: String
    let hash: String
    let bytes: Int
}

/// Clipboard synchronisation rules shared by the main app and the unit tests.
/// This type has no UIKit, Bluetooth or UserDefaults dependency.
final class ClipboardSyncState {
    /// Largest text a single `clipboard.set` may carry (Unicode scalar values).
    static let maxChars = 65_536
    static let format = "text/plain"

    private var lastSentHash: String?
    private var lastAppliedHash: String?
    private var resendAllowed = false

    private(set) var enabled = false

    /// `sha256:` plus the first 16 lowercase hex characters of the UTF-8 SHA-256 digest.
    static func hashOf(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return "sha256:" + digest.prefix(8).map { String(format: "%02x", Int($0)) }.joined()
    }

    /// Builds an update, or nil when the text is empty or too large to send.
    static func create(_ text: String?) -> ClipboardUpdate? {
        guard let text, !text.isEmpty, text.unicodeScalars.count <= maxChars else { return nil }
        return ClipboardUpdate(text: text, hash: hashOf(text), bytes: text.utf8.count)
    }

    /// Validates an incoming payload. Returns nil when the content is empty, oversized,
    /// uses another format, or does not match the declared hash or byte length.
    /// A missing byte count (-1) skips the length check; the hash is always required.
    static func accept(
        text: String?,
        hash: String?,
        bytes: Int = -1,
        format: String = ClipboardSyncState.format
    ) -> ClipboardUpdate? {
        guard format == ClipboardSyncState.format, let hash, !hash.isEmpty else { return nil }
        guard let update = create(text) else { return nil }
        guard hash == update.hash else { return nil }
        if bytes >= 0, bytes != update.bytes { return nil }
        return update
    }

    /// Returns true when the state actually changed.
    @discardableResult
    func setEnabled(_ value: Bool) -> Bool {
        guard enabled != value else { return false }
        enabled = value
        lastSentHash = nil
        resendAllowed = false
        return true
    }

    /// Lets the explicit "send now" action push an unchanged value a second time,
    /// even when that value was last received from the peer.
    func allowResend() {
        lastSentHash = nil
        resendAllowed = true
    }

    /// Clears only the sent marker after a failed encrypted send so the next
    /// automatic poll can retry the same local value once.
    func sendFailed() {
        lastSentHash = nil
        resendAllowed = false
    }

    /// The update to send for the current local clipboard, or nil when sharing is off,
    /// the text is unusable, or the value is unchanged or an echo of a remote update.
    func outgoing(_ text: String?) -> ClipboardUpdate? {
        guard enabled, let update = Self.create(text) else { return nil }
        let isEcho = update.hash == lastAppliedHash
        if !resendAllowed {
            if update.hash == lastSentHash { return nil }
            if isEcho { return nil }
        }
        resendAllowed = false
        if !isEcho {
            // A newer local value ends the echo-suppression window for the old
            // remote value, so copying that old value again sends it normally.
            lastAppliedHash = nil
        }
        lastSentHash = update.hash
        return update
    }

    /// Accepts an incoming `clipboard.set`. Returns the update to put on the local
    /// clipboard, or nil when sharing is off or the payload is invalid.
    /// An accepted value is remembered as both applied and sent so the resulting
    /// clipboard change is not echoed back to the peer.
    func incoming(
        text: String?,
        hash: String?,
        bytes: Int = -1,
        format: String = ClipboardSyncState.format
    ) -> ClipboardUpdate? {
        guard enabled else { return nil }
        guard let update = Self.accept(text: text, hash: hash, bytes: bytes, format: format) else { return nil }
        lastAppliedHash = update.hash
        lastSentHash = update.hash
        resendAllowed = false
        return update
    }
}
