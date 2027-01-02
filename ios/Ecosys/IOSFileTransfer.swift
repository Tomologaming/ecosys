import Foundation

/// Owns the iOS private quarantine file. The Rust receiver validates every chunk
/// and hashes the exact bytes before this store writes them. Nothing is opened
/// automatically; a verified file is only moved into the app's Received Files folder.
@MainActor
final class IOSFileQuarantineReceiver {
    enum StoreError: Error, LocalizedError, Equatable {
        case invalidOffer
        case notAccepted
        case invalidChunk
        case integrityMismatch
        case ioFailure
        case insufficientSpace

        var errorDescription: String? {
            switch self {
            case .invalidOffer: return "Das Dateiangebot ist ungültig."
            case .notAccepted: return "Die Datei wurde noch nicht angenommen."
            case .invalidChunk: return "Der Datei-Chunk ist ungültig."
            case .integrityMismatch: return "Die Datei ist beschädigt oder manipuliert: Die SHA-256-Prüfsumme stimmt nicht überein."
            case .ioFailure: return "Die Datei konnte nicht sicher gespeichert werden."
            case .insufficientSpace: return "Auf diesem Gerät ist nicht genügend Speicherplatz frei."
            }
        }
    }

    private let offer: IOSIncomingFileOffer
    private let capacityProvider: (URL) -> Int64?
    private var core: OpaquePointer?
    private var quarantineURL: URL?
    private var handle: FileHandle?
    private var accepted = false
    private var completed = false

    init(
        offer: IOSIncomingFileOffer,
        capacityProvider: @escaping (URL) -> Int64? = IOSFileQuarantineReceiver.defaultAvailableCapacity
    ) throws {
        self.offer = offer
        self.capacityProvider = capacityProvider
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
        guard let pointer else { throw StoreError.invalidOffer }
        self.core = pointer
    }

    var isAccepted: Bool { accepted }

