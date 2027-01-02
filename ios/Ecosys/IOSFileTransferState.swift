import Foundation
import CryptoKit

enum IOSFileChunkError: Error, LocalizedError, Equatable {
    case unreadable
    case notRegularFile
    case tooLarge
    case invalidIndex
    case sizeMismatch
    case ioFailure

    var errorDescription: String? {
        switch self {
        case .unreadable: return "Die Datei kann nicht gelesen werden."
        case .notRegularFile: return "Die Datei ist keine reguläre Datei."
        case .tooLarge: return "Die Datei überschreitet das Größenlimit von 100 MiB."
        case .invalidIndex: return "Der angeforderte Chunk-Index ist ungültig."
        case .sizeMismatch: return "Die Dateigröße hat sich geändert."
        case .ioFailure: return "Die Datei konnte nicht gelesen werden."
        }
    }
}

struct IOSFileChunk: Equatable, Sendable {
    let index: UInt32
    let offset: UInt64
    let length: Int
}

enum IOSFileChunker {
    static func chunks(for size: UInt64) -> [IOSFileChunk] {
        guard let count = IOSFileTransferRules.chunkCount(for: size) else { return [] }
        return (0..<count).map { index in
            let offset = UInt64(index) * UInt64(IOSFileTransferRules.chunkBytes)
            let remaining = size - offset
            return IOSFileChunk(
                index: index,
                offset: offset,
                length: Int(min(remaining, UInt64(IOSFileTransferRules.chunkBytes)))
            )
        }
    }

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(ofFileAt url: URL, maxBytes: UInt64 = IOSFileTransferRules.maxFileBytes) throws -> (size: UInt64, sha256: String) {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw IOSFileChunkError.notRegularFile }
        if let reported = values?.fileSize, reported < 0 || UInt64(reported) > maxBytes {
            throw IOSFileChunkError.tooLarge
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw IOSFileChunkError.unreadable }
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: UInt64 = 0
        do {
            while true {
                let data = try handle.read(upToCount: 64 * 1024) ?? Data()
                if data.isEmpty { break }
                total += UInt64(data.count)
                if total > maxBytes { throw IOSFileChunkError.tooLarge }
                hasher.update(data: data)
            }
        } catch let error as IOSFileChunkError {
            throw error
        } catch {
            throw IOSFileChunkError.ioFailure
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, digest)
    }
}

/// Streaming sender-side file reader. It validates size and computes the
/// SHA-256 before the first offer; chunks are read in strict 32 KiB order.
final class IOSFileChunkSource {
    let url: URL
    let size: UInt64
    let chunks: UInt32
    let sha256: String
    private var handle: FileHandle?

    init(url: URL) throws {
        self.url = url
        let digestResult = try IOSFileChunker.sha256Hex(ofFileAt: url)
        guard let count = IOSFileTransferRules.chunkCount(for: digestResult.size) else {
            throw IOSFileChunkError.tooLarge
        }
        self.size = digestResult.size
        self.sha256 = digestResult.sha256
        self.chunks = count
        do {
            self.handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw IOSFileChunkError.unreadable
        }
    }

    deinit {
        close()
    }

    func close() {
        try? handle?.close()
        handle = nil
    }

    func readChunk(at index: UInt32) throws -> Data {
        guard let handle else { throw IOSFileChunkError.unreadable }
        guard let length = IOSFileTransferRules.chunkLength(forFileSize: size, index: index) else {
            throw IOSFileChunkError.invalidIndex
        }
        let offset = UInt64(index) * UInt64(IOSFileTransferRules.chunkBytes)
        let data: Data
        do {
            try handle.seek(toOffset: offset)
            data = try handle.read(upToCount: length) ?? Data()
        } catch {
            throw IOSFileChunkError.ioFailure
        }
        guard data.count == length else { throw IOSFileChunkError.ioFailure }
        return data
    }
}

enum IOSFileSenderEvent: Equatable, Sendable {
    case start
    case accepted
    /// Receiver already persisted `offset` chunks and asks to continue there.
    case acceptedOffset(offset: UInt32)
    case ack(index: UInt32)
    case complete(sha256: String)
    case timeout
    case cancel
    case peerError(code: String)
    case disconnected
}

enum IOSFileSenderEffect: Equatable, Sendable {
    case sendOffer
    case sendChunk(index: UInt32)
    case sendFinish
    case succeeded
    case cancelled
    case failed(String)
    case none
}

/// Bounded per-file sender state machine.
///
/// The sender sends one accepted file chunk at a time and advances only after
/// an authenticated `file.ack`. Timeouts retransmit the same offer/chunk/finish
/// at most `maxAttempts` times. Completion is reported only after an
/// authenticated `file.complete` with the expected transfer ID and SHA-256.
struct IOSFileSenderStateMachine: Equatable {
    enum Phase: Equatable, Sendable {
        case idle
        case awaitingAccept(attempts: Int)
        case awaitingAck(index: UInt32, attempts: Int)
        case awaitingComplete(attempts: Int)
        case completed
        case cancelled
        case failed(code: String)
    }

