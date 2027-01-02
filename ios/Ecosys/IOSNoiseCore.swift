import Combine
import CryptoKit
import Foundation
import Security

enum IOSNoiseError: Error, LocalizedError {
    case keychain(OSStatus)
    case invalidIdentity
    case incompatibleCore
    case coreFailure(Int32)
    case missingHandle
    case invalidBuffer
    case tooManyTrustedPeers

    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            return "Keychain-Fehler (\(status))."
        case .invalidIdentity:
            return "Die gespeicherte Noise-Identität ist ungültig."
        case .incompatibleCore:
            return "Die Rust-Sicherheitsbibliothek hat eine inkompatible ABI-Version."
        case .coreFailure(let status):
            return "Der Rust-Sicherheitskern hat den Vorgang abgelehnt (\(status))."
        case .missingHandle:
            return "Der Sicherheitsvorgang ist nicht mehr aktiv."
        case .invalidBuffer:
            return "Der Sicherheitskern hat einen ungültigen Datenpuffer geliefert."
        case .tooManyTrustedPeers:
            return "Es sind mehr als 128 kryptografisch bestätigte Geräte gespeichert."
        }
    }
}

enum IOSNoiseRole: UInt32 {
    case initiator = 0
    case responder = 1
}

/// In-memory throttle for repeated pairing attempts. The transport identifier is
/// only a rate-limit key (it is not an authenticated identity or trust pin).
/// Five attempts per peer per ten minutes are allowed; stale entries are pruned
/// and the table is bounded so arbitrary peer identifiers cannot grow memory use.
final class IOSPairingAttemptLimiter {
    private let lock = NSLock()
    private var attempts: [String: [TimeInterval]] = [:]
    private var transportSteps: [String: TimeInterval] = [:]
    private let maximumPeers = 256
    private let maximumAttempts = 5
    private let window: TimeInterval = 10 * 60

    func tryAcquire(peerID: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let key = normalizedKey(peerID)
        guard !key.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }
        return acquireLocked(key: key, now: now)
    }

    /// Counts the transport-internal steps of one connection (for example a
    /// GATT subscription followed by an L2CAP channel open within seconds) as
    /// one pairing attempt. Without this, a single connection that opens L2CAP
    /// and then subscribes to GATT consumes two of the five attempts per peer
    /// and the next L2CAP open is rejected. A step after `dedupeWindow` is a
    /// new attempt and is limited like any other.
    func tryAcquireTransportStep(
        peerID: String,
        dedupeWindow: TimeInterval,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> Bool {
        let key = normalizedKey(peerID)
        guard !key.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }

        if dedupeWindow > 0, let last = transportSteps[key], now >= last, now - last < dedupeWindow {
            return true
        }
        guard acquireLocked(key: key, now: now) else { return false }
        if transportSteps.count >= maximumPeers, transportSteps[key] == nil {
            let keepWindow = max(dedupeWindow, window)
            transportSteps = transportSteps.filter { now - $0.value < keepWindow }
        }
        transportSteps[key] = now
        return true
    }

    private func normalizedKey(_ peerID: String) -> String {
        peerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func acquireLocked(key: String, now: TimeInterval) -> Bool {
        let cutoff = now - window
        for existingKey in Array(attempts.keys) {
            let recent = (attempts[existingKey] ?? []).filter { $0 > cutoff }
            if recent.isEmpty {
                attempts.removeValue(forKey: existingKey)
            } else {
                attempts[existingKey] = recent
            }
        }

        guard attempts[key] != nil || attempts.count < maximumPeers else {
            return false
        }
        var recent = attempts[key] ?? []
        guard recent.count < maximumAttempts else {
            return false
        }
        recent.append(now)
        attempts[key] = recent
        return true
    }
}

/// Skips the interactive SAS comparison only when the remote static key is a
/// stored pin from an earlier, explicitly confirmed pairing AND that pairing
/// was verified recently (15 minutes by default). A Bluetooth identifier or a
/// "seen recently" entry without a stored key never skips SAS.
enum IOSNoiseTrustPolicy {
    static let recentVerificationWindowSeconds: TimeInterval = 15 * 60

    static func canSkipSAS(
        isPinned: Bool,
        lastVerifiedAtMillis: Int64?,
        nowMillis: Int64,
        windowSeconds: TimeInterval = recentVerificationWindowSeconds
    ) -> Bool {
        guard isPinned, let lastVerifiedAtMillis, windowSeconds > 0 else { return false }
        let elapsedMillis = nowMillis - lastVerifiedAtMillis
        guard elapsedMillis >= 0 else { return false }
        let windowMillis = Int64(windowSeconds * 1000)
        return elapsedMillis <= windowMillis
    }
}

