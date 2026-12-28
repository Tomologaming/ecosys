import Foundation

/// A pending offer is display-only until the user explicitly accepts it.
struct IOSIncomingFileOffer: Equatable {
    let transferID: String
    let fileName: String
    let size: UInt64
    let chunks: UInt32
    let sha256: String
}

enum IOSFileTransferStage: Equatable {
    case idle
    case preparing
    case offerPending
    case waitingForAccept
    case sending
    case receiving
    case sent
    case completed
    case rejected
    case failed
    case aborted
}

struct IOSIncomingFileState: Equatable {
    var stage: IOSFileTransferStage = .idle
    var offer: IOSIncomingFileOffer?
    var receivedBytes: UInt64 = 0
    var savedPath: String?
    var statusText: String = "Bereit für eingehende Dateien."
}

struct IOSOutgoingFileState: Equatable {
    var stage: IOSFileTransferStage = .idle
    var fileName: String = ""
    var size: UInt64 = 0
    var sentBytes: UInt64 = 0
    var statusText: String = "Bereit zum Senden."
}

/// Local rules that mirror the bounded protocol v1 file rules for the iOS UI.
/// Rust still validates every offer, chunk and digest before any bytes are trusted.
enum IOSFileTransferRules {
    static let maxFileBytes: UInt64 = 100 * 1024 * 1024
    static let chunkBytes: UInt32 = 32 * 1024
    static let maxFileNameBytes = 255

    static func chunkCount(for size: UInt64) -> UInt32 {
        guard size > 0 else { return 0 }
        return UInt32((size + UInt64(chunkBytes) - 1) / UInt64(chunkBytes))
    }

    static func isValidFileName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxFileNameBytes,
              value != ".", value != "..", !value.hasPrefix("."),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        for scalar in value.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) { return false }
            if scalar == "/" || scalar == "\\" || scalar == ":" { return false }
        }
        return true
    }

    /// Maps a picked file name to a protocol-safe offer name.
    static func safeOfferFileName(_ preferred: String?) -> String {
        let raw = preferred ?? ""
        var name = ""
        for character in raw {
            if character.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || $0 == "/" || $0 == "\\" || $0 == ":"
            }) {
                name.append("_")
            } else {
                name.append(character)
            }
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == "." || name == ".." {
            name = "Datei"
        }
        while name.utf8.count > maxFileNameBytes, !name.isEmpty {
            name.removeLast()
        }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Datei" : name
    }

    /// Maps a peer display name to a safe local file name; never a path.
    static func safeLocalFileName(_ peerFileName: String) -> String {
        var name = ""
        for character in peerFileName {
            if character.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0) || $0 == "/" || $0 == "\\" || $0 == ":"
            }) {
                name.append("_")
            } else {
                name.append(character)
            }
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.isEmpty { name = "Datei" }
        while name.utf8.count > maxFileNameBytes, !name.isEmpty {
            name.removeLast()
        }
        return name.isEmpty ? "Datei" : name
    }

    static func formatSize(_ bytes: UInt64) -> String {
        if bytes < 1024 {
            return "\(bytes) Bytes"
        }
        let units = ["KB", "MB", "GB"]
        var value = Double(bytes)
        var unit = -1
        repeat {
            value /= 1024.0
            unit += 1
        } while value >= 1024.0 && unit < units.count - 1
        let number = String(format: "%.1f", locale: Locale(identifier: "de_DE"), value)
        return "\(number) \(units[unit])"
    }
}

/// Owns the iOS private quarantine file. The Rust receiver validates every chunk
/// and hashes the exact bytes before this store writes them. Nothing is opened
/// automatically; a verified file is only moved into the app's Received Files folder.
final class IOSFileQuarantineReceiver {
    enum StoreError: Error, LocalizedError {
        case invalidOffer
        case notAccepted
        case invalidChunk
        case ioFailure

        var errorDescription: String? {
            switch self {
            case .invalidOffer: return "Das Dateiangebot ist ungültig."
            case .notAccepted: return "Die Datei wurde noch nicht angenommen."
            case .invalidChunk: return "Der Datei-Chunk ist ungültig."
            case .ioFailure: return "Die Datei konnte nicht sicher gespeichert werden."
            }
        }
    }

    private let offer: IOSIncomingFileOffer
    private var core: OpaquePointer?
    private var quarantineURL: URL?
    private var handle: FileHandle?
    private var accepted = false
    private var completed = false

    init(offer: IOSIncomingFileOffer) throws {
        self.offer = offer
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

    /// Call only after the user has accepted the offer in the UI.
    func accept() throws {
        guard let core, !accepted, !completed else { throw StoreError.notAccepted }
        try checkCore(ecosys_ios_file_receiver_accept(core))

        do {
            let directory = try Self.quarantineDirectory()
            let url = directory.appendingPathComponent(UUID().uuidString + ".part", isDirectory: false)
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [
                .protectionKey: FileProtectionType.complete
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
    func appendChunk(index: UInt32, base64: String) throws {
        guard accepted, !completed, let core, let handle,
              let bytes = Data(base64Encoded: base64, options: []),
              !bytes.isEmpty, bytes.count <= 32 * 1024 else {
            discard()
            throw StoreError.invalidChunk
        }

        let result = bytes.withUnsafeBytes { raw in
            ecosys_ios_file_receiver_accept_chunk(
                core, index,
                raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count
            )
        }
        do {
            try checkCore(result)
            try handle.write(contentsOf: bytes)
        } catch {
            discard()
            throw error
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
            try checkCore(ecosys_ios_file_receiver_finish(core))

            let received = try Self.receivedDirectory()
            let destination = Self.nonCollidingURL(
                directory: received,
                preferredName: IOSFileTransferRules.safeLocalFileName(offer.fileName)
            )
            try FileManager.default.moveItem(at: quarantineURL, to: destination)
            self.quarantineURL = nil
            completed = true
            closeCore()
            return destination
        } catch {
            discard()
            throw error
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

    private static func quarantineDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let directory = root.appendingPathComponent("Ecosys/Quarantine", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = directory
        try mutable.setResourceValues(values)
        return directory
    }

    private static func receivedDirectory() throws -> URL {
        let root = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let directory = root.appendingPathComponent("Received Files", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private static func nonCollidingURL(directory: URL, preferredName: String) -> URL {
        let base = (preferredName as NSString).deletingPathExtension
        let ext = (preferredName as NSString).pathExtension
        var candidate = directory.appendingPathComponent(preferredName)
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
            candidate = directory.appendingPathComponent(name)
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