    /// Call only after the user has accepted the offer in the UI.
    func accept() throws {
        guard let core, !accepted, !completed else { throw StoreError.notAccepted }
        do {
            let directory = try Self.quarantineDirectory()
            let required = Int64(offer.size) + 1024 * 1024
            guard let available = capacityProvider(directory), available >= required else {
                throw StoreError.insufficientSpace
            }
            do {
                try checkCore(ecosys_ios_file_receiver_accept(core))
            } catch {
                throw StoreError.invalidOffer
            }
            let url = directory.appendingPathComponent(UUID().uuidString + ".part", isDirectory: false)
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [
                .protectionKey: ShareHandoffConstants.fileProtection
            ]) else { throw StoreError.ioFailure }
            self.quarantineURL = url
            self.handle = try FileHandle(forWritingTo: url)
            self.accepted = true
        } catch {
            discard()
            throw error
        }
    }

    /// base64 is the wire representation in file.chunk. The Rust state machine
    /// must accept the exact next chunk before any bytes are persisted.
    /// Returns true when new bytes were written and false for an exact duplicate
    /// retransmission that must only be acknowledged again.
    @discardableResult
    func appendChunk(index: UInt32, base64: String) throws -> Bool {
        guard accepted, !completed else {
            throw StoreError.notAccepted
        }
        guard let core, let handle,
              let bytes = Data(base64Encoded: base64, options: []),
              !bytes.isEmpty, bytes.count <= IOSFileTransferRules.chunkBytes else {
            discard()
            throw StoreError.invalidChunk
        }

        var disposition: UInt8 = 0
        let result = bytes.withUnsafeBytes { raw in
            ecosys_ios_file_receiver_accept_chunk_ex(
                core, index,
                raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count,
                &disposition
            )
        }
        guard result == 0, disposition == 0 || disposition == 1 else {
            // Rust rejected sequence, size, conflicting duplicate or stale chunk.
            discard()
            throw StoreError.invalidChunk
        }
        if disposition == 1 {
            return false
        }
        do {
            try handle.write(contentsOf: bytes)
            return true
        } catch {
            discard()
            throw StoreError.ioFailure
        }
    }

    /// Verify the Rust-side byte count and SHA-256, then publish into app-private
    /// storage. The returned URL is not opened or shared automatically.
    func finish() throws -> URL {
        guard accepted, !completed, let core, let handle, let quarantineURL else {
            throw StoreError.notAccepted
        }
        do {
            try handle.synchronize()
            try handle.close()
            self.handle = nil
        } catch {
            discard()
            throw StoreError.ioFailure
        }
        // Independently verify the bytes actually persisted on disk before
        // publishing. Rust's incremental hash proves the protocol stream; this
        // disk pass catches truncated or corrupted quarantine writes as well.
        let onDisk: (size: UInt64, sha256: String)
        do {
            onDisk = try IOSFileChunker.sha256Hex(ofFileAt: quarantineURL, maxBytes: offer.size)
        } catch {
            discard()
            throw StoreError.ioFailure
        }
        guard onDisk.size == offer.size, onDisk.sha256 == offer.sha256 else {
            discard()
            throw StoreError.integrityMismatch
        }
        let verificationResult = ecosys_ios_file_receiver_finish(core)
        guard verificationResult == 0 else {
            discard()
            throw StoreError.integrityMismatch
        }
        do {
            let received = try Self.receivedDirectory()
            let destination = Self.nonCollidingURL(
                directory: received,
                preferredName: offer.fileName
            )
            try FileManager.default.moveItem(at: quarantineURL, to: destination)
            self.quarantineURL = nil
            completed = true
            closeCore()
            return destination
        } catch {
            discard()
            throw StoreError.ioFailure
        }
    }

    func discard() {
        try? handle?.close()
        handle = nil
        if let quarantineURL {
            try? FileManager.default.removeItem(at: quarantineURL)
        }
        quarantineURL = nil
        closeCore()
        completed = true
    }

    private func closeCore() {
        guard let core else { return }
        ecosys_ios_file_receiver_free(core)
        self.core = nil
    }

    nonisolated static func defaultAvailableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage {
            return important
        }
        return values?.volumeAvailableCapacity.map { Int64($0) }
    }

    /// No partial-file resume is part of the initial protocol. On a fresh app
    /// launch every leftover `.part` file is therefore deleted so no stale
    /// quarantine data can later be mistaken for an active transfer.
    nonisolated static func purgeStaleQuarantineFiles() {
        guard let directory = try? quarantineDirectory(),
              let entries = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: nil,
                options: []
              ) else {
            return
        }
        for entry in entries where entry.pathExtension == "part" {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    nonisolated static func quarantineDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let directory = root.appendingPathComponent("Ecosys/Quarantine", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes(
            [.protectionKey: ShareHandoffConstants.fileProtection],
            ofItemAtPath: directory.path
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try? mutable.setResourceValues(values)
        return directory
    }

    nonisolated private static func receivedDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let directory = root.appendingPathComponent("Received Files", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    nonisolated private static func nonCollidingURL(directory: URL, preferredName: String) -> URL {
        let base = (preferredName as NSString).deletingPathExtension
        let ext = (preferredName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(preferredName, isDirectory: false)
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
            candidate = directory.appendingPathComponent(name, isDirectory: false)
            suffix += 1
        }
        return candidate
    }

    deinit {
        if let handle { try? handle.close() }
        if let quarantineURL { try? FileManager.default.removeItem(at: quarantineURL) }
        if let core { ecosys_ios_file_receiver_free(core) }
    }
}

/// Builds outbound `file.*` envelopes through the Rust core. Rust derives the
/// sender from the local Noise static public key and validates the payload with
/// the same schema used for inbound messages.
enum IOSFileMessageEncoder {
    static func offer(
        localPublicKey: Data,
        localPrivateKey: Data,
        offer: IOSIncomingFileOffer,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
        let timestampMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        return try IOSNoiseMessageEncoder.fileOffer(
            localPublicKey: localPublicKey,
            localPrivateKey: localPrivateKey,
            messageID: messageID,
            timestampMs: timestampMs,
            transferID: offer.transferID,
            fileName: offer.fileName,
            size: offer.size,
            chunks: offer.chunks,
            sha256: offer.sha256
        )
    }

    static func accept(
        localPublicKey: Data,
        transferID: String,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
        try encode(
            type: "file.accept",
            payload: ["transferId": transferID],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func reject(
        localPublicKey: Data,
        transferID: String,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
        try encode(
            type: "file.reject",
            payload: ["transferId": transferID],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func chunk(
        localPublicKey: Data,
        transferID: String,
        index: UInt32,
        data: Data,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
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

    static func ack(
        localPublicKey: Data,
        transferID: String,
        index: UInt32,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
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

    static func finish(
        localPublicKey: Data,
        transferID: String,
        sha256: String,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
        try encode(
            type: "file.finish",
            payload: ["transferId": transferID, "sha256": sha256],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func complete(
        localPublicKey: Data,
        transferID: String,
        sha256: String,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
        try encode(
            type: "file.complete",
            payload: ["transferId": transferID, "sha256": sha256],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func cancel(
        localPublicKey: Data,
        transferID: String,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
        try encode(
            type: "file.cancel",
            payload: ["transferId": transferID],
            messageID: messageID,
            localPublicKey: localPublicKey
        )
    }

    static func error(
        localPublicKey: Data,
        transferID: String,
        code: IOSFileTransferErrorCode,
        message: String? = nil,
        messageID: String = IOSFileTransferRules.randomMessageID()
    ) throws -> Data {
        var payload: [String: Any] = [
            "transferId": transferID,
            "code": code.rawValue
        ]
        if let message, !message.isEmpty {
            var filtered = ""
            for scalar in message.unicodeScalars where !CharacterSet.controlCharacters.contains(scalar) {
                filtered += String(scalar)
            }
            while filtered.utf8.count > IOSFileTransferRules.maxErrorMessageBytes && !filtered.isEmpty {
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
        guard localPublicKey.count == 32 else { throw IOSNoiseError.invalidIdentity }
        let payloadData: Data
        do {
            payloadData = try JSONSerialization.data(withJSONObject: payload, options: [])
        } catch {
            throw IOSNoiseError.invalidBuffer
        }
        guard payloadData.count <= 60 * 1024 else { throw IOSNoiseError.invalidBuffer }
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