/// Local, bounded record of when a pinned remote Noise key was last verified
/// by a completed handshake. This only controls whether SAS can be skipped for
/// an already pinned key; it is not a trust anchor and never pins a key. The
/// Keychain pin remains the cryptographic decision.
final class IOSNoiseTrustRecencyStore {
    private let defaults: UserDefaults
    private let storageKey = "com.tomologaming.ecosys.noise.trust-recent.v1"
    private let maxEntries = 128

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func lastVerifiedMillis(for publicKey: Data) -> Int64? {
        guard publicKey.count == 32 else { return nil }
        return load()[hex(publicKey)]
    }

    func recordVerified(
        _ publicKey: Data,
        atMillis: Int64 = Int64((Date().timeIntervalSince1970 * 1000).rounded())
    ) {
        guard publicKey.count == 32 else { return }
        var map = load()
        map[hex(publicKey)] = atMillis
        if map.count > maxEntries {
            let newest = map.sorted { $0.value > $1.value }.prefix(maxEntries)
            map = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
        }
        defaults.set(map, forKey: storageKey)
    }

    func reset() {
        defaults.removeObject(forKey: storageKey)
    }

    private func load() -> [String: Int64] {
        guard let raw = defaults.dictionary(forKey: storageKey) else { return [:] }
        var result: [String: Int64] = [:]
        for (key, value) in raw {
            if let number = value as? NSNumber {
                result[key] = number.int64Value
            }
        }
        return result
    }

    private func hex(_ key: Data) -> String {
        key.map { String(format: "%02x", $0) }.joined()
    }
}

struct IOSNoiseIdentity {
    let publicKey: Data
}

/// Small persistence contract so protocol tests can run without pretending an
/// unsigned CI simulator has the Keychain entitlement. The app always uses
/// IOSKeychainBackend; tests inject an isolated in-memory implementation.
protocol IOSNoiseKeychainBackend {
    func read(service: String, account: String) throws -> Data?
    /// Returns false only when the item already exists.
    func add(service: String, account: String, data: Data) throws -> Bool
    func readAll(service: String) throws -> [Data]
}

private final class IOSKeychainBackend: IOSNoiseKeychainBackend {
    func read(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw IOSNoiseError.keychain(status)
        }
        return data
    }

    func add(service: String, account: String, data: Data) throws -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]

        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            return false
        }
        guard status == errSecSuccess else {
            throw IOSNoiseError.keychain(status)
        }
        return true
    }

    func readAll(service: String) throws -> [Data] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw IOSNoiseError.keychain(status)
        }
        if let many = result as? [Data] {
            return many
        }
        if let one = result as? Data {
            return [one]
        }
        throw IOSNoiseError.invalidIdentity
    }
}

/// Stores the long-term Noise identity and remote static-key pins in the
/// device-only Apple Keychain. Private-key bytes are exposed only inside a
/// synchronous callback and are wiped from the temporary Swift buffer.
final class IOSNoiseIdentityStore {
    private let identityService = "com.tomologaming.ecosys.noise.identity.v1"
    private let identityAccount = "static-keypair"
    private let trustService = "com.tomologaming.ecosys.noise.trust.v1"
    private let backend: IOSNoiseKeychainBackend

    init() {
        self.backend = IOSKeychainBackend()
    }

    init(backend: IOSNoiseKeychainBackend) {
        self.backend = backend
    }

    func loadOrCreateIdentity() throws -> IOSNoiseIdentity {
        guard ecosys_ios_abi_version() == 2 else {
            throw IOSNoiseError.incompatibleCore
        }

        if var record = try backend.read(service: identityService, account: identityAccount) {
            defer { wipe(&record) }
            return try identity(from: record)
        }

        // A missing local identity alongside existing trust pins indicates that
        // this device previously had a cryptographic identity. Generating a new
        // key here would silently rotate the device identity and strand its pins.
        // Fail closed; recovery must be an explicit, user-visible operation.
        guard try trustedStaticKeys().isEmpty else {
            throw IOSNoiseError.invalidIdentity
        }

        var publicKey = [UInt8](repeating: 0, count: 32)
        var privateKey = [UInt8](repeating: 0, count: 32)
        defer { wipe(&privateKey) }

        let result = publicKey.withUnsafeMutableBufferPointer { publicBuffer in
            privateKey.withUnsafeMutableBufferPointer { privateBuffer in
                ecosys_ios_identity_generate(publicBuffer.baseAddress, privateBuffer.baseAddress)
            }
        }
        try checkCore(result)

        var record = Data([1])
        record.append(contentsOf: publicKey)
        record.append(contentsOf: privateKey)
        defer { wipe(&record) }

        let inserted = try backend.add(service: identityService, account: identityAccount, data: record)
        if !inserted {
            return try loadOrCreateIdentity()
        }

        return IOSNoiseIdentity(publicKey: Data(publicKey))
    }

