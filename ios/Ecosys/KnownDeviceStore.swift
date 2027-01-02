import Foundation

/// A device that completed a Noise-authenticated session with a confirmed
/// identity key. Unlike `KnownPeer` (a local display history), a known device
/// is tied to its confirmed 32-byte Noise static public key and can be
/// reconnected directly.
struct KnownDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let platform: String
    let publicKey: Data
    let lastAddress: String?
    let lastConnectedAt: Int64
}

enum KnownDeviceKeyStatus: Equatable {
    case unknown
    case matches
    case changed
}

enum KnownDeviceRememberOutcome: Equatable {
    case added
    case updated
    case unchanged
    case keyChangedRequiresConfirmation
}

enum KnownDeviceStoreError: Error, LocalizedError {
    case unavailable
    case invalidArgument

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Der Speicher für bekannte Geräte ist nicht verfügbar."
        case .invalidArgument:
            return "Die Gerätedaten sind ungültig."
        }
    }
}

/// Thin Swift owner around the shared Rust known-device store (public metadata
/// only, never private keys). The JSON document lives in the app's own
/// Application Support directory inside the user profile; it needs no App
/// Group and no additional entitlement.
final class KnownDeviceStore {
    private var handle: OpaquePointer?

    /// Opens the store at `path`. An empty path creates an isolated in-memory
    /// store (used by unit tests). `nil` uses the app profile path.
    init(path: String? = nil) throws {
        let resolved: String
        if let path {
            resolved = path
        } else {
            resolved = try KnownDeviceStore.defaultPath()
        }
        let bytes = Array(resolved.utf8)
        let created = bytes.withUnsafeBufferPointer { buffer in
            ecosys_ios_known_devices_new(buffer.baseAddress, buffer.count)
        }
        guard let created else {
            throw KnownDeviceStoreError.unavailable
        }
        handle = created
    }

    deinit {
        if let handle {
            ecosys_ios_known_devices_free(handle)
        }
    }

