import Foundation

/// Small German/English label helper for the resume UI. Existing screens remain
/// German; only the new resume list uses the device language (English when the
/// preferred language is English, German otherwise).
enum IOSResumeText {
    static var isEnglish: Bool {
        Locale.current.language.languageCode?.identifier == "en"
    }

    static func t(_ de: String, _ en: String) -> String {
        isEnglish ? en : de
    }
}

/// Persisted intermediate state of an accepted incoming transfer. The JSON
/// schema matches `TransferResumeRecord` in `core/src/file_transfer.rs`.
struct IOSIncomingResumeRecord: Codable, Equatable, Sendable {
    static let currentVersion = 1
    static let maxTransferIdBytes = 128
    static let maxFileNameBytes = 255
    static let maxPartialPathBytes = 4096
    static let retentionMs: Int64 = 7 * 24 * 60 * 60 * 1000

    let version: Int
    let transferId: String
    let fileName: String
    let size: UInt64
    let chunks: UInt32
    let sha256: String
    let receivedChunks: UInt32
    let senderId: String
    let partialPath: String
    let updatedAtMs: Int64

    init(
        transferId: String,
        fileName: String,
        size: UInt64,
        chunks: UInt32,
        sha256: String,
        receivedChunks: UInt32,
        senderId: String,
        partialPath: String,
        updatedAtMs: Int64 = ShareHandoffValidator.nowMillis()
    ) {
        self.version = Self.currentVersion
        self.transferId = transferId
        self.fileName = fileName
        self.size = size
        self.chunks = chunks
        self.sha256 = sha256
        self.receivedChunks = receivedChunks
        self.senderId = senderId
        self.partialPath = partialPath
        self.updatedAtMs = updatedAtMs
    }

    var partialURL: URL { URL(fileURLWithPath: partialPath) }

    /// Bytes expected in the `.part` file for the persisted chunk count.
    var partialBytes: UInt64 {
        let raw = UInt64(receivedChunks) * UInt64(IOSFileTransferRules.chunkBytes)
        return min(raw, size)
    }

    func validate() -> Bool {
        guard version == Self.currentVersion,
              updatedAtMs > 0,
              IOSFileTransferRules.isValidTransferID(transferId),
              IOSFileTransferRules.isValidFileName(fileName),
              Self.isValidSenderID(senderId),
              IOSFileTransferRules.isValidSHA256(sha256),
              size <= IOSFileTransferRules.maxFileBytes,
              chunks <= IOSFileTransferRules.maxChunks,
              IOSFileTransferRules.chunkCount(for: size) == chunks,
              receivedChunks <= chunks,
              !partialPath.isEmpty,
              partialPath.utf8.count <= Self.maxPartialPathBytes,
              !partialPath.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return false
        }
        return true
    }

    /// A stored partial may only resume for the same bound device, transfer ID
    /// and unchanged file description.
    func matches(offer: IOSIncomingFileOffer, senderID: String) -> Bool {
        senderId == senderID
            && transferId == offer.transferID
            && fileName == offer.fileName
            && size == offer.size
            && chunks == offer.chunks
            && sha256 == offer.sha256
    }

    func advance(receivedChunks: UInt32, nowMs: Int64 = ShareHandoffValidator.nowMillis()) -> IOSIncomingResumeRecord? {
        guard receivedChunks >= self.receivedChunks,
              receivedChunks <= chunks,
              nowMs > 0 else {
            return nil
        }
        return IOSIncomingResumeRecord(
            transferId: transferId,
            fileName: fileName,
            size: size,
            chunks: chunks,
            sha256: sha256,
            receivedChunks: receivedChunks,
            senderId: senderId,
            partialPath: partialPath,
            updatedAtMs: nowMs
        )
    }

    func isExpired(nowMs: Int64 = ShareHandoffValidator.nowMillis()) -> Bool {
        nowMs - updatedAtMs > Self.retentionMs
    }

    static func isValidSenderID(_ value: String) -> Bool {
        guard value.hasPrefix("noise-") else { return false }
        let hex = value.dropFirst(6)
        guard hex.count == 64 else { return false }
        return hex.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
    }
}

/// Persisted outgoing job that can be offered again with the same transfer ID.
/// It never contains file bytes or keys.
struct IOSOutgoingResumeRecord: Codable, Equatable, Sendable {
    static let currentVersion = 1

    let version: Int
    let transferId: String
    let fileName: String
    let size: UInt64
    let chunks: UInt32
    let sha256: String
    let peerId: String
    let sourcePath: String
    let sentChunks: UInt32
    let updatedAtMs: Int64