    func withPrivateKey<T>(_ body: ([UInt8]) throws -> T) throws -> T {
        guard var record = try backend.read(service: identityService, account: identityAccount) else {
            throw IOSNoiseError.invalidIdentity
        }
        defer { wipe(&record) }
        _ = try identity(from: record)

        var privateKey = Array(record[33..<65])
        defer { wipe(&privateKey) }
        return try body(privateKey)
    }

    func trustedStaticKeys() throws -> [Data] {
        let values = try backend.readAll(service: trustService)
        let keys = values.filter { $0.count == 32 }
        guard keys.count == values.count else {
            throw IOSNoiseError.invalidIdentity
        }
        guard keys.count <= 128 else {
            throw IOSNoiseError.tooManyTrustedPeers
        }
        return keys
    }

    func isTrusted(_ publicKey: Data) throws -> Bool {
        guard publicKey.count == 32 else {
            throw IOSNoiseError.invalidIdentity
        }
        return try trustedStaticKeys().contains(publicKey)
    }

    func rememberTrustedKey(_ publicKey: Data) throws {
        guard publicKey.count == 32 else {
            throw IOSNoiseError.invalidIdentity
        }
        let account = publicKey.map { String(format: "%02x", $0) }.joined()
        _ = try backend.add(service: trustService, account: account, data: publicKey)
    }

    private func identity(from record: Data) throws -> IOSNoiseIdentity {
        guard record.count == 65, record.first == 1 else {
            throw IOSNoiseError.invalidIdentity
        }
        return IOSNoiseIdentity(publicKey: record.subdata(in: 1..<33))
    }

    private func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBufferPointer { buffer in
            for index in buffer.indices {
                buffer[index] = 0
            }
        }
    }

    private func wipe(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: 0..<data.count)
    }
}

final class IOSNoiseHandshake {
    private var handle: OpaquePointer?

    init(role: IOSNoiseRole, identityStore: IOSNoiseIdentityStore) throws {
        guard ecosys_ios_abi_version() == 2 else {
            throw IOSNoiseError.incompatibleCore
        }

        let created = try identityStore.withPrivateKey { privateKey in
            try Self.createHandle(role: role, privateKey: privateKey)
        }
        handle = created
    }

    /// Internal initializer used by interoperability tests with ephemeral keys.
    init(role: IOSNoiseRole, privateKey: [UInt8]) throws {
        guard ecosys_ios_abi_version() == 2 else {
            throw IOSNoiseError.incompatibleCore
        }
        handle = try Self.createHandle(role: role, privateKey: privateKey)
    }

    private static func createHandle(
        role: IOSNoiseRole,
        privateKey: [UInt8]
    ) throws -> OpaquePointer {
        guard privateKey.count == 32 else {
            throw IOSNoiseError.invalidIdentity
        }
        let created = privateKey.withUnsafeBufferPointer { buffer in
            ecosys_ios_handshake_new(role.rawValue, buffer.baseAddress, buffer.count)
        }
        guard let created else {
            throw IOSNoiseError.coreFailure(2)
        }
        return created
    }

    var isFinished: Bool {
        guard let handle else { return false }
        return ecosys_ios_handshake_is_finished(handle) == 1
    }

    func write(_ payload: Data = Data()) throws -> Data {
        guard let handle else { throw IOSNoiseError.missingHandle }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = payload.withUnsafeBytes { bytes in
            ecosys_ios_handshake_write(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count,
                &output
            )
        }
        do {
            try checkCore(result)
            return try takeBuffer(&output)
        } catch {
            close()
            throw error
        }
    }

    func read(_ message: Data) throws -> Data {
        guard let handle else { throw IOSNoiseError.missingHandle }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = message.withUnsafeBytes { bytes in
            ecosys_ios_handshake_read(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count,
                &output
            )
        }
        do {
            try checkCore(result)
            return try takeBuffer(&output)
        } catch {
            close()
            throw error
        }
    }

    func finish() throws -> IOSNoisePendingSession {
        guard let current = handle else { throw IOSNoiseError.missingHandle }
        var pending: OpaquePointer?
        let result = ecosys_ios_handshake_finish(current, &pending)
        handle = nil // finish consumes the native handle on both success and failure
        try checkCore(result)
        guard let pending else { throw IOSNoiseError.coreFailure(2) }
        return try IOSNoisePendingSession(handle: pending)
    }

    private func close() {
        guard let handle else { return }
        ecosys_ios_handshake_free(handle)
        self.handle = nil
    }

    deinit {
        close()
    }
}

final class IOSNoisePendingSession {
    private var handle: OpaquePointer?
    let remoteStaticKey: Data
    let pairingCode: String

