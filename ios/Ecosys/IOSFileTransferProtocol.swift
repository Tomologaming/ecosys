import Foundation
import CoreFoundation

/// A pending offer is display-only until the user explicitly accepts it.
struct IOSIncomingFileOffer: Equatable, Sendable {
    let transferID: String
    let fileName: String
    let size: UInt64
    let chunks: UInt32
    let sha256: String
    /// Device signing key (Ed25519, 64 hex) that signed the SHA-256 descriptor.
    let signer: String
    /// Device signature (128 hex) over the file descriptor.
    let signature: String

    init(
        transferID: String, fileName: String, size: UInt64, chunks: UInt32, sha256: String,
        signer: String = "", signature: String = ""
    ) {
        self.transferID = transferID
        self.fileName = fileName
        self.size = size
        self.chunks = chunks
        self.sha256 = sha256
        self.signer = signer
        self.signature = signature
    }
}

/// Protocol constants matching `core/src/file_transfer.rs` and
/// `core/src/message.rs`. Kept in Swift for UI/preflight checks and unit
/// tests; Rust remains the authoritative validator for inbound envelopes.
enum IOSFileTransferRules {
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

enum IOSFileTransferErrorCode: String, CaseIterable, Sendable {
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

    var userMessage: String {
        switch self {
        case .busy: return "Auf dem anderen Gerät läuft bereits eine Übertragung."
        case .declined: return "Das andere Gerät hat die Übertragung abgelehnt."
        case .cancelled: return "Die Übertragung wurde abgebrochen."
        case .noSpace: return "Auf dem anderen Gerät ist nicht genügend Speicherplatz frei."
        case .ioFailure: return "Die Datei konnte auf dem anderen Gerät nicht sicher gespeichert werden."
        case .invalidTransfer: return "Die Transfer-ID ist ungültig oder gehört nicht zu dieser Übertragung."
        case .invalidChunk: return "Ein Datenblock war ungültig oder nicht in der richtigen Reihenfolge."
        case .hashMismatch: return "Die SHA-256-Prüfsumme stimmt nicht überein."
        case .sizeMismatch: return "Die Dateigröße stimmt nicht mit dem Angebot überein."
        case .timeout: return "Die Übertragung hat das Zeitlimit überschritten."
        case .protocolError: return "Die Gegenstelle hat gegen das Übertragungsprotokoll verstoßen."
        case .unsupported: return "Die Gegenstelle unterstützt die sichere Dateiübertragung nicht."
        }
    }
}

/// Parsed `file.*` application message. The envelope has already passed Rust
/// Noise authentication, peer binding, schema validation and replay checks.
enum IOSFileTransferWire: Equatable, Sendable {
    case offer(IOSIncomingFileOffer)
    case accept(transferID: String)
    case reject(transferID: String)
    case chunk(transferID: String, index: UInt32, data: Data)
    case ack(transferID: String, index: UInt32)
    case finish(transferID: String, sha256: String)
    case complete(transferID: String, sha256: String)
    case cancel(transferID: String)
    case error(transferID: String, code: IOSFileTransferErrorCode, message: String?)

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

enum IOSFileTransferWireParser {
    static func parse(envelopeData: Data) -> IOSFileTransferWire? {
        guard let object = try? JSONSerialization.jsonObject(with: envelopeData),
              let envelope = object as? [String: Any] else {
            return nil
        }
        return parse(envelope: envelope)
    }