    let offer: IOSIncomingFileOffer
    let maxAttempts: Int
    private(set) var phase: Phase = .idle

    init(offer: IOSIncomingFileOffer, maxAttempts: Int = 3) {
        self.offer = offer
        self.maxAttempts = max(1, maxAttempts)
    }

    var isTerminal: Bool {
        switch phase {
        case .completed, .cancelled, .failed: return true
        default: return false
        }
    }

    var currentChunkIndex: UInt32? {
        if case .awaitingAck(let index, _) = phase { return index }
        return nil
    }

    mutating func handle(_ event: IOSFileSenderEvent) -> IOSFileSenderEffect {
        switch event {
        case .start:
            guard phase == .idle else { return .none }
            guard IOSFileTransferRules.isValidTransferID(offer.transferID),
                  IOSFileTransferRules.isValidFileName(offer.fileName),
                  IOSFileTransferRules.isValidSHA256(offer.sha256),
                  offer.size <= IOSFileTransferRules.maxFileBytes,
                  let expectedChunks = IOSFileTransferRules.chunkCount(for: offer.size),
                  expectedChunks == offer.chunks else {
                phase = .failed(code: "invalid_offer")
                return .failed("invalid_offer")
            }
            phase = .awaitingAccept(attempts: 1)
            return .sendOffer

        case .accepted:
            return handleAccepted(offset: 0)

        case .acceptedOffset(let offset):
            return handleAccepted(offset: offset)

        case .ack(let index):
            guard case .awaitingAck(let expected, _) = phase else { return .none }
            if index == expected {
                let next = expected + 1
                if next >= offer.chunks {
                    phase = .awaitingComplete(attempts: 1)
                    return .sendFinish
                }
                phase = .awaitingAck(index: next, attempts: 1)
                return .sendChunk(index: next)
            }
            if index < expected {
                // Duplicate or stale acknowledgement: ignore safely.
                return .none
            }
            phase = .failed(code: "protocol_error")
            return .failed("protocol_error")

        case .complete(let sha256):
            guard case .awaitingComplete = phase else { return .none }
            guard sha256 == offer.sha256 else {
                phase = .failed(code: "hash_mismatch")
                return .failed("hash_mismatch")
            }
            phase = .completed
            return .succeeded

        case .timeout:
            switch phase {
            case .awaitingAccept(let attempts):
                guard attempts < maxAttempts else {
                    phase = .failed(code: "timeout")
                    return .failed("timeout")
                }
                phase = .awaitingAccept(attempts: attempts + 1)
                return .sendOffer
            case .awaitingAck(let index, let attempts):
                guard attempts < maxAttempts else {
                    phase = .failed(code: "timeout")
                    return .failed("timeout")
                }
                phase = .awaitingAck(index: index, attempts: attempts + 1)
                return .sendChunk(index: index)
            case .awaitingComplete(let attempts):
                guard attempts < maxAttempts else {
                    phase = .failed(code: "timeout")
                    return .failed("timeout")
                }
                phase = .awaitingComplete(attempts: attempts + 1)
                return .sendFinish
            default:
                return .none
            }

        case .cancel:
            switch phase {
            case .completed, .cancelled, .failed:
                return .none
            default:
                phase = .cancelled
                return .cancelled
            }

        case .peerError(let code):
            switch phase {
            case .completed, .cancelled, .failed:
                return .none
            default:
                let normalized = IOSFileTransferErrorCode(rawValue: code)?.rawValue ?? "protocol_error"
                phase = .failed(code: normalized)
                return .failed(normalized)
            }

        case .disconnected:
            switch phase {
            case .completed, .cancelled, .failed:
                return .none
            default:
                phase = .failed(code: "connection_lost")
                return .failed("connection_lost")
            }
        }
    }

    /// Accepts an offer with a resume offset in chunks. Offsets above the
    /// offered chunk count fail closed as a protocol error.
    private mutating func handleAccepted(offset: UInt32) -> IOSFileSenderEffect {
        guard case .awaitingAccept = phase else { return .none }
        guard offset <= offer.chunks else {
            phase = .failed(code: "protocol_error")
            return .failed("protocol_error")
        }
        if offset >= offer.chunks {
            phase = .awaitingComplete(attempts: 1)
            return .sendFinish
        }
        phase = .awaitingAck(index: offset, attempts: 1)
        return .sendChunk(index: offset)
    }
}