    fileprivate init(handle: OpaquePointer) throws {
        self.handle = handle

        let resolvedRemoteKey: Data
        let resolvedPairingCode: String
        do {
            var remoteKey = [UInt8](repeating: 0, count: 32)
            let keyResult = remoteKey.withUnsafeMutableBufferPointer {
                ecosys_ios_pending_remote_static(handle, $0.baseAddress)
            }
            try checkCore(keyResult)
            resolvedRemoteKey = Data(remoteKey)

            var code: UInt32 = 0
            try checkCore(ecosys_ios_pending_pairing_code(handle, &code))
            resolvedPairingCode = String(format: "%04u %04u", code / 10_000, code % 10_000)
        } catch {
            ecosys_ios_pending_free(handle)
            throw error
        }

        remoteStaticKey = resolvedRemoteKey
        pairingCode = resolvedPairingCode
    }

    func sendConfirmation(localUserConfirmed: Bool) throws -> Data {
        guard let handle else { throw IOSNoiseError.missingHandle }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = ecosys_ios_pending_send_confirmation(
            handle,
            localUserConfirmed ? 1 : 0,
            &output
        )
        do {
            try checkCore(result)
            return try takeBuffer(&output)
        } catch {
            if localUserConfirmed {
                close()
            }
            throw error
        }
    }

    /// Sends the encrypted REJECT_PAIR control message so the remote device
    /// aborts immediately when the local user rejects the SAS.
    func sendRejection() throws -> Data {
        guard let handle else { throw IOSNoiseError.missingHandle }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = ecosys_ios_pending_send_rejection(handle, &output)
        do {
            try checkCore(result)
            return try takeBuffer(&output)
        } catch {
            close()
            throw error
        }
    }

    func receiveConfirmation(_ message: Data) throws {
        guard let handle else { throw IOSNoiseError.missingHandle }
        let result = message.withUnsafeBytes { bytes in
            ecosys_ios_pending_receive_confirmation(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count
            )
        }
        do {
            try checkCore(result)
        } catch {
            close()
            throw error
        }
    }

    func authorize(using identityStore: IOSNoiseIdentityStore) throws -> IOSNoiseSecureSession {
        guard let current = handle else { throw IOSNoiseError.missingHandle }
        let pins = try identityStore.trustedStaticKeys()
        var flattenedPins = Data()
        for pin in pins {
            flattenedPins.append(pin)
        }
        defer {
            if !flattenedPins.isEmpty {
                flattenedPins.resetBytes(in: 0..<flattenedPins.count)
            }
        }

        var session: OpaquePointer?
        let result = flattenedPins.withUnsafeBytes { bytes in
            ecosys_ios_pending_authorize(
                current,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count,
                &session
            )
        }
        handle = nil // authorize consumes the pending handle for valid inputs
        try checkCore(result)
        guard let session else { throw IOSNoiseError.coreFailure(2) }

        do {
            try identityStore.rememberTrustedKey(remoteStaticKey)
        } catch {
            ecosys_ios_session_close(session)
            ecosys_ios_session_free(session)
            throw error
        }

        return IOSNoiseSecureSession(handle: session)
    }

    private func close() {
        guard let handle else { return }
        ecosys_ios_pending_free(handle)
        self.handle = nil
    }

    deinit {
        close()
    }
}