    static func parse(envelope: [String: Any]) -> IOSFileTransferWire? {
        guard envelope["protocol"] as? String == "ecosys/1",
              let type = envelope["type"] as? String,
              let payload = envelope["payload"] as? [String: Any],
              let messageID = envelope["messageId"] as? String,
              IOSFileTransferRules.isValidIdentifier(messageID),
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
                  indexValue < UInt64(IOSFileTransferRules.maxChunks),
                  let base64 = payload["data"] as? String,
                  !base64.isEmpty,
                  base64.utf8.count <= IOSFileTransferRules.maxChunkBase64Bytes,
                  let data = Data(base64Encoded: base64, options: []),
                  !data.isEmpty,
                  data.count <= IOSFileTransferRules.chunkBytes else {
                return nil
            }
            return .chunk(transferID: transferID, index: UInt32(indexValue), data: data)
        case "file.ack":
            guard let transferID = transferID(payload),
                  let indexValue = unsigned(payload["index"]),
                  indexValue < UInt64(IOSFileTransferRules.maxChunks) else {
                return nil
            }
            return .ack(transferID: transferID, index: UInt32(indexValue))
        case "file.finish":
            guard let transferID = transferID(payload),
                  let sha = payload["sha256"] as? String,
                  IOSFileTransferRules.isValidSHA256(sha) else {
                return nil
            }
            return .finish(transferID: transferID, sha256: sha)
        case "file.complete":
            guard let transferID = transferID(payload),
                  let sha = payload["sha256"] as? String,
                  IOSFileTransferRules.isValidSHA256(sha) else {
                return nil
            }
            return .complete(transferID: transferID, sha256: sha)
        case "file.error":
            guard let transferID = transferID(payload),
                  let codeString = payload["code"] as? String,
                  codeString.utf8.count <= IOSFileTransferRules.maxErrorCodeBytes,
                  let code = IOSFileTransferErrorCode(rawValue: codeString) else {
                return nil
            }
            var message: String?
            if let raw = payload["message"] {
                guard let text = raw as? String,
                      !text.isEmpty,
                      text.utf8.count <= IOSFileTransferRules.maxErrorMessageBytes,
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

    private static func parseOffer(_ payload: [String: Any]) -> IOSIncomingFileOffer? {
        guard let transferID = transferID(payload),
              let fileName = payload["fileName"] as? String,
              IOSFileTransferRules.isValidFileName(fileName),
              let size = unsigned(payload["size"]),
              size <= IOSFileTransferRules.maxFileBytes,
              let chunks = unsigned(payload["chunks"]),
              chunks <= UInt64(IOSFileTransferRules.maxChunks),
              let expectedChunks = IOSFileTransferRules.chunkCount(for: size),
              UInt64(expectedChunks) == chunks,
              let sha256 = payload["sha256"] as? String,
              IOSFileTransferRules.isValidSHA256(sha256) else {
            return nil
        }
        let signer = payload["signer"] as? String ?? ""
        let signature = payload["signature"] as? String ?? ""
        if !signer.isEmpty || !signature.isEmpty {
            guard IOSClientIntegrity.isLowercaseHex(signer, bytes: 32),
                  IOSClientIntegrity.isLowercaseHex(signature, bytes: 64) else {
                return nil
            }
        }
        return IOSIncomingFileOffer(
            transferID: transferID,
            fileName: fileName,
            size: size,
            chunks: UInt32(chunks),
            sha256: sha256,
            signer: signer,
            signature: signature
        )
    }

    private static func transferID(_ payload: [String: Any]) -> String? {
        guard let value = payload["transferId"] as? String,
              IOSFileTransferRules.isValidTransferID(value) else {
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

/// Centralized authorization gate. Bluetooth connectivity, a selected device,
/// local peer history and a known Bluetooth identifier never satisfy this gate.
enum IOSFileTransferAuthorization {
    static func canExchangeFileData(
        canSend: Bool,
        isNoiseAuthenticated: Bool,
        areApplicationFramesReady: Bool,
        hasAuthenticatedSession: Bool
    ) -> Bool {
        canSend && isNoiseAuthenticated && areApplicationFramesReady && hasAuthenticatedSession
    }

    static func isActiveTransfer(activeTransferID: String?, messageTransferID: String) -> Bool {
        guard let active = activeTransferID, !active.isEmpty else { return false }
        return active == messageTransferID
    }
}