    init(
        transferId: String,
        fileName: String,
        size: UInt64,
        chunks: UInt32,
        sha256: String,
        peerId: String,
        sourcePath: String,
        sentChunks: UInt32 = 0,
        updatedAtMs: Int64 = ShareHandoffValidator.nowMillis()
    ) {
        self.version = Self.currentVersion
        self.transferId = transferId
        self.fileName = fileName
        self.size = size
        self.chunks = chunks
        self.sha256 = sha256
        self.peerId = peerId
        self.sourcePath = sourcePath
        self.sentChunks = sentChunks
        self.updatedAtMs = updatedAtMs
    }

    func validate() -> Bool {
        guard version == Self.currentVersion,
              updatedAtMs > 0,
              IOSFileTransferRules.isValidTransferID(transferId),
              IOSFileTransferRules.isValidFileName(fileName),
              IOSFileTransferRules.isValidSHA256(sha256),
              IOSIncomingResumeRecord.isValidSenderID(peerId),
              size <= IOSFileTransferRules.maxFileBytes,
              chunks <= IOSFileTransferRules.maxChunks,
              IOSFileTransferRules.chunkCount(for: size) == chunks,
              sentChunks <= chunks,
              !sourcePath.isEmpty,
              sourcePath.utf8.count <= IOSIncomingResumeRecord.maxPartialPathBytes else {
            return false
        }
        return true
    }

    func matches(
        sourceURL: URL,
        fileName: String,
        size: UInt64,
        chunks: UInt32,
        sha256: String,
        peerId: String
    ) -> Bool {
        sourceURL.standardizedFileURL.resolvingSymlinksInPath().path ==
            URL(fileURLWithPath: sourcePath).standardizedFileURL.resolvingSymlinksInPath().path
            && self.fileName == fileName
            && self.size == size
            && self.chunks == chunks
            && self.sha256 == sha256
            && self.peerId == peerId
    }

    func advance(sentChunks: UInt32, nowMs: Int64 = ShareHandoffValidator.nowMillis()) -> IOSOutgoingResumeRecord? {
        guard sentChunks >= self.sentChunks,
              sentChunks <= chunks,
              nowMs > 0 else {
            return nil
        }
        return IOSOutgoingResumeRecord(
            transferId: transferId,
            fileName: fileName,
            size: size,
            chunks: chunks,
            sha256: sha256,
            peerId: peerId,
            sourcePath: sourcePath,
            sentChunks: sentChunks,
            updatedAtMs: nowMs
        )
    }

    func isExpired(nowMs: Int64 = ShareHandoffValidator.nowMillis()) -> Bool {
        nowMs - updatedAtMs > IOSIncomingResumeRecord.retentionMs
    }
}

/// One row in the interrupted-transfer list shown by the UI.
struct InterruptedTransferItem: Identifiable, Equatable, Sendable {
    enum Direction: String, Sendable {
        case incoming
        case outgoing
    }

    let id: String
    let direction: Direction
    let transferId: String
    let fileName: String
    let totalBytes: Int64
    let completedBytes: Int64
    let peerId: String

    var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(Double(completedBytes) / Double(totalBytes), 0), 1)
    }
}

/// Atomic, protected persistence for resumable transfers under
/// Application Support/Ecosys/Resume. Partial files stay in the existing
/// quarantine folder and are only deleted together with their record or after
/// the seven-day retention period.
final class TransferResumeStore {
    let directoryURL: URL
    private let incomingDirectory: URL
    private let outgoingDirectory: URL

    init(baseDirectory: URL? = nil) throws {
        let root: URL
        if let baseDirectory {
            root = baseDirectory.standardizedFileURL
        } else {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            )
            root = support.appendingPathComponent("Ecosys/Resume", isDirectory: true)
        }
        self.directoryURL = root
        self.incomingDirectory = root.appendingPathComponent("incoming", isDirectory: true)
        self.outgoingDirectory = root.appendingPathComponent("outgoing", isDirectory: true)
        do {
            for directory in [root, incomingDirectory, outgoingDirectory] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? FileManager.default.setAttributes(
                    [.protectionKey: ShareHandoffConstants.fileProtection],
                    ofItemAtPath: directory.path
                )
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var mutable = directory
                try? mutable.setResourceValues(values)
            }
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    // MARK: - Incoming records

    func loadIncoming(nowMs: Int64 = ShareHandoffValidator.nowMillis()) -> [IOSIncomingResumeRecord] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: incomingDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else { return [] }

