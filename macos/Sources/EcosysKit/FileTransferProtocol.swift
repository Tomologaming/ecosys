import CryptoKit
import Foundation

/// A pending file offer. Display-only until the user explicitly accepts it.
struct IncomingFileOffer: Equatable {
    let transferID: String
    let fileName: String
    let size: UInt64
    let chunks: UInt32
    let sha256: String
}

/// Protocol constants matching `core/src/file_transfer.rs` and
/// `core/src/message.rs`. Kept in Swift for UI preflight checks and unit tests;
/// Rust remains the authoritative validator for inbound envelopes.
enum FileTransferRules {
    static let maxFileBytes: UInt64 = 100 * 1024 * 1024
    static let chunkBytes = 32 * 1024
    static let maxChunks: UInt32 = 3200
    static let maxFileNameBytes = 255
    static let maxIdentifierBytes = 128
    static let maxChunkBase64Bytes = 44 * 1024
    static let maxErrorCodeBytes = 32
    static let maxErrorMessageBytes = 200

    static func chunkCount(for size: UInt64) -> UInt32? {
        guard size <= maxFileBytes else { return nil }
        let count = (size + UInt64(chunkBytes) - 1) / UInt64(chunkBytes)
        guard count <= UInt64(maxChunks) else { return nil }
        return UInt32(count)
    }

    static func chunkLength(forFileSize size: UInt64, index: UInt32) -> Int? {
        guard let count = chunkCount(for: size), index < count else { return nil }
        let offset = UInt64(index) * UInt64(chunkBytes)
        guard offset <= size else { return nil }
        let remaining = size - offset
        return Int(min(remaining, UInt64(chunkBytes)))
    }

    static func isValidIdentifier(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxIdentifierBytes else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (
                CharacterSet.alphanumerics.contains(scalar)
                    || scalar == "_" || scalar == "-" || scalar == "." || scalar == ":"
            )
        }
    }

    static func isValidTransferID(_ value: String) -> Bool {
        isValidIdentifier(value)
    }

    static func isValidFileName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxFileNameBytes else { return false }
        guard value != ".", value != "..", !value.hasPrefix(".") else { return false }
        guard value == value.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !value.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar)
                || scalar == "/" || scalar == "\\" || scalar == ":"
        }
    }

    static func isValidSHA256(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
    }

    static func randomTransferID() -> String {
        UUID().uuidString.lowercased()
    }

    static func randomMessageID() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }
}

enum FileTransferErrorCode: String, CaseIterable {
    case busy
    case declined
    case cancelled
    case noSpace = "no_space"
    case ioFailure = "io_failure"
    case invalidTransfer = "invalid_transfer"
    case invalidChunk = "invalid_chunk"
    case hashMismatch = "hash_mismatch"
    case sizeMismatch = "size_mismatch"
    case timeout
    case protocolError = "protocol_error"
    case unsupported
    case connectionLost = "connection_lost"
    case invalidOffer = "invalid_offer"

    var userMessage: String {
        let key = "error.\(rawValue)"
        let localized = L10n.shared.t(key)
        return localized == key ? L10n.shared.t("error.unknown") : localized
    }
}

/// Parsed `file.*` application message. The envelope has already passed Rust
/// Noise authentication, peer binding, schema validation and replay checks.
enum FileTransferWire: Equatable {
    case offer(IncomingFileOffer)
    case accept(transferID: String)
    case reject(transferID: String)
    case chunk(transferID: String, index: UInt32, data: Data)
    case ack(transferID: String, index: UInt32)
    case finish(transferID: String, sha256: String)
    case complete(transferID: String, sha256: String)
    case cancel(transferID: String)
    case error(transferID: String, code: FileTransferErrorCode, message: String?)

    var transferID: String {
        switch self {
        case .offer(let offer): return offer.transferID
        case .accept(let transferID), .reject(let transferID), .cancel(let transferID):
            return transferID
        case .chunk(let transferID, _, _), .ack(let transferID, _):
            return transferID
        case .finish(let transferID, _), .complete(let transferID, _):
            return transferID
        case .error(let transferID, _, _):
            return transferID
        }
    }
}

