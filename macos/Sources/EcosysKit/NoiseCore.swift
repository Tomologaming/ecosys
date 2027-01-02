import Combine
import Foundation
import Security

enum NoiseCoreError: Error, LocalizedError {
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
            return "Keychain error (\(status))."
        case .invalidIdentity:
            return "The stored Noise identity is invalid."
        case .incompatibleCore:
            return "The Rust security library has an incompatible ABI version."
        case .coreFailure(let status):
            return "The Rust security core rejected the operation (\(status))."
        case .missingHandle:
            return "The security operation is no longer active."
        case .invalidBuffer:
            return "The security core returned an invalid data buffer."
        case .tooManyTrustedPeers:
            return "More than 128 cryptographically confirmed devices are stored."
        }
    }
}

enum NoiseRole: UInt32 {
    case initiator = 0
    case responder = 1
}

/// In-memory throttle for repeated pairing attempts. The transport identifier
/// is only a rate-limit key, never an authenticated identity or trust pin.
/// Five attempts per peer per ten minutes are allowed.
final class PairingAttemptLimiter {
    private let lock = NSLock()
    private var attempts: [String: [TimeInterval]] = [:]
    private let maximumPeers = 256
    private let maximumAttempts = 5
    private let window: TimeInterval = 10 * 60

    func tryAcquire(peerID: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        let key = peerID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }

        lock.lock()
        defer { lock.unlock() }
        let cutoff = now - window
        for existingKey in Array(attempts.keys) {
            let recent = (attempts[existingKey] ?? []).filter { $0 > cutoff }
            if recent.isEmpty {
                attempts.removeValue(forKey: existingKey)
            } else {
                attempts[existingKey] = recent
            }
        }
        guard attempts[key] != nil || attempts.count < maximumPeers else { return false }
        var recent = attempts[key] ?? []
        guard recent.count < maximumAttempts else { return false }
        recent.append(now)
        attempts[key] = recent
        return true
    }
}

struct NoiseIdentity {
    let publicKey: Data
}

/// Small persistence contract so tests can run without touching the login
/// keychain. The app always uses the Keychain backend.
protocol NoiseKeychainBackend {
    func read(service: String, account: String) throws -> Data?
    /// Returns false only when the item already exists.
    func add(service: String, account: String, data: Data) throws -> Bool
    func readAll(service: String) throws -> [Data]
}

final class KeychainNoiseBackend: NoiseKeychainBackend {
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
            throw NoiseCoreError.keychain(status)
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
            throw NoiseCoreError.keychain(status)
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
            throw NoiseCoreError.keychain(status)
        }
        if let many = result as? [Data] {
            return many
        }
        if let one = result as? Data {
            return [one]
        }
        throw NoiseCoreError.invalidIdentity
    }
}

/// Stores the long-term Noise identity and pinned remote static keys in the
/// macOS Keychain (this Mac only, protected while the login keychain is
/// locked). Private-key bytes are exposed only inside a synchronous callback
/// and wiped from the temporary Swift buffer afterwards.
final class NoiseIdentityStore {
    private let identityService = "com.tomologaming.ecosys.macos.noise.identity.v1"
    private let identityAccount = "static-keypair"
    private let trustService = "com.tomologaming.ecosys.macos.noise.trust.v1"
    private let backend: NoiseKeychainBackend

    init() {
        self.backend = KeychainNoiseBackend()
    }

    init(backend: NoiseKeychainBackend) {
        self.backend = backend
    }