        var records: [IOSIncomingResumeRecord] = []
        for entry in entries where entry.pathExtension == "json" {
            let decoded = decode(IOSIncomingResumeRecord.self, at: entry)
            guard let record = decoded,
                  record.validate(),
                  !record.isExpired(nowMs: nowMs),
                  partialIsValid(record) else {
                deleteIncomingRecordFiles(for: entry, partialPath: decoded?.partialPath)
                continue
            }
            records.append(record)
        }
        return records.sorted { $0.updatedAtMs > $1.updatedAtMs }
    }

    func incomingRecord(transferId: String) -> IOSIncomingResumeRecord? {
        let url = incomingURL(transferId: transferId)
        guard let record = decode(IOSIncomingResumeRecord.self, at: url),
              record.validate(),
              record.transferId == transferId,
              !record.isExpired(),
              partialIsValid(record) else {
            return nil
        }
        return record
    }

    func saveIncoming(_ record: IOSIncomingResumeRecord) throws {
        guard record.validate(), partialIsValid(record) else {
            throw ShareHandoffError.invalidManifest("Wiederaufnahmezustand ungültig")
        }
        try write(record, to: incomingURL(transferId: record.transferId))
    }

    /// Deletes the manifest and the contained partial file. Paths outside the
    /// quarantine directory are never deleted.
    func deleteIncoming(transferId: String) {
        let url = incomingURL(transferId: transferId)
        let partialPath = decode(IOSIncomingResumeRecord.self, at: url)?.partialPath
        deleteIncomingRecordFiles(for: url, partialPath: partialPath)
    }

    // MARK: - Outgoing records

    func loadOutgoing(nowMs: Int64 = ShareHandoffValidator.nowMillis()) -> [IOSOutgoingResumeRecord] {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: outgoingDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else { return [] }

        var records: [IOSOutgoingResumeRecord] = []
        for entry in entries where entry.pathExtension == "json" {
            guard let record = decode(IOSOutgoingResumeRecord.self, at: entry),
                  record.validate(),
                  !record.isExpired(nowMs: nowMs) else {
                try? FileManager.default.removeItem(at: entry)
                continue
            }
            records.append(record)
        }
        return records.sorted { $0.updatedAtMs > $1.updatedAtMs }
    }

    func outgoingRecord(transferId: String) -> IOSOutgoingResumeRecord? {
        let url = outgoingURL(transferId: transferId)
        guard let record = decode(IOSOutgoingResumeRecord.self, at: url),
              record.validate(),
              record.transferId == transferId,
              !record.isExpired() else {
            return nil
        }
        return record
    }

    func saveOutgoing(_ record: IOSOutgoingResumeRecord) throws {
        guard record.validate() else {
            throw ShareHandoffError.invalidManifest("Sendezustand ungültig")
        }
        try write(record, to: outgoingURL(transferId: record.transferId))
    }

    func deleteOutgoing(transferId: String) {
        try? FileManager.default.removeItem(at: outgoingURL(transferId: transferId))
    }

    // MARK: - Maintenance

    @discardableResult
    func prune(nowMs: Int64 = ShareHandoffValidator.nowMillis()) -> Bool {
        let incomingBefore = loadIncoming(nowMs: nowMs)
        let outgoingBefore = loadOutgoing(nowMs: nowMs)
        // load* already removed expired or invalid records and their partials.
        let incomingAfter = loadIncoming(nowMs: nowMs)
        let outgoingAfter = loadOutgoing(nowMs: nowMs)
        return incomingBefore.count != incomingAfter.count || outgoingBefore.count != outgoingAfter.count
    }

    // MARK: - Helpers

    private func incomingURL(transferId: String) -> URL {
        incomingDirectory.appendingPathComponent(transferId + ".json", isDirectory: false)
    }

    private func outgoingURL(transferId: String) -> URL {
        outgoingDirectory.appendingPathComponent(transferId + ".json", isDirectory: false)
    }

    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(value)
        } catch {
            throw ShareHandoffError.invalidManifest("Wiederaufnahmezustand ungültig")
        }
        guard data.count <= 16 * 1024 else { throw ShareHandoffError.ioFailure }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes(
                [.protectionKey: ShareHandoffConstants.fileProtection],
                ofItemAtPath: url.path
            )
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else {
            return nil
        }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard size > 0, size <= 16 * 1024 else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func partialIsValid(_ record: IOSIncomingResumeRecord) -> Bool {
        guard let root = try? IOSFileQuarantineReceiver.quarantineDirectory() else { return false }
        let url = record.partialURL
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let rootResolved = root.standardizedFileURL.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(rootResolved.path + "/"),
              resolved.pathExtension == "part" else {
            return false
        }
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              UInt64(size) == record.partialBytes else {
            return false
        }
        return true
    }

    private func deleteIncomingRecordFiles(for manifestURL: URL, partialPath: String?) {
        if let partialPath, let root = try? IOSFileQuarantineReceiver.quarantineDirectory() {
            let resolved = URL(fileURLWithPath: partialPath).standardizedFileURL.resolvingSymlinksInPath()
            let rootResolved = root.standardizedFileURL.resolvingSymlinksInPath()
            if resolved.path.hasPrefix(rootResolved.path + "/"), resolved.pathExtension == "part" {
                try? FileManager.default.removeItem(at: resolved)
            }
        }
        try? FileManager.default.removeItem(at: manifestURL)
    }
}