    /// `Application Support/Ecosys/known-devices.json` in the current user profile.
    static func defaultPath() throws -> String {
        guard let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            throw KnownDeviceStoreError.unavailable
        }
        return base
            .appendingPathComponent("Ecosys", isDirectory: true)
            .appendingPathComponent("known-devices.json")
            .path
    }

    /// Newest connection first. Tolerant: a damaged entry is skipped.
    func list() -> [KnownDevice] {
        guard let handle else { return [] }
        var output = EcosysIOSBuffer(data: nil, len: 0)
        let result = ecosys_ios_known_devices_list(handle, &output)
        guard result == 0, let data = try? takeBuffer(&output) else {
            if output.data != nil {
                ecosys_ios_buffer_free(output)
            }
            return []
        }
        return KnownDeviceStore.decode(data)
    }

    func keyStatus(id: String, publicKey: Data) -> KnownDeviceKeyStatus? {
        guard let handle, publicKey.count == 32 else { return nil }
        let idBytes = Array(id.utf8)
        var status: UInt8 = 0
        let result = idBytes.withUnsafeBufferPointer { idBuffer in
            publicKey.withUnsafeBytes { keyBuffer in
                ecosys_ios_known_devices_key_status(
                    handle,
                    idBuffer.baseAddress,
                    idBuffer.count,
                    keyBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                    &status
                )
            }
        }
        guard result == 0 else { return nil }
        switch status {
        case 0: return .unknown
        case 1: return .matches
        case 2: return .changed
        default: return nil
        }
    }

    /// Adds or updates a device after a confirmed Noise session.
    /// Returns nil for invalid input or a storage failure. A changed key is
    /// never written unless `replaceChangedKey` is true.
    @discardableResult
    func rememberConfirmed(
        id: String,
        name: String,
        platform: String,
        publicKey: Data,
        lastAddress: String?,
        lastConnectedAt: Int64,
        replaceChangedKey: Bool = false
    ) -> KnownDeviceRememberOutcome? {
        guard let handle, publicKey.count == 32 else { return nil }
        let idBytes = Array(id.utf8)
        let nameBytes = Array(name.utf8)
        let platformBytes = Array(platform.utf8)
        let addressBytes = Array((lastAddress ?? "").utf8)
        var outcome: UInt8 = 255
        let result = idBytes.withUnsafeBufferPointer { idBuffer in
            nameBytes.withUnsafeBufferPointer { nameBuffer in
                platformBytes.withUnsafeBufferPointer { platformBuffer in
                    addressBytes.withUnsafeBufferPointer { addressBuffer in
                        publicKey.withUnsafeBytes { keyBuffer in
                            ecosys_ios_known_devices_remember(
                                handle,
                                idBuffer.baseAddress, idBuffer.count,
                                nameBuffer.baseAddress, nameBuffer.count,
                                platformBuffer.baseAddress, platformBuffer.count,
                                keyBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self),
                                addressBuffer.baseAddress, addressBuffer.count,
                                lastConnectedAt,
                                replaceChangedKey ? 1 : 0,
                                &outcome
                            )
                        }
                    }
                }
            }
        }
        guard result == 0 else { return nil }
        switch outcome {
        case 0: return .added
        case 1: return .updated
        case 2: return .unchanged
        case 3: return .keyChangedRequiresConfirmation
        default: return nil
        }
    }

    /// Returns true when the name changed. Empty names are rejected by the core.
    @discardableResult
    func rename(id: String, name: String) -> Bool {
        guard let handle else { return false }
        let idBytes = Array(id.utf8)
        let nameBytes = Array(name.utf8)
        let result = idBytes.withUnsafeBufferPointer { idBuffer in
            nameBytes.withUnsafeBufferPointer { nameBuffer in
                ecosys_ios_known_devices_rename(
                    handle,
                    idBuffer.baseAddress, idBuffer.count,
                    nameBuffer.baseAddress, nameBuffer.count
                )
            }
        }
        return result == 0
    }

    /// Removes only the known-device entry. Key pins and history are managed
    /// separately by the caller.
    @discardableResult
    func forget(id: String) -> Bool {
        guard let handle else { return false }
        let idBytes = Array(id.utf8)
        let result = idBytes.withUnsafeBufferPointer { idBuffer in
            ecosys_ios_known_devices_forget(handle, idBuffer.baseAddress, idBuffer.count)
        }
        return result == 0
    }

    /// Updates the last connected time and optional last used address.
    @discardableResult
    func recordConnection(id: String, lastAddress: String?, nowMs: Int64) -> Bool {
        guard let handle else { return false }
        let idBytes = Array(id.utf8)
        let addressBytes = Array((lastAddress ?? "").utf8)
        let result = idBytes.withUnsafeBufferPointer { idBuffer in
            addressBytes.withUnsafeBufferPointer { addressBuffer in
                ecosys_ios_known_devices_record_connection(
                    handle,
                    idBuffer.baseAddress, idBuffer.count,
                    addressBuffer.baseAddress, addressBuffer.count,
                    nowMs
                )
            }
        }
        return result == 0
    }

    // MARK: - Decoding

    static func decode(_ data: Data) -> [KnownDevice] {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data),
              let array = object as? [[String: Any]] else {
            return []
        }
        var devices: [KnownDevice] = []
        for entry in array {
            guard let id = (entry["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty,
                  let keyHex = entry["publicKey"] as? String,
                  let publicKey = dataFromHex(keyHex),
                  publicKey.count == 32 else {
                continue
            }
            let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let platform = (entry["platform"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let address = (entry["lastAddress"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            devices.append(KnownDevice(
                id: id,
                name: (name?.isEmpty == false ? name : nil) ?? "Unbekanntes Gerät",
                platform: (platform?.isEmpty == false ? platform : nil) ?? "unbekannt",
                publicKey: publicKey,
                lastAddress: (address?.isEmpty == false ? address : nil),
                lastConnectedAt: max(0, (entry["lastConnectedAt"] as? NSNumber)?.int64Value ?? 0)
            ))
        }
        return devices
    }

    static func dataFromHex(_ hex: String) -> Data? {
        let chars = Array(hex.utf8)
        guard chars.count == 64 else { return nil }
        var data = Data(capacity: 32)
        var index = 0
        while index < chars.count {
            guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else {
                return nil
            }
            data.append((high << 4) | low)
            index += 2
        }
        return data
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        default: return nil
        }
    }
}