    func loadOrCreateIdentity() throws -> NoiseIdentity {
        guard ecosys_ios_abi_version() == 1 else {
            throw NoiseCoreError.incompatibleCore
        }

        if var record = try backend.read(service: identityService, account: identityAccount) {
            defer { wipe(&record) }
            return try identity(from: record)
        }

        // A missing identity alongside existing pins means this Mac previously
        // had a Noise identity. Never silently rotate it; fail closed.
        guard try trustedStaticKeys().isEmpty else {
            throw NoiseCoreError.invalidIdentity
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

        return NoiseIdentity(publicKey: Data(publicKey))
    }

    func withPrivateKey<T>(_ body: ([UInt8]) throws -> T) throws -> T {
        guard var record = try backend.read(service: identityService, account: identityAccount) else {
            throw NoiseCoreError.invalidIdentity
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
            throw NoiseCoreError.invalidIdentity
        }
        guard keys.count <= 128 else {
            throw NoiseCoreError.tooManyTrustedPeers
        }
        return keys
    }

    func isTrusted(_ publicKey: Data) throws -> Bool {
        guard publicKey.count == 32 else {
            throw NoiseCoreError.invalidIdentity
        }
        return try trustedStaticKeys().contains(publicKey)
    }

    func rememberTrustedKey(_ publicKey: Data) throws {
        guard publicKey.count == 32 else {
            throw NoiseCoreError.invalidIdentity
        }
        let account = publicKey.map { String(format: "%02x", $0) }.joined()
        _ = try backend.add(service: trustService, account: account, data: publicKey)
    }

    private func identity(from record: Data) throws -> NoiseIdentity {
        guard record.count == 65, record.first == 1 else {
            throw NoiseCoreError.invalidIdentity
        }
        return NoiseIdentity(publicKey: record.subdata(in: 1..<33))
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

final class NoiseHandshake {
    private var handle: OpaquePointer?

    init(role: NoiseRole, identityStore: NoiseIdentityStore) throws {
        guard ecosys_ios_abi_version() == 1 else {
            throw NoiseCoreError.incompatibleCore
        }
        handle = try identityStore.withPrivateKey { privateKey in
            try Self.createHandle(role: role, privateKey: privateKey)
        }
    }

    /// Ephemeral-key initializer used by unit tests.
    init(role: NoiseRole, privateKey: [UInt8]) throws {
        guard ecosys_ios_abi_version() == 1 else {
            throw NoiseCoreError.incompatibleCore
        }
        handle = try Self.createHandle(role: role, privateKey: privateKey)
    }

    private static func createHandle(role: NoiseRole, privateKey: [UInt8]) throws -> OpaquePointer {
        guard privateKey.count == 32 else {
            throw NoiseCoreError.invalidIdentity
        }
        let created = privateKey.withUnsafeBufferPointer { buffer in
            ecosys_ios_handshake_new(role.rawValue, buffer.baseAddress, buffer.count)
        }
        guard let created else {
            throw NoiseCoreError.coreFailure(2)
        }
        return created
    }

    var isFinished: Bool {
        guard let handle else { return false }
        return ecosys_ios_handshake_is_finished(handle) == 1
    }

    func write(_ payload: Data = Data()) throws -> Data {
        guard let handle else { throw NoiseCoreError.missingHandle }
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
        guard let handle else { throw NoiseCoreError.missingHandle }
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

    func finish() throws -> NoisePendingSession {
        guard let current = handle else { throw NoiseCoreError.missingHandle }
        var pending: OpaquePointer?
        let result = ecosys_ios_handshake_finish(current, &pending)
        handle = nil // finish consumes the native handle on both success and failure
        try checkCore(result)
        guard let pending else { throw NoiseCoreError.coreFailure(2) }
        return try NoisePendingSession(handle: pending)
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

final class NoisePendingSession {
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
        guard let handle else { throw NoiseCoreError.missingHandle }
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
        guard let handle else { throw NoiseCoreError.missingHandle }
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
        guard let handle else { throw NoiseCoreError.missingHandle }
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

    func authorize(using identityStore: NoiseIdentityStore) throws -> NoiseSecureSession {
        guard let current = handle else { throw NoiseCoreError.missingHandle }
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
        guard let session else { throw NoiseCoreError.coreFailure(2) }

        do {
            try identityStore.rememberTrustedKey(remoteStaticKey)
        } catch {
            ecosys_ios_session_close(session)
            ecosys_ios_session_free(session)
            throw error
        }

        return NoiseSecureSession(handle: session)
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

final class NoiseSecureSession {
    private var handle: OpaquePointer?

    fileprivate init(handle: OpaquePointer) {
        self.handle = handle
    }

    func encryptFrame(_ plaintext: Data) throws -> Data {
        guard let handle else { throw NoiseCoreError.missingHandle }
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
        guard let handle else { throw NoiseCoreError.missingHandle }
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

    /// Validates the `ecosys/1` envelope, binds its sender to the authenticated
    /// remote Noise static key and rejects replayed message IDs.
    func validateMessage(_ message: Data) throws {
        guard let handle else { throw NoiseCoreError.missingHandle }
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

/// Consent-gated Rust file receiver. The caller owns quarantine I/O and must
/// only write chunks after `acceptChunk` reports that they are new.
final class RustFileReceiver {
    private var handle: OpaquePointer?

    init(offer: IncomingFileOffer) throws {
        let transfer = Data(offer.transferID.utf8)
        let name = Data(offer.fileName.utf8)
        let digest = Data(offer.sha256.utf8)
        let pointer = transfer.withUnsafeBytes { transferBytes in
            name.withUnsafeBytes { nameBytes in
                digest.withUnsafeBytes { digestBytes in
                    ecosys_ios_file_receiver_new(
                        transferBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), transferBytes.count,
                        nameBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), nameBytes.count,
                        offer.size, offer.chunks,
                        digestBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), digestBytes.count
                    )
                }
            }
        }
        guard let pointer else { throw NoiseCoreError.invalidBuffer }
        handle = pointer
    }

    func accept() throws {
        guard let handle else { throw NoiseCoreError.missingHandle }
        try checkCore(ecosys_ios_file_receiver_accept(handle))
    }

    /// Returns true when new bytes were accepted and false for an exact
    /// retransmission of the previous chunk.
    func acceptChunk(index: UInt32, data: Data) throws -> Bool {
        guard let handle else { throw NoiseCoreError.missingHandle }
        var disposition: UInt8 = 0
        let result = data.withUnsafeBytes { raw in
            ecosys_ios_file_receiver_accept_chunk_ex(
                handle,
                index,
                raw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                raw.count,
                &disposition
            )
        }
        try checkCore(result)
        guard disposition == 0 || disposition == 1 else {
            throw NoiseCoreError.coreFailure(2)
        }
        return disposition == 0
    }

    func finish() throws {
        guard let handle else { throw NoiseCoreError.missingHandle }
        try checkCore(ecosys_ios_file_receiver_finish(handle))
    }

    func close() {
        guard let handle else { return }
        ecosys_ios_file_receiver_free(handle)
        self.handle = nil
    }

    deinit {
        close()
    }
}

/// Builds outbound `file.*` envelopes through the shared Rust core. Rust
/// derives the sender from the local Noise static public key and validates the
/// payload with the same schema used for inbound messages.
enum NoiseMessageEncoder {
    static func deviceID(fromStaticKey staticKey: Data) throws -> String {
        guard staticKey.count == 32 else { throw NoiseCoreError.invalidIdentity }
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
              identifier.hasPrefix("noise-"), identifier.count <= 128 else {
            throw NoiseCoreError.invalidBuffer
        }
        return identifier
    }

    static func offer(localPublicKey: Data, offer: IncomingFileOffer, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.offer",
            payload: [
                "transferId": offer.transferID,
                "fileName": offer.fileName,
                "size": NSNumber(value: offer.size),
                "chunks": NSNumber(value: offer.chunks),
                "sha256": offer.sha256
            ],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func accept(localPublicKey: Data, transferID: String, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.accept",
            payload: ["transferId": transferID],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func reject(localPublicKey: Data, transferID: String, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.reject",
            payload: ["transferId": transferID],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func chunk(localPublicKey: Data, transferID: String, index: UInt32, data: Data, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.chunk",
            payload: [
                "transferId": transferID,
                "index": NSNumber(value: index),
                "data": data.base64EncodedString()
            ],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func ack(localPublicKey: Data, transferID: String, index: UInt32, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.ack",
            payload: [
                "transferId": transferID,
                "index": NSNumber(value: index)
            ],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func finish(localPublicKey: Data, transferID: String, sha256: String, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.finish",
            payload: ["transferId": transferID, "sha256": sha256],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func complete(localPublicKey: Data, transferID: String, sha256: String, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.complete",
            payload: ["transferId": transferID, "sha256": sha256],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func cancel(localPublicKey: Data, transferID: String, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        try encode(
            type: "file.cancel",
            payload: ["transferId": transferID],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func error(localPublicKey: Data, transferID: String, code: FileTransferErrorCode, message: String? = nil, messageID: String = FileTransferRules.randomMessageID()) throws -> Data {
        var payload: [String: Any] = [
            "transferId": transferID,
            "code": code.rawValue
        ]
        if let message, !message.isEmpty {
            var filtered = ""
            for scalar in message.unicodeScalars where !CharacterSet.controlCharacters.contains(scalar) {
                filtered += String(scalar)
            }
            while filtered.utf8.count > FileTransferRules.maxErrorMessageBytes && !filtered.isEmpty {
                filtered.removeLast()
            }
            if !filtered.isEmpty { payload["message"] = filtered }
        }
        return try encode(
            type: "file.error",
            payload: payload,
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    private static func encode(
        type: String,
        payload: [String: Any],
        messageID: String,
        localPublicKey: Data
    ) throws -> Data {
        guard localPublicKey.count == 32 else { throw NoiseCoreError.invalidIdentity }
        let payloadData: Data
        do {
            payloadData = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            throw NoiseCoreError.invalidBuffer
        }
        guard payloadData.count <= 60 * 1024 else { throw NoiseCoreError.invalidBuffer }
        let idData = Data(messageID.utf8)
        let typeData = Data(type.utf8)
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let timestampMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let result = localPublicKey.withUnsafeBytes { keyBytes in
            idData.withUnsafeBytes { idBytes in
                typeData.withUnsafeBytes { typeBytes in
                    payloadData.withUnsafeBytes { payloadBytes in
                        ecosys_ios_encode_file_message(
                            keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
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
}

func checkCore(_ result: Int32) throws {
    guard result == 0 else {
        throw NoiseCoreError.coreFailure(result)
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
        throw NoiseCoreError.invalidBuffer
    }
    return Data(bytes: pointer, count: buffer.len)
}