/// Presentation parser for authenticated envelopes. It never authenticates
/// anything itself; it only runs on plaintext that Rust already validated and
/// binds to the Noise peer.
enum FileTransferWireParser {
    static func parse(envelopeData: Data) -> FileTransferWire? {
        guard let object = try? JSONSerialization.jsonObject(with: envelopeData),
              let envelope = object as? [String: Any] else {
            return nil
        }
        return parse(envelope: envelope)
    }

    static func parse(envelope: [String: Any]) -> FileTransferWire? {
        guard envelope["protocol"] as? String == "ecosys/1",
              let type = envelope["type"] as? String,
              let payload = envelope["payload"] as? [String: Any],
              let messageID = envelope["messageId"] as? String,
              FileTransferRules.isValidIdentifier(messageID),
              let sender = envelope["sender"] as? String,
              sender.hasPrefix("noise-"),
              let timestamp = envelope["timestamp"] as? NSNumber,
              !isBoolean(timestamp),
              timestamp.int64Value >= 0 else {
            return nil
        }

        switch type {
        case "file.offer", "file.start":
            guard let offer = parseOffer(payload) else { return nil }
            return .offer(offer)
        case "file.accept":
            guard let transferID = transferID(payload) else { return nil }
            return .accept(transferID: transferID)
        case "file.reject":
            guard let transferID = transferID(payload) else { return nil }
            return .reject(transferID: transferID)
        case "file.cancel":
            guard let transferID = transferID(payload) else { return nil }
            return .cancel(transferID: transferID)
        case "file.chunk":
            guard let transferID = transferID(payload),
                  let indexValue = unsigned(payload["index"]),
                  indexValue < UInt64(FileTransferRules.maxChunks),
                  let base64 = payload["data"] as? String,
                  !base64.isEmpty,
                  base64.utf8.count <= FileTransferRules.maxChunkBase64Bytes,
                  let data = Data(base64Encoded: base64, options: []),
                  !data.isEmpty,
                  data.count <= FileTransferRules.chunkBytes else {
                return nil
            }
            return .chunk(transferID: transferID, index: UInt32(indexValue), data: data)
        case "file.ack":
            guard let transferID = transferID(payload),
                  let indexValue = unsigned(payload["index"]),
                  indexValue < UInt64(FileTransferRules.maxChunks) else {
                return nil
            }
            return .ack(transferID: transferID, index: UInt32(indexValue))
        case "file.finish":
            guard let transferID = transferID(payload),
                  let sha = payload["sha256"] as? String,
                  FileTransferRules.isValidSHA256(sha) else {
                return nil
            }
            return .finish(transferID: transferID, sha256: sha)
        case "file.complete":
            guard let transferID = transferID(payload),
                  let sha = payload["sha256"] as? String,
                  FileTransferRules.isValidSHA256(sha) else {
                return nil
            }
            return .complete(transferID: transferID, sha256: sha)
        case "file.error":
            guard let transferID = transferID(payload),
                  let codeString = payload["code"] as? String,
                  codeString.utf8.count <= FileTransferRules.maxErrorCodeBytes,
                  let code = FileTransferErrorCode(rawValue: codeString) else {
                return nil
            }
            var message: String?
            if let raw = payload["message"] {
                guard let text = raw as? String,
                      !text.isEmpty,
                      text.utf8.count <= FileTransferRules.maxErrorMessageBytes,
                      !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    return nil
                }
                message = text
            }
            return .error(transferID: transferID, code: code, message: message)
        default:
            return nil
        }
    }

    private static func parseOffer(_ payload: [String: Any]) -> IncomingFileOffer? {
        guard let transferID = transferID(payload),
              let fileName = payload["fileName"] as? String,
              FileTransferRules.isValidFileName(fileName),
              let size = unsigned(payload["size"]),
              size <= FileTransferRules.maxFileBytes,
              let chunks = unsigned(payload["chunks"]),
              chunks <= UInt64(FileTransferRules.maxChunks),
              let expectedChunks = FileTransferRules.chunkCount(for: size),
              UInt64(expectedChunks) == chunks,
              let sha256 = payload["sha256"] as? String,
              FileTransferRules.isValidSHA256(sha256) else {
            return nil
        }
        return IncomingFileOffer(
            transferID: transferID,
            fileName: fileName,
            size: size,
            chunks: UInt32(chunks),
            sha256: sha256
        )
    }

    private static func transferID(_ payload: [String: Any]) -> String? {
        guard let value = payload["transferId"] as? String,
              FileTransferRules.isValidTransferID(value) else {
            return nil
        }
        return value
    }

    private static func unsigned(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, !isBoolean(number) else { return nil }
        let doubleValue = number.doubleValue
        guard doubleValue.isFinite,
              doubleValue >= 0,
              doubleValue.rounded() == doubleValue,
              doubleValue <= Double(UInt64.max) else {
            return nil
        }
        return number.uint64Value
    }

    private static func isBoolean(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }
}