/// Persistent snapshot of the active outgoing transfer. It never contains file
/// bytes, keys or peer identifiers that could be used as cryptographic proof.
struct PersistedTransferState: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case claimed
        case scanning
        case deviceSelected
        case connecting
        case awaitingSAS
        case authenticated
        case transferring
        case completed
        case failed
        case cancelled
        case interrupted

        var isInProgress: Bool {
            switch self {
            case .claimed, .scanning, .deviceSelected, .connecting, .awaitingSAS, .authenticated, .transferring:
                return true
            case .completed, .failed, .cancelled, .interrupted:
                return false
            }
        }
    }

    static let currentVersion = 1

    let version: Int
    let jobTransferID: String
    var phase: Phase
    var completedItemIDs: [String]
    var currentItemIndex: Int
    var bytesTransferred: Int64
    var totalBytes: Int64
    var peerName: String?
    var updatedAtMillis: Int64
    var errorMessage: String?

    init(
        jobTransferID: String,
        phase: Phase,
        completedItemIDs: [String] = [],
        currentItemIndex: Int = 0,
        bytesTransferred: Int64 = 0,
        totalBytes: Int64 = 0,
        peerName: String? = nil,
        updatedAtMillis: Int64 = ShareHandoffValidator.nowMillis(),
        errorMessage: String? = nil
    ) {
        self.version = PersistedTransferState.currentVersion
        self.jobTransferID = jobTransferID
        self.phase = phase
        self.completedItemIDs = completedItemIDs
        self.currentItemIndex = currentItemIndex
        self.bytesTransferred = bytesTransferred
        self.totalBytes = totalBytes
        self.peerName = peerName
        self.updatedAtMillis = updatedAtMillis
        self.errorMessage = errorMessage
    }

    func validate() -> Bool {
        guard version == PersistedTransferState.currentVersion,
              ShareHandoffValidator.isValidTransferID(jobTransferID),
              updatedAtMillis > 0,
              currentItemIndex >= 0,
              currentItemIndex <= ShareHandoffConstants.maxItems,
              bytesTransferred >= 0,
              totalBytes >= 0,
              totalBytes <= ShareHandoffConstants.maxTotalBytes,
              bytesTransferred <= totalBytes,
              completedItemIDs.count <= ShareHandoffConstants.maxItems else {
            return false
        }
        let unique = Set(completedItemIDs)
        guard unique.count == completedItemIDs.count else { return false }
        guard completedItemIDs.allSatisfy({ ShareHandoffValidator.isValidItemID($0) }) else { return false }
        if let errorMessage, errorMessage.utf8.count > 512 { return false }
        if let peerName, peerName.utf8.count > 128 { return false }
        return true
    }
}

/// Protected, atomic persistence for the active outgoing transfer.
final class TransferStateStore {
    static let interruptMessage = "Die App wurde während des Transfers beendet. Bereits empfangene Teile bleiben gespeichert und können in der Liste „Abgebrochene Übertragungen“ fortgesetzt oder verworfen werden."

    let fileURL: URL
    private let directoryURL: URL

    init(baseDirectory: URL? = nil) throws {
        let root: URL
        if let baseDirectory {
            root = baseDirectory.standardizedFileURL
        } else {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            root = support.appendingPathComponent("Ecosys/TransferState", isDirectory: true)
        }
        self.directoryURL = root
        self.fileURL = root.appendingPathComponent("active-transfer.json", isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes(
                [.protectionKey: ShareHandoffConstants.fileProtection],
                ofItemAtPath: root.path
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var mutable = root
            try? mutable.setResourceValues(values)
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    func load() -> PersistedTransferState? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: fileURL.path) else {
            return nil
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            clear()
            return nil
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size > 0, size <= 64 * 1024 else {
            clear()
            return nil
        }
        guard let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(PersistedTransferState.self, from: data),
              state.validate() else {
            clear()
            return nil
        }
        return state
    }

    func save(_ state: PersistedTransferState) throws {
        guard state.validate() else { throw ShareHandoffError.invalidManifest("Transferzustand ungültig") }
        let data = try JSONEncoder().encode(state)
        guard data.count <= 64 * 1024 else { throw ShareHandoffError.ioFailure }
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
            try? FileManager.default.setAttributes(
                [.protectionKey: ShareHandoffConstants.fileProtection],
                ofItemAtPath: fileURL.path
            )
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// A process that stopped while a transfer was in flight cannot continue
    /// the Noise session or a partial file. The state is marked interrupted so
    /// the UI can explain the situation and offer a clean retry.
    static func reconcileAfterRelaunch(_ state: PersistedTransferState) -> PersistedTransferState {
        guard state.phase.isInProgress else { return state }
        var next = state
        next.phase = .interrupted
        next.errorMessage = interruptMessage
        next.updatedAtMillis = ShareHandoffValidator.nowMillis()
        return next
    }
}