enum IOSNoiseMessageEncoder {
    static func text(localPublicKey: Data, messageID: String, timestampMs: Int64, text: String) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let body = Data(text.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                body.withUnsafeBytes { textBytes in
                    ecosys_ios_encode_text_message(
                        key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                        timestampMs,
                        textBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), textBytes.count,
                        &output
                    )
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func receipt(localPublicKey: Data, messageID: String, timestampMs: Int64, receivedID: String) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let received = Data(receivedID.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                received.withUnsafeBytes { receivedBytes in
                    ecosys_ios_encode_delivery_receipt(
                        key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                        timestampMs,
                        receivedBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), receivedBytes.count,
                        &output
                    )
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func clipboardSet(localPublicKey: Data, messageID: String, timestampMs: Int64, text: String) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let body = Data(text.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                body.withUnsafeBytes { textBytes in
                    ecosys_ios_encode_clipboard_set(
                        key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                        timestampMs,
                        textBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), textBytes.count,
                        &output
                    )
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func clipboardState(
        localPublicKey: Data, messageID: String, timestampMs: Int64,
        enabled: Bool, maxChars: UInt32
    ) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                ecosys_ios_encode_clipboard_state(
                    key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                    timestampMs,
                    enabled ? UInt8(1) : UInt8(0), maxChars,
                    &output
                )
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    /// Derives the protocol `noise-…` device ID from a 32-byte Noise static public key.
    /// The mapping lives in the shared Rust core so Swift never reimplements it.
    /// Encodes one bounded `video.*` envelope with a Rust-validated JSON payload.
    static func videoMessage(
        localPublicKey: Data,
        messageID: String,
        timestampMs: Int64,
        messageType: String,
        payloadJson: Data
    ) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let type = Data(messageType.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                type.withUnsafeBytes { typeBytes in
                    payloadJson.withUnsafeBytes { payloadBytes in
                        ecosys_ios_encode_video_message(
                            key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                            timestampMs,
                            typeBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), typeBytes.count,
                            payloadBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), payloadBytes.count,
                            &output
                        )
                    }
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func deviceID(fromStaticKey staticKey: Data) throws -> String {
        guard staticKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = staticKey.withUnsafeBytes { key in
            ecosys_ios_device_id_from_static_key(
                key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                &output
            )
        }
        try checkCore(result)
        let data = try takeBuffer(&output)
        guard let identifier = String(data: data, encoding: .utf8),
              identifier.hasPrefix("noise-"), identifier.count <= 128
        else { throw IOSNoiseError.invalidBuffer }
        return identifier
    }

    static func fileOffer(
        localPublicKey: Data, localPrivateKey: Data, messageID: String, timestampMs: Int64,
        transferID: String, fileName: String, size: UInt64, chunks: UInt32, sha256: String
    ) throws -> Data {
        guard localPublicKey.count == 32, localPrivateKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let transfer = Data(transferID.utf8)
        let name = Data(fileName.utf8)
        let digest = Data(sha256.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            localPrivateKey.withUnsafeBytes { privateKey in
                id.withUnsafeBytes { idBytes in
                    transfer.withUnsafeBytes { transferBytes in
                        name.withUnsafeBytes { nameBytes in
                            digest.withUnsafeBytes { digestBytes in
                                ecosys_ios_encode_file_offer(
                                    key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    privateKey.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                    idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                                    timestampMs,
                                    transferBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), transferBytes.count,
                                    nameBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), nameBytes.count,
                                    size, chunks,
                                    digestBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), digestBytes.count,
                                    &output
                                )
                            }
                        }
                    }
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    /// Automatic post-authentication announce with device signing key and
    /// optional official build claim. Empty officialVersion => unofficial.
    static func deviceAnnounce(
        localPublicKey: Data, localPrivateKey: Data, messageID: String, timestampMs: Int64,
        deviceName: String, platform: String,
        officialVersion: String = "", officialArtifactSHA256: String = "", officialSignature: String = ""
    ) throws -> Data {
        guard localPublicKey.count == 32, localPrivateKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let name = Data(deviceName.utf8)
        let plat = Data(platform.utf8)
        let version = Data(officialVersion.utf8)
        let artifact = Data(officialArtifactSHA256.utf8)
        let signature = Data(officialSignature.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            localPrivateKey.withUnsafeBytes { privateKey in
                id.withUnsafeBytes { idBytes in
                    name.withUnsafeBytes { nameBytes in
                        plat.withUnsafeBytes { platformBytes in
                            version.withUnsafeBytes { versionBytes in
                                artifact.withUnsafeBytes { artifactBytes in
                                    signature.withUnsafeBytes { signatureBytes in
                                        ecosys_ios_encode_device_announce(
                                            key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                            privateKey.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                            idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                                            timestampMs,
                                            nameBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), nameBytes.count,
                                            platformBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), platformBytes.count,
                                            versionBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), versionBytes.count,
                                            artifactBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), artifactBytes.count,
                                            signatureBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), signatureBytes.count,
                                            &output
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func fileAccept(
        localPublicKey: Data, messageID: String, timestampMs: Int64, transferID: String
    ) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let transfer = Data(transferID.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                transfer.withUnsafeBytes { transferBytes in
                    ecosys_ios_encode_file_accept(
                        key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                        timestampMs,
                        transferBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), transferBytes.count,
                        &output
                    )
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func fileReject(
        localPublicKey: Data, messageID: String, timestampMs: Int64, transferID: String
    ) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let transfer = Data(transferID.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                transfer.withUnsafeBytes { transferBytes in
                    ecosys_ios_encode_file_reject(
                        key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                        timestampMs,
                        transferBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), transferBytes.count,
                        &output
                    )
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func fileChunk(
        localPublicKey: Data, messageID: String, timestampMs: Int64,
        transferID: String, index: UInt32, data: Data
    ) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let transfer = Data(transferID.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                transfer.withUnsafeBytes { transferBytes in
                    data.withUnsafeBytes { dataBytes in
                        ecosys_ios_encode_file_chunk(
                            key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                            timestampMs,
                            transferBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), transferBytes.count,
                            index,
                            dataBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), dataBytes.count,
                            &output
                        )
                    }
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    static func fileComplete(
        localPublicKey: Data, messageID: String, timestampMs: Int64,
        transferID: String, sha256: String
    ) throws -> Data {
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let id = Data(messageID.utf8)
        let transfer = Data(transferID.utf8)
        let digest = Data(sha256.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = localPublicKey.withUnsafeBytes { key in
            id.withUnsafeBytes { idBytes in
                transfer.withUnsafeBytes { transferBytes in
                    digest.withUnsafeBytes { digestBytes in
                        ecosys_ios_encode_file_complete(
                            key.baseAddress?.assumingMemoryBound(to: UInt8.self),
                            idBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), idBytes.count,
                            timestampMs,
                            transferBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), transferBytes.count,
                            digestBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), digestBytes.count,
                            &output
                        )
                    }
                }
            }
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }
}

/// Splits one complete encrypted Noise frame into ATT-sized BLE packets.
/// Transport-only: the ciphertext is still authenticated after reassembly.
final class IOSBleFrameWriter {
    private var handle: OpaquePointer?

    init(frame: Data) throws {
        let pointer = frame.withUnsafeBytes { bytes in
            ecosys_ios_ble_writer_new(
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), bytes.count
            )
        }
        guard let pointer else { throw IOSNoiseError.invalidBuffer }
        self.handle = pointer
    }

    /// Returns the next packet, or nil when the complete frame was emitted.
    func nextPacket(maxPacket: Int) throws -> Data? {
        guard let handle else { throw IOSNoiseError.missingHandle }
        guard maxPacket >= 4 else { throw IOSNoiseError.invalidBuffer }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = ecosys_ios_ble_writer_next(handle, maxPacket, &output)
        try checkCore(result)
        let packet = try takeBuffer(&output)
        return packet.isEmpty ? nil : packet
    }

    deinit {
        if let handle { ecosys_ios_ble_writer_free(handle) }
    }
}

/// Reassembles ordered BLE packets into one frame. The frame must still be
/// decrypted and authenticated by the authorized Noise session.
final class IOSBleFrameReassembler {
    private var handle: OpaquePointer?

    init() throws {
        guard let pointer = ecosys_ios_ble_reassembler_new() else {
            throw IOSNoiseError.coreFailure(2)
        }
        self.handle = pointer
    }

    /// Returns the completed frame, or nil while more fragments are needed.
    func push(_ packet: Data) throws -> Data? {
        guard let handle else { throw IOSNoiseError.missingHandle }
        guard !packet.isEmpty else { throw IOSNoiseError.invalidBuffer }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = packet.withUnsafeBytes { bytes in
            ecosys_ios_ble_reassembler_push(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count,
                &output
            )
        }
        try checkCore(result)
        let frame = try takeBuffer(&output)
        return frame.isEmpty ? nil : frame
    }

    deinit {
        if let handle { ecosys_ios_ble_reassembler_free(handle) }
    }
}

final class IOSNoiseSecureSession {
    private var handle: OpaquePointer?

    fileprivate init(handle: OpaquePointer) {
        self.handle = handle
    }

    func encryptFrame(_ plaintext: Data) throws -> Data {
        guard let handle else { throw IOSNoiseError.missingHandle }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = plaintext.withUnsafeBytes { bytes in
            ecosys_ios_session_encrypt_frame(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count,
                &output
            )
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    func decryptFrame(_ frame: Data) throws -> Data {
        guard let handle else { throw IOSNoiseError.missingHandle }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = frame.withUnsafeBytes { bytes in
            ecosys_ios_session_decrypt_frame(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count,
                &output
            )
        }
        try checkCore(result)
        return try takeBuffer(&output)
    }

    func recordOutgoingText(_ messageID: String) throws {
        guard let handle else { throw IOSNoiseError.missingHandle }
        let id = Data(messageID.utf8)
        let result = id.withUnsafeBytes { bytes in
            ecosys_ios_session_track_outgoing_text(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count
            )
        }
        try checkCore(result)
    }

    /// Validates ecosys/1 and binds sender to the authenticated remote Noise peer.
    func validateMessage(_ message: Data) throws {
        guard let handle else { throw IOSNoiseError.missingHandle }
        let result = message.withUnsafeBytes { bytes in
            ecosys_ios_session_validate_message(
                handle,
                bytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                bytes.count
            )
        }
        try checkCore(result)
    }

    func close() {
        guard let handle else { return }
        ecosys_ios_session_close(handle)
        ecosys_ios_session_free(handle)
        self.handle = nil
    }

    deinit {
        close()
    }
}

final class IOSNoiseCoreStatus: ObservableObject {
    @Published private(set) var title = "Noise-Identität wird vorbereitet"
    @Published private(set) var detail = "Schlüssel werden geschützt im Apple Keychain abgelegt."
    @Published private(set) var isReady = false

    init() {
        do {
            _ = try IOSNoiseIdentityStore().loadOrCreateIdentity()
            title = "Noise-Identität im Keychain bereit"
            detail = "Der gemeinsame Rust-Kern ist eingebunden. Bluetooth bleibt bis zum authentifizierten Handshake gesperrt."
            isReady = true
        } catch {
            title = "Noise-Identität nicht verfügbar"
            detail = error.localizedDescription
            isReady = false
        }
    }
}

func checkCore(_ result: Int32) throws {
    guard result == 0 else {
        throw IOSNoiseError.coreFailure(result)
    }
}

func takeBuffer(_ buffer: inout EcosysIOSBuffer) throws -> Data {
    defer {
        ecosys_ios_buffer_free(buffer)
        buffer.data = nil
        buffer.len = 0
    }

    if buffer.len == 0 {
        return Data()
    }
    guard let pointer = buffer.data else {
        throw IOSNoiseError.invalidBuffer
    }
    return Data(bytes: pointer, count: buffer.len)
}

/// Client integrity helpers backed by the shared Rust core. Official build
/// claims, device signing key announcements and signed file digests are all
/// verified by the same Ed25519 implementation used on Windows and Android.
enum IOSClientIntegrity {
    static func isLowercaseHex(_ value: String, bytes: Int) -> Bool {
        guard value.utf8.count == bytes * 2 else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 48 && byte <= 57) || (byte >= 97 && byte <= 102)
        }
    }

    static func verifyOfficialClaim(platform: String, version: String, artifactSHA256: String, signature: String) -> Bool {
        let platformData = Data(platform.utf8)
        let versionData = Data(version.utf8)
        let artifactData = Data(artifactSHA256.utf8)
        let signatureData = Data(signature.utf8)
        let result = platformData.withUnsafeBytes { p in
            versionData.withUnsafeBytes { v in
                artifactData.withUnsafeBytes { a in
                    signatureData.withUnsafeBytes { s in
                        ecosys_ios_verify_official_claim(
                            p.baseAddress?.assumingMemoryBound(to: UInt8.self), p.count,
                            v.baseAddress?.assumingMemoryBound(to: UInt8.self), v.count,
                            a.baseAddress?.assumingMemoryBound(to: UInt8.self), a.count,
                            s.baseAddress?.assumingMemoryBound(to: UInt8.self), s.count
                        )
                    }
                }
            }
        }
        return result == 0
    }

    static func verifyFileSignature(
        signer: String, transferID: String, fileName: String,
        size: UInt64, chunks: UInt32, sha256: String, signature: String
    ) -> Bool {
        let signerData = Data(signer.utf8)
        let transferData = Data(transferID.utf8)
        let nameData = Data(fileName.utf8)
        let digestData = Data(sha256.utf8)
        let signatureData = Data(signature.utf8)
        let result = signerData.withUnsafeBytes { sg in
            transferData.withUnsafeBytes { tr in
                nameData.withUnsafeBytes { nm in
                    digestData.withUnsafeBytes { dg in
                        signatureData.withUnsafeBytes { sy in
                            ecosys_ios_verify_file_signature(
                                sg.baseAddress?.assumingMemoryBound(to: UInt8.self), sg.count,
                                tr.baseAddress?.assumingMemoryBound(to: UInt8.self), tr.count,
                                nm.baseAddress?.assumingMemoryBound(to: UInt8.self), nm.count,
                                size, chunks,
                                dg.baseAddress?.assumingMemoryBound(to: UInt8.self), dg.count,
                                sy.baseAddress?.assumingMemoryBound(to: UInt8.self), sy.count
                            )
                        }
                    }
                }
            }
        }
        return result == 0
    }

    static func verifyDeviceAnnounce(deviceID: String, signingKey: String, signature: String) -> Bool {
        let deviceData = Data(deviceID.utf8)
        let keyData = Data(signingKey.utf8)
        let signatureData = Data(signature.utf8)
        let result = deviceData.withUnsafeBytes { d in
            keyData.withUnsafeBytes { k in
                signatureData.withUnsafeBytes { s in
                    ecosys_ios_verify_device_announce(
                        d.baseAddress?.assumingMemoryBound(to: UInt8.self), d.count,
                        k.baseAddress?.assumingMemoryBound(to: UInt8.self), k.count,
                        s.baseAddress?.assumingMemoryBound(to: UInt8.self), s.count
                    )
                }
            }
        }
        return result == 0
    }

    static func signingPublicKey(noisePrivateKey: Data) -> String? {
        guard noisePrivateKey.count == 32 else { return nil }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = noisePrivateKey.withUnsafeBytes { key in
            ecosys_ios_device_signing_public_key(
                key.baseAddress?.assumingMemoryBound(to: UInt8.self), &output
            )
        }
        guard result == 0, var data = try? takeBuffer(&output),
              let value = String(data: data, encoding: .utf8), isLowercaseHex(value, bytes: 32)
        else { return nil }
        data.resetBytes(in: 0..<data.count)
        return value
    }
}

/// Parsed `ecosys-build.json` packed into an official build. Absent or invalid
/// files make the app an unofficial build; the app still runs but announces
/// `official: false` and peers may warn or reject the connection.
struct IOSBuildAttestation: Equatable {
    let platform: String
    let version: String
    let artifactSHA256: String
    let signature: String
    let isOfficial: Bool

    static func load(bundle: Bundle = .main) -> IOSBuildAttestation? {
        guard let url = bundle.url(forResource: "ecosys-build", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["format"] as? String == "ecosys-build/1",
              let platform = object["platform"] as? String,
              let version = object["version"] as? String,
              let signature = object["signature"] as? String,
              IOSClientIntegrity.isLowercaseHex(signature, bytes: 64)
        else { return nil }
        let artifact = object["artifactSha256"] as? String ?? ""
        let valid = !platform.isEmpty && platform.utf8.count <= 16
            && !version.isEmpty && version.utf8.count <= 32
            && (artifact.isEmpty || IOSClientIntegrity.isLowercaseHex(artifact, bytes: 32))
            && IOSClientIntegrity.verifyOfficialClaim(
                platform: platform, version: version, artifactSHA256: artifact, signature: signature
            )
        return IOSBuildAttestation(
            platform: platform, version: version, artifactSHA256: artifact,
            signature: signature, isOfficial: valid
        )
    }
}

/// Locally pinned Ed25519 device signing keys (`deviceID -> signingKey hex`).
/// The binding to the Noise identity is established by the authenticated
/// `device.announce` message; a changed key for a known device is reported.
final class IOSPeerSigningKeyStore {
    private let defaults: UserDefaults
    private let key = "ecosys.peer.signingKeys.v1"
    private let maximumPeers = 128

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func key(for deviceID: String) -> String? {
        guard deviceID.hasPrefix("noise-") else { return nil }
        return (defaults.dictionary(forKey: key) as? [String: String])?[deviceID]
    }

    /// Returns true when an existing, different key was replaced (warning).
    @discardableResult
    func pin(signingKey: String, for deviceID: String) -> Bool {
        guard deviceID.hasPrefix("noise-"), IOSClientIntegrity.isLowercaseHex(signingKey, bytes: 32) else {
            return false
        }
        var stored = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        let changed = stored[deviceID] != nil && stored[deviceID] != signingKey
        stored[deviceID] = signingKey
        if stored.count > maximumPeers {
            // Keep the table bounded; the current peer is always retained.
            let others = stored.keys.filter { $0 != deviceID }.sorted()
            for old in others.prefix(stored.count - maximumPeers) { stored.removeValue(forKey: old) }
        }
        defaults.set(stored, forKey: key)
        return changed
    }

    func allKeys() -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }
}

/// Offline verification of a file and its `ecosys-file-manifest/1` companion.
/// The manifest signature must originate from the locally known device signing
/// key of `senderDeviceId`; the file bytes are re-hashed with SHA-256.
enum IOSOfflineFileVerification: Equatable {
    case verified(fileName: String, sha256: String)
    case invalidManifest
    case unknownSender
    case keyMismatch
    case contentMismatch

    var message: String {
        switch self {
        case .verified(let fileName, let sha256):
            return "\(fileName) ist unverändert (SHA-256 \(sha256.prefix(16))…)."
        case .invalidManifest:
            return "Manifest ist ungültig oder nicht signiert."
        case .unknownSender:
            return "Absender ist kein bekanntes Gerät – bitte zuerst per Noise verbinden."
        case .keyMismatch:
            return "Signatur passt nicht zum bekannten Geräteschlüssel – Datei ist manipuliert."
        case .contentMismatch:
            return "Datei ist beschädigt oder manipuliert (SHA-256 weicht ab)."
        }
    }

    static func verify(fileURL: URL, manifestURL: URL, pinnedKeys: [String: String]) -> IOSOfflineFileVerification {
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let object = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
              object["format"] as? String == "ecosys-file-manifest/1",
              let transferID = object["transferId"] as? String,
              let fileName = object["fileName"] as? String,
              let sizeNumber = object["size"] as? NSNumber,
              let chunksNumber = object["chunks"] as? NSNumber,
              let sha256 = object["sha256"] as? String,
              let senderDeviceID = object["senderDeviceId"] as? String,
              let signer = object["signer"] as? String,
              let signature = object["signature"] as? String,
              IOSFileTransferRules.isValidTransferID(transferID),
              IOSFileTransferRules.isValidFileName(fileName),
              IOSFileTransferRules.isValidSHA256(sha256),
              IOSClientIntegrity.isLowercaseHex(signer, bytes: 32),
              IOSClientIntegrity.isLowercaseHex(signature, bytes: 64),
              senderDeviceID.hasPrefix("noise-")
        else { return .invalidManifest }
        let size = sizeNumber.uint64Value
        let chunks = chunksNumber.uint32Value
        guard IOSClientIntegrity.verifyFileSignature(
            signer: signer, transferID: transferID, fileName: fileName,
            size: size, chunks: chunks, sha256: sha256, signature: signature
        ) else { return .invalidManifest }
        guard let known = pinnedKeys[senderDeviceID] else { return .unknownSender }
        guard known == signer else { return .keyMismatch }
        guard let fileData = try? Data(contentsOf: fileURL),
              UInt64(fileData.count) == size else { return .contentMismatch }
        let digest = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { return .contentMismatch }
        return .verified(fileName: fileName, sha256: sha256)
    }
}