/// Safe file system helpers. File names from the wire are already validated by
/// Rust and `FileTransferRules`; these helpers make sure a destination can
/// never escape the selected receive folder and never overwrites a file.
enum FileSafety {
    static func nonCollidingURL(in directory: URL, preferredName: String) -> URL? {
        guard FileTransferRules.isValidFileName(preferredName) else { return nil }
        let base = (preferredName as NSString).deletingPathExtension
        let ext = (preferredName as NSString).pathExtension
        let directory = directory.standardizedFileURL
        var candidate = directory.appendingPathComponent(preferredName, isDirectory: false).standardizedFileURL
        guard isContained(candidate, in: directory) else { return nil }
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) (\(suffix))" : "\(base) (\(suffix)).\(ext)"
            candidate = directory.appendingPathComponent(name, isDirectory: false).standardizedFileURL
            guard isContained(candidate, in: directory) else { return nil }
            suffix += 1
        }
        return candidate
    }

    /// Lexical containment check: the destination must be a direct child of the
    /// chosen directory, never the directory itself or a path outside it.
    static func isContained(_ candidate: URL, in directory: URL) -> Bool {
        let dirPath = directory.standardizedFileURL.path
        let candidatePath = candidate.standardizedFileURL.path
        let prefix = dirPath.hasSuffix("/") ? dirPath : dirPath + "/"
        guard candidatePath.hasPrefix(prefix) else { return false }
        let remainder = candidatePath.dropFirst(prefix.count)
        return !remainder.isEmpty && !remainder.contains("/")
    }
}

enum FileChunkError: Error, Equatable {
    case unreadable
    case notRegularFile
    case tooLarge
    case invalidIndex
    case sizeMismatch
    case ioFailure

    var localizedMessage: String {
        switch self {
        case .unreadable, .ioFailure: return L10n.shared.t("files.unreadable")
        case .notRegularFile: return L10n.shared.t("files.notRegularFile")
        case .tooLarge: return L10n.shared.t("files.limitExceeded")
        case .invalidIndex, .sizeMismatch: return L10n.shared.t("files.unreadable")
        }
    }
}

enum FileChunker {
    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(
        ofFileAt url: URL,
        maxBytes: UInt64 = FileTransferRules.maxFileBytes
    ) throws -> (size: UInt64, sha256: String) {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw FileChunkError.notRegularFile }
        if let reported = values?.fileSize, reported < 0 || UInt64(reported) > maxBytes {
            throw FileChunkError.tooLarge
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else { throw FileChunkError.unreadable }
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: UInt64 = 0
        do {
            while true {
                let data = try handle.read(upToCount: 64 * 1024) ?? Data()
                if data.isEmpty { break }
                total += UInt64(data.count)
                if total > maxBytes { throw FileChunkError.tooLarge }
                hasher.update(data: data)
            }
        } catch let error as FileChunkError {
            throw error
        } catch {
            throw FileChunkError.ioFailure
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, digest)
    }
}

/// Streaming sender-side file reader. It validates size and computes SHA-256
/// before the first offer; chunks are read in strict 32 KiB order.
final class FileChunkSource {
    let url: URL
    let size: UInt64
    let chunks: UInt32
    let sha256: String
    private var handle: FileHandle?

