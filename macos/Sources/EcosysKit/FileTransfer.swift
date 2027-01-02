import Foundation

/// Owns the private quarantine file for one incoming offer. Rust validates the
/// offer and every chunk before this class writes bytes. Nothing is opened
/// before the user accepts; a verified file is moved into the selected receive
/// folder under a safe non-colliding name.
final class QuarantineReceiver {
    enum StoreError: Error, LocalizedError, Equatable {
        case invalidOffer
        case notAccepted
        case invalidChunk
        case ioFailure
        case insufficientSpace

        var errorDescription: String? {
            switch self {
            case .invalidOffer: return L10n.shared.t("error.invalid_offer")
            case .notAccepted: return L10n.shared.t("error.invalid_transfer")
            case .invalidChunk: return L10n.shared.t("error.invalid_chunk")
            case .ioFailure: return L10n.shared.t("error.io_failure")
            case .insufficientSpace: return L10n.shared.t("error.no_space")
            }
        }
    }

    private let offer: IncomingFileOffer
    private let destinationDirectory: URL
    private let capacityProvider: (URL) -> Int64?
    private var core: RustFileReceiver?
    private var quarantineURL: URL?
    private var handle: FileHandle?
    private var accepted = false
    private var completed = false

    init(
        offer: IncomingFileOffer,
        destinationDirectory: URL,
        capacityProvider: @escaping (URL) -> Int64? = QuarantineReceiver.defaultAvailableCapacity
    ) throws {
        self.offer = offer
        self.destinationDirectory = destinationDirectory
        self.capacityProvider = capacityProvider
        do {
            self.core = try RustFileReceiver(offer: offer)
        } catch {
            throw StoreError.invalidOffer
        }
    }

    var isAccepted: Bool { accepted }

    /// Call only after the user explicitly accepted the offer in the UI.
    func accept() throws {
        guard let core, !accepted, !completed else { throw StoreError.notAccepted }
        do {
            let directory = try Self.quarantineDirectory()
            let required = Int64(offer.size) + 1024 * 1024
            if let available = capacityProvider(directory), available < required {
                throw StoreError.insufficientSpace
            }
            do {
                try core.accept()
            } catch {
                throw StoreError.invalidOffer
            }
            let url = directory.appendingPathComponent(UUID().uuidString + ".part", isDirectory: false)
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: nil) else {
                throw StoreError.ioFailure
            }
            self.quarantineURL = url
            self.handle = try FileHandle(forWritingTo: url)
            self.accepted = true
        } catch {
            discard()
            throw error
        }
    }

    /// Rust must accept the exact next chunk before any bytes are persisted.
    /// Returns true when new bytes were written and false for an exact
    /// duplicate retransmission that must only be acknowledged again.
    @discardableResult
    func appendChunk(index: UInt32, data: Data) throws -> Bool {
        guard accepted, !completed else {
            throw StoreError.notAccepted
        }
        guard let core, let handle,
              !data.isEmpty, data.count <= FileTransferRules.chunkBytes else {
            discard()
            throw StoreError.invalidChunk
        }
        let isNew: Bool
        do {
            isNew = try core.acceptChunk(index: index, data: data)
        } catch {
            discard()
            throw StoreError.invalidChunk
        }
        if !isNew {
            return false
        }
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            discard()
            throw StoreError.ioFailure
        }
    }

    /// Verify the Rust-side byte count and SHA-256, independently re-hash the
    /// bytes on disk, then publish into the selected receive folder.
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

        let onDisk: (size: UInt64, sha256: String)
        do {
            onDisk = try FileChunker.sha256Hex(ofFileAt: quarantineURL, maxBytes: FileTransferRules.maxFileBytes)
        } catch {
            discard()
            throw StoreError.ioFailure
        }
        guard onDisk.size == offer.size, onDisk.sha256 == offer.sha256 else {
            discard()
            throw StoreError.invalidChunk
        }
        do {
            try core.finish()
        } catch {
            discard()
            throw StoreError.invalidChunk
        }

        do {
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
            guard let destination = FileSafety.nonCollidingURL(in: destinationDirectory, preferredName: offer.fileName) else {
                discard()
                throw StoreError.ioFailure
            }
            do {
                try FileManager.default.moveItem(at: quarantineURL, to: destination)
            } catch {
                // Cross-volume fallback: copy, remove quarantine, keep destination unique.
                guard let fallback = FileSafety.nonCollidingURL(in: destinationDirectory, preferredName: offer.fileName) else {
                    discard()
                    throw StoreError.ioFailure
                }
                try FileManager.default.copyItem(at: quarantineURL, to: fallback)
                try? FileManager.default.removeItem(at: quarantineURL)
                self.quarantineURL = nil
                self.completed = true
                closeCore()
                return fallback
            }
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
        core?.close()
        core = nil
    }

    deinit {
        try? handle?.close()
        if let quarantineURL, !completed {
            try? FileManager.default.removeItem(at: quarantineURL)
        }
        core?.close()
    }

    static func defaultAvailableCapacity(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        if let important = values?.volumeAvailableCapacityForImportantUsage {
            return important
        }
        return values?.volumeAvailableCapacity.map { Int64($0) }
    }

    /// No partial-file resume exists in protocol v1. Leftover `.part` files
    /// from an earlier run are deleted at launch so stale quarantine data can
    /// never be mistaken for an active transfer.
    static func purgeStaleQuarantineFiles() {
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

    static func quarantineDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let directory = root.appendingPathComponent("Ecosys/Quarantine", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try? mutable.setResourceValues(values)
        return directory
    }
}