    init(url: URL) throws {
        self.url = url
        let digestResult = try FileChunker.sha256Hex(ofFileAt: url)
        guard let count = FileTransferRules.chunkCount(for: digestResult.size) else {
            throw FileChunkError.tooLarge
        }
        self.size = digestResult.size
        self.sha256 = digestResult.sha256
        self.chunks = count
        do {
            self.handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw FileChunkError.unreadable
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
        guard let handle else { throw FileChunkError.unreadable }
        guard let length = FileTransferRules.chunkLength(forFileSize: size, index: index) else {
            throw FileChunkError.invalidIndex
        }
        let offset = UInt64(index) * UInt64(FileTransferRules.chunkBytes)
        let data: Data
        do {
            try handle.seek(toOffset: offset)
            data = try handle.read(upToCount: length) ?? Data()
        } catch {
            throw FileChunkError.ioFailure
        }
        guard data.count == length else { throw FileChunkError.ioFailure }
        return data
    }
}

enum FileSenderEvent: Equatable {
    case start
    case accepted
    case ack(index: UInt32)
    case complete(sha256: String)
    case timeout
    case cancel
    case peerError(code: String)
    case disconnected
}

enum FileSenderEffect: Equatable {
    case none
    case sendOffer
    case sendChunk(index: UInt32)
    case sendFinish
    case succeeded
    case cancelled
    case failed(code: String)
}

/// Bounded per-file sender state machine (mirrors the iOS implementation).
///
/// The sender sends one chunk at a time and advances only after an
/// authenticated `file.ack`. Timeouts retransmit the same offer, chunk or
/// finish at most `maxAttempts` times. Success is reported only after an
/// authenticated `file.complete` with the expected transfer ID and SHA-256.
struct FileSenderStateMachine: Equatable {
    enum Phase: Equatable {
        case idle
        case awaitingAccept(attempts: Int)
        case awaitingAck(index: UInt32, attempts: Int)
        case awaitingComplete(attempts: Int)
        case completed
        case cancelled
        case failed(code: String)
    }

    let offer: IncomingFileOffer
    let maxAttempts: Int
    private(set) var phase: Phase = .idle

    init(offer: IncomingFileOffer, maxAttempts: Int = 3) {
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

    mutating func handle(_ event: FileSenderEvent) -> FileSenderEffect {
        switch event {
        case .start:
            guard phase == .idle else { return .none }
            guard FileTransferRules.isValidTransferID(offer.transferID),
                  FileTransferRules.isValidFileName(offer.fileName),
                  FileTransferRules.isValidSHA256(offer.sha256),
                  offer.size <= FileTransferRules.maxFileBytes,
                  let expectedChunks = FileTransferRules.chunkCount(for: offer.size),
                  expectedChunks == offer.chunks else {
                phase = .failed(code: "invalid_offer")
                return .failed(code: "invalid_offer")
            }
            phase = .awaitingAccept(attempts: 1)
            return .sendOffer

        case .accepted:
            guard case .awaitingAccept = phase else { return .none }
            if offer.chunks == 0 {
                phase = .awaitingComplete(attempts: 1)
                return .sendFinish
            }
            phase = .awaitingAck(index: 0, attempts: 1)
            return .sendChunk(index: 0)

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
            return .failed(code: "protocol_error")

        case .complete(let sha256):
            guard case .awaitingComplete = phase else { return .none }
            guard sha256 == offer.sha256 else {
                phase = .failed(code: "hash_mismatch")
                return .failed(code: "hash_mismatch")
            }
            phase = .completed
            return .succeeded

        case .timeout:
            switch phase {
            case .awaitingAccept(let attempts):
                guard attempts < maxAttempts else {
                    phase = .failed(code: "timeout")
                    return .failed(code: "timeout")
                }
                phase = .awaitingAccept(attempts: attempts + 1)
                return .sendOffer
            case .awaitingAck(let index, let attempts):
                guard attempts < maxAttempts else {
                    phase = .failed(code: "timeout")
                    return .failed(code: "timeout")
                }
                phase = .awaitingAck(index: index, attempts: attempts + 1)
                return .sendChunk(index: index)
            case .awaitingComplete(let attempts):
                guard attempts < maxAttempts else {
                    phase = .failed(code: "timeout")
                    return .failed(code: "timeout")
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
                let normalized = FileTransferErrorCode(rawValue: code)?.rawValue ?? "protocol_error"
                phase = .failed(code: normalized)
                return .failed(code: normalized)
            }

        case .disconnected:
            switch phase {
            case .completed, .cancelled, .failed:
                return .none
            default:
                phase = .failed(code: "connection_lost")
                return .failed(code: "connection_lost")
            }
        }
    }
}
