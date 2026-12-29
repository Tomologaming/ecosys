import Foundation
import CryptoKit
import UniformTypeIdentifiers

/// Constants shared by the app, the Share Extension and the unit tests.
enum ShareHandoffConstants {
    static let inboxDirectoryName = "TransferInbox"
    static let pendingDirectoryName = "pending"
    static let processingDirectoryName = "processing"
    static let stagingDirectoryName = "staging"
    static let itemsDirectoryName = "items"
    static let manifestFileName = "manifest.json"
    static let manifestVersion = 1
    static let maxManifestBytes = 64 * 1024
    static let maxItems = 32
    static let maxFileBytes: Int64 = 100 * 1024 * 1024
    static let maxTextBytes: Int64 = 1024 * 1024
    static let maxTotalBytes: Int64 = 512 * 1024 * 1024
    static let maxTransferIDBytes = 128
    static let maxFileNameBytes = 255
    static let maxContentTypeBytes = 128
    static let maxClockSkewMillis: Int64 = 5 * 60 * 1000
    static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication
}

enum ShareHandoffError: Error, LocalizedError, Equatable {
    case invalidTransferID
    case invalidManifest(String)
    case invalidFileName
    case invalidContentType
    case invalidDigest
    case invalidItemID
    case tooManyItems
    case itemTooLarge
    case totalTooLarge
    case unsafePath
    case missingFile
    case symlinkRejected
    case sizeMismatch
    case hashMismatch
    case ioFailure

    var errorDescription: String? {
        switch self {
        case .invalidTransferID:
            return "Der Share-Auftrag hat eine ungültige Transfer-ID."
        case .invalidManifest(let reason):
            return "Das Share-Manifest ist ungültig: \(reason)"
        case .invalidFileName:
            return "Der Share-Auftrag enthält einen unsicheren Dateinamen."
        case .invalidContentType:
            return "Der Share-Auftrag enthält einen ungültigen Inhaltstyp."
        case .invalidDigest:
            return "Der Share-Auftrag enthält einen ungültigen SHA-256-Hash."
        case .invalidItemID:
            return "Der Share-Auftrag enthält eine ungültige Datei-ID."
        case .tooManyItems:
            return "Der Share-Auftrag enthält zu viele Dateien."
        case .itemTooLarge:
            return "Eine Datei überschreitet das erlaubte Größenlimit."
        case .totalTooLarge:
            return "Der Share-Auftrag überschreitet das Gesamtgrößenlimit."
        case .unsafePath:
            return "Der Share-Auftrag verweist auf einen unsicheren Pfad."
        case .missingFile:
            return "Eine angekündigte Datei fehlt im Übergabeordner."
        case .symlinkRejected:
            return "Symbolische Links sind im Übergabeordner nicht erlaubt."
        case .sizeMismatch:
            return "Die Dateigröße stimmt nicht mit dem Manifest überein."
        case .hashMismatch:
            return "Der SHA-256-Hash stimmt nicht mit dem Manifest überein."
        case .ioFailure:
            return "Der Übergabeordner konnte nicht sicher gelesen oder geschrieben werden."
        }
    }
}

struct ShareHandoffItem: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case file
        case text
    }

    let id: String
    let fileName: String
    let contentType: String
    let byteCount: Int64
    let sha256: String
    let kind: Kind

    /// The manifest never supplies a path. The on-disk name is derived from
    /// the validated UUID item identifier.
    var storedFileName: String { "\(id).bin" }
}

struct ShareHandoffManifest: Codable, Equatable, Sendable {
    let version: Int
    let transferId: String
    let createdAtMillis: Int64
    let items: [ShareHandoffItem]

    var totalBytes: Int64 {
        items.reduce(Int64(0)) { partial, item in
            partial &+ item.byteCount
        }
    }
}

/// Pure validation rules for local share staging and outgoing file jobs.
/// The main app validates every staged job again before offering it.
enum ShareHandoffValidator {
    static let allowedContentTypeCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-/")

    static func nowMillis() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1000).rounded())
    }

    static func isValidTransferID(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= ShareHandoffConstants.maxTransferIDBytes else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (
                CharacterSet.alphanumerics.contains(scalar)
                    || scalar == "-" || scalar == "_" || scalar == "." || scalar == ":"
            )
        }
    }

    static func isValidItemID(_ value: String) -> Bool {
        guard let parsed = UUID(uuidString: value) else { return false }
        return value == parsed.uuidString.lowercased()
    }

    static func isValidFileName(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= ShareHandoffConstants.maxFileNameBytes else {
            return false
        }
        guard value != ".", value != "..", !value.hasPrefix(".") else { return false }
        guard value == value.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !value.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar)
                || scalar == "/" || scalar == "\\" || scalar == ":"
        }
    }

    static func isValidContentType(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= ShareHandoffConstants.maxContentTypeBytes else {
            return false
        }
        return value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && allowedContentTypeCharacters.contains(scalar)
        }
    }

    static func isValidSHA256Hex(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) || (scalar.value >= 97 && scalar.value <= 102)
        }
    }

    /// Turns a provider-supplied display name into a safe display name only.
    /// It is never used as a filesystem path for the handoff itself.
    static func sanitizeFileName(_ raw: String, fallbackExtension: String? = nil) -> String {
        let components = raw.components(separatedBy: CharacterSet(charactersIn: "/\\"))
        var name = components.last ?? ""
        name = name.unicodeScalars.map { scalar -> String in
            if CharacterSet.controlCharacters.contains(scalar) || scalar == ":" {
                return "_"
            }
            return String(scalar)
        }.joined()
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") {
            name.removeFirst()
        }
        if let ext = fallbackExtension, !ext.isEmpty, (name as NSString).pathExtension.isEmpty {
            name += ".\(ext)"
        }
        if name.isEmpty {
            name = "Datei"
        }
        while name.utf8.count > ShareHandoffConstants.maxFileNameBytes && !name.isEmpty {
            name.removeLast()
        }
        if name.isEmpty { name = "Datei" }
        return name
    }

    static func validate(_ manifest: ShareHandoffManifest, nowMillis: Int64 = ShareHandoffValidator.nowMillis()) throws {
        guard manifest.version == ShareHandoffConstants.manifestVersion else {
            throw ShareHandoffError.invalidManifest("unbekannte Version")
        }
        guard isValidTransferID(manifest.transferId) else {
            throw ShareHandoffError.invalidTransferID
        }
        guard manifest.createdAtMillis > 0,
              manifest.createdAtMillis <= nowMillis + ShareHandoffConstants.maxClockSkewMillis else {
            throw ShareHandoffError.invalidManifest("ungültiger Zeitstempel")
        }
        guard !manifest.items.isEmpty else {
            throw ShareHandoffError.invalidManifest("keine Inhalte")
        }
        guard manifest.items.count <= ShareHandoffConstants.maxItems else {
            throw ShareHandoffError.tooManyItems
        }

        var seenIDs = Set<String>()
        var total: Int64 = 0
        for item in manifest.items {
            guard isValidItemID(item.id), seenIDs.insert(item.id).inserted else {
                throw ShareHandoffError.invalidItemID
            }
            guard isValidFileName(item.fileName) else {
                throw ShareHandoffError.invalidFileName
            }
            guard isValidContentType(item.contentType) else {
                throw ShareHandoffError.invalidContentType
            }
            guard isValidSHA256Hex(item.sha256) else {
                throw ShareHandoffError.invalidDigest
            }
            guard item.byteCount >= 0, item.byteCount <= ShareHandoffConstants.maxFileBytes else {
                throw ShareHandoffError.itemTooLarge
            }
            if item.kind == .text {
                guard item.contentType == "text/plain" else {
                    throw ShareHandoffError.invalidContentType
                }
                guard item.byteCount <= ShareHandoffConstants.maxTextBytes else {
                    throw ShareHandoffError.itemTooLarge
                }
            }
            let (sum, overflow) = total.addingReportingOverflow(item.byteCount)
            guard !overflow else { throw ShareHandoffError.totalTooLarge }
            total = sum
        }
        guard total <= ShareHandoffConstants.maxTotalBytes else {
            throw ShareHandoffError.totalTooLarge
        }
    }
}

/// Streaming file helpers with bounded memory and strict byte limits.
enum ShareHandoffFileIO {
    static let bufferSize = 64 * 1024

    static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func sha256Hex(ofFileAt url: URL, maxBytes: Int64? = nil) throws -> (byteCount: Int64, sha256: String) {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        if values?.isSymbolicLink == true { throw ShareHandoffError.symlinkRejected }
        guard values?.isRegularFile == true else { throw ShareHandoffError.missingFile }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var count: Int64 = 0
        while true {
            let chunk = try handle.read(upToCount: bufferSize) ?? Data()
            if chunk.isEmpty { break }
            count += Int64(chunk.count)
            if let maxBytes, count > maxBytes {
                throw ShareHandoffError.itemTooLarge
            }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (count, digest)
    }

    /// Copies a provider file into the protected handoff staging directory while
    /// enforcing the size limit and hashing the exact bytes written.
    static func copyBounded(from source: URL, to destination: URL, maxBytes: Int64) throws -> (byteCount: Int64, sha256: String) {
        let sourceValues = try? source.resourceValues(forKeys: [.isRegularFileKey])
        guard sourceValues?.isRegularFile == true else { throw ShareHandoffError.ioFailure }

        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            try? manager.removeItem(at: destination)
        }
        guard manager.createFile(atPath: destination.path, contents: nil, attributes: nil) else {
            throw ShareHandoffError.ioFailure
        }
        try? manager.setAttributes([.protectionKey: ShareHandoffConstants.fileProtection], ofItemAtPath: destination.path)
        guard let input = try? FileHandle(forReadingFrom: source),
              let output = try? FileHandle(forWritingTo: destination) else {
            try? manager.removeItem(at: destination)
            throw ShareHandoffError.ioFailure
        }
        var hasher = SHA256()
        var count: Int64 = 0
        do {
            while true {
                let chunk = try input.read(upToCount: bufferSize) ?? Data()
                if chunk.isEmpty { break }
                count += Int64(chunk.count)
                if count > maxBytes {
                    try? input.close()
                    try? output.close()
                    try? manager.removeItem(at: destination)
                    throw ShareHandoffError.itemTooLarge
                }
                try output.write(contentsOf: chunk)
                hasher.update(data: chunk)
            }
            try input.close()
            try output.synchronize()
            try output.close()
        } catch {
            try? input.close()
            try? output.close()
            try? manager.removeItem(at: destination)
            throw error
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (count, digest)
    }

    static func writeBounded(_ data: Data, to destination: URL, maxBytes: Int64) throws -> (byteCount: Int64, sha256: String) {
        guard Int64(data.count) <= maxBytes else { throw ShareHandoffError.itemTooLarge }
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            try? manager.removeItem(at: destination)
        }
        guard manager.createFile(atPath: destination.path, contents: data, attributes: nil) else {
            throw ShareHandoffError.ioFailure
        }
        try? manager.setAttributes([.protectionKey: ShareHandoffConstants.fileProtection], ofItemAtPath: destination.path)
        return (Int64(data.count), sha256Hex(of: data))
    }
}

struct ClaimedShareJob: Equatable, Sendable {
    let manifest: ShareHandoffManifest
    let directoryURL: URL
    let itemURLs: [URL]
}

/// Pure lexical path checks for local handoff folders.
///
/// `URL.standardizedFileURL` strips a leading `/private` from `/private/var`
/// only when the target already exists. On iOS the Share Extension temp folder
/// is spelled `/private/var/...`, so an existing directory and a not-yet-created
/// child compared by string prefix looked unrelated. These helpers normalize
/// paths from the string alone and treat `/var`, `/tmp` and `/etc` the same as
/// their `/private` spellings.
enum ShareHandoffPath {
    private static func components(of url: URL) -> [String] {
        var parts: [String] = []
        for part in url.path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".":
                continue
            case "..":
                if !parts.isEmpty { parts.removeLast() }
            default:
                parts.append(String(part))
            }
        }
        if parts.count >= 2, parts[0] == "private", ["var", "tmp", "etc"].contains(parts[1]) {
            parts.removeFirst()
        }
        return parts
    }

    /// True when `url` is strictly inside `base`, or equal when `allowEqual`.
    static func isContained(_ url: URL, in base: URL, allowEqual: Bool = false) -> Bool {
        let baseParts = components(of: base)
        let urlParts = components(of: url)
        guard !baseParts.isEmpty, urlParts.count >= baseParts.count else { return false }
        if urlParts.count == baseParts.count {
            return allowEqual && baseParts == urlParts
        }
        return Array(urlParts.prefix(baseParts.count)) == baseParts
    }

    /// A single safe path component without separators, dot segments or NUL.
    static func isSafeComponent(_ component: String) -> Bool {
        !component.isEmpty
            && component != "."
            && component != ".."
            && !component.contains("/")
            && !component.contains("\\")
            && !component.contains("\0")
    }
}

struct ShareInboxClaimResult {
    let job: ClaimedShareJob?
    let rejectedInvalidCount: Int
}

/// Persistent local staging/outbox store. It never uses an App Group.
///
/// Layout inside a caller-provided local root (the app's Application Support
/// outbox or the extension's private session directory):
/// - `staging/<uuid>/`   files are written here before the job is complete
/// - `pending/<id>/`     finalized job, validated and moved here
/// - `processing/<id>/`  atomically claimed job, exactly once
///
/// Both the Share Extension and the main app validate every file and manifest
/// before offering anything. Jobs are removed only after completion,
/// cancellation or explicit failure cleanup.
final class ShareInboxStore: @unchecked Sendable {
    let rootURL: URL

    init(rootURL: URL) throws {
        self.rootURL = rootURL.standardizedFileURL
        try prepareRoot()
    }

    /// Local outbox used by the main app for files picked from the Files app.
    /// It lives in Application Support (protected, excluded from backups).
    static func applicationSupportStore() throws -> ShareInboxStore {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = support.appendingPathComponent("Ecosys/OutgoingInbox", isDirectory: true)
        return try ShareInboxStore(rootURL: root)
    }

    private var pendingURL: URL { rootURL.appendingPathComponent(ShareHandoffConstants.pendingDirectoryName, isDirectory: true) }
    private var processingURL: URL { rootURL.appendingPathComponent(ShareHandoffConstants.processingDirectoryName, isDirectory: true) }
    private var stagingURL: URL { rootURL.appendingPathComponent(ShareHandoffConstants.stagingDirectoryName, isDirectory: true) }

    private func prepareRoot() throws {
        let manager = FileManager.default
        do {
            for url in [rootURL, pendingURL, processingURL, stagingURL] {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
                try? manager.setAttributes(
                    [.protectionKey: ShareHandoffConstants.fileProtection],
                    ofItemAtPath: url.path
                )
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var mutable = url
                try? mutable.setResourceValues(values)
            }
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    private func safeChild(of base: URL, component: String) throws -> URL {
        guard ShareHandoffPath.isSafeComponent(component) else {
            throw ShareHandoffError.unsafePath
        }
        let child = base.appendingPathComponent(component, isDirectory: true).standardizedFileURL
        guard ShareHandoffPath.isContained(child, in: base) else {
            throw ShareHandoffError.unsafePath
        }
        return child
    }

    private func safeFileURL(of base: URL, component: String) throws -> URL {
        guard ShareHandoffPath.isSafeComponent(component) else {
            throw ShareHandoffError.unsafePath
        }
        let child = base.appendingPathComponent(component, isDirectory: false).standardizedFileURL
        guard ShareHandoffPath.isContained(child, in: base) else {
            throw ShareHandoffError.unsafePath
        }
        return child
    }

    private func rejectSymlink(_ url: URL, directory: Bool) throws {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        if values?.isSymbolicLink == true { throw ShareHandoffError.symlinkRejected }
        if directory && values?.isDirectory != true { throw ShareHandoffError.unsafePath }
    }

    // MARK: - Extension side

    func createStagingDirectory() throws -> URL {
        let directory = stagingURL.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try? FileManager.default.setAttributes(
                [.protectionKey: ShareHandoffConstants.fileProtection],
                ofItemAtPath: directory.path
            )
            return directory
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    /// Returns a validated file destination inside `staging/items`. The caller
    /// streams the bytes there and reports size/hash in the manifest.
    func stagedItemURL(in staging: URL, itemID: String) throws -> URL {
        try rejectSymlink(staging, directory: true)
        guard ShareHandoffPath.isContained(staging, in: stagingURL) else {
            throw ShareHandoffError.unsafePath
        }
        guard ShareHandoffValidator.isValidItemID(itemID) else {
            throw ShareHandoffError.invalidItemID
        }
        let itemsDirectory = staging.appendingPathComponent(ShareHandoffConstants.itemsDirectoryName, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: itemsDirectory, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes(
                [.protectionKey: ShareHandoffConstants.fileProtection],
                ofItemAtPath: itemsDirectory.path
            )
            return try safeFileURL(of: itemsDirectory, component: "\(itemID).bin")
        } catch let error as ShareHandoffError {
            throw error
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    func writeManifest(_ manifest: ShareHandoffManifest, in directory: URL) throws {
        try ShareHandoffValidator.validate(manifest)
        try rejectSymlink(directory, directory: true)
        let data = try JSONEncoder().encode(manifest)
        guard data.count <= ShareHandoffConstants.maxManifestBytes else {
            throw ShareHandoffError.invalidManifest("zu groß")
        }
        let target = directory.appendingPathComponent(ShareHandoffConstants.manifestFileName, isDirectory: false)
        do {
            try data.write(to: target, options: .atomic)
            try? FileManager.default.setAttributes(
                [.protectionKey: ShareHandoffConstants.fileProtection],
                ofItemAtPath: target.path
            )
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    /// Validates the staged job and publishes it atomically into `pending`.
    func finalizeStagingDirectory(_ staging: URL, manifest: ShareHandoffManifest) throws {
        try ShareHandoffValidator.validate(manifest)
        try validateStaged(directory: staging, manifest: manifest)
        try writeManifest(manifest, in: staging)

        let destination: URL
        let processingDestination: URL
        do {
            destination = try safeChild(of: pendingURL, component: manifest.transferId)
            processingDestination = try safeChild(of: processingURL, component: manifest.transferId)
        } catch {
            throw ShareHandoffError.unsafePath
        }
        guard !FileManager.default.fileExists(atPath: destination.path),
              !FileManager.default.fileExists(atPath: processingDestination.path) else {
            throw ShareHandoffError.invalidManifest("doppelte Transfer-ID")
        }
        do {
            try FileManager.default.moveItem(at: staging, to: destination)
            try? FileManager.default.setAttributes(
                [.protectionKey: ShareHandoffConstants.fileProtection],
                ofItemAtPath: destination.path
            )
        } catch {
            throw ShareHandoffError.ioFailure
        }
    }

    func discardStagingDirectory(_ directory: URL) {
        let normalized = directory.standardizedFileURL
        guard ShareHandoffPath.isContained(normalized, in: stagingURL) else { return }
        try? FileManager.default.removeItem(at: normalized)
    }

    /// Removes abandoned staging directories left behind by a terminated Share
    /// Extension process. Recent staging is preserved so concurrent imports are
    /// never disturbed.
    func purgeStaleStagingDirectories(maxAge: TimeInterval = 60 * 60) {
        let manager = FileManager.default
        guard let entries = try? manager.contentsOfDirectory(
            at: stagingURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-max(60, maxAge))
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            guard let modified, modified < cutoff else { continue }
            guard let safe = try? safeChild(of: stagingURL, component: entry.lastPathComponent) else { continue }
            try? manager.removeItem(at: safe)
        }
    }

    private func validateStaged(directory: URL, manifest: ShareHandoffManifest) throws {
        try rejectSymlink(directory, directory: true)
        guard ShareHandoffPath.isContained(directory, in: stagingURL) else {
            throw ShareHandoffError.unsafePath
        }
        let itemsDirectory = directory.appendingPathComponent(ShareHandoffConstants.itemsDirectoryName, isDirectory: true)
        try validateItemsDirectory(itemsDirectory, manifest: manifest)
    }

    // MARK: - Main app side

    func claimNextJob(preferredTransferId: String? = nil) -> ShareInboxClaimResult {
        let manager = FileManager.default
        let directories: [URL]
        do {
            directories = try manager.contentsOfDirectory(
                at: pendingURL,
                includingPropertiesForKeys: nil,
                options: []
            )
        } catch {
            return ShareInboxClaimResult(job: nil, rejectedInvalidCount: 0)
        }

        var rejected = 0
        var sorted = directories.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let preferredTransferId,
           ShareHandoffValidator.isValidTransferID(preferredTransferId),
           let preferredURL = sorted.first(where: { $0.lastPathComponent == preferredTransferId }) {
            sorted.removeAll { $0 == preferredURL }
            sorted.insert(preferredURL, at: 0)
        }
        for directory in sorted {
            let transferId = directory.lastPathComponent
            var movedDestination: URL?
            do {
                let manifest = try loadAndValidateManifest(in: directory, expectedTransferID: transferId)
                let destination = try safeChild(of: processingURL, component: transferId)
                if manager.fileExists(atPath: destination.path) {
                    // Same transfer ID is already claimed/processing. Drop the
                    // duplicate pending copy and never process it twice.
                    try? manager.removeItem(at: directory)
                    rejected += 1
                    continue
                }
                try manager.moveItem(at: directory, to: destination)
                movedDestination = destination
                try? manager.setAttributes(
                    [.protectionKey: ShareHandoffConstants.fileProtection],
                    ofItemAtPath: destination.path
                )
                let job = try buildJob(manifest: manifest, directory: destination)
                return ShareInboxClaimResult(job: job, rejectedInvalidCount: rejected)
            } catch {
                rejected += 1
                if let movedDestination {
                    try? manager.removeItem(at: movedDestination)
                } else {
                    try? manager.removeItem(at: directory)
                }
            }
        }
        return ShareInboxClaimResult(job: nil, rejectedInvalidCount: rejected)
    }

    /// Loads a job that was claimed earlier. Used after an app restart so a
    /// persisted transfer state can be reconciled without claiming it twice.
    func loadProcessingJob(transferId: String) -> ClaimedShareJob? {
        guard ShareHandoffValidator.isValidTransferID(transferId) else { return nil }
        guard let directory = try? safeChild(of: processingURL, component: transferId) else { return nil }
        guard FileManager.default.fileExists(atPath: directory.path) else { return nil }
        do {
            let manifest = try loadAndValidateManifest(in: directory, expectedTransferID: transferId)
            return try buildJob(manifest: manifest, directory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            return nil
        }
    }

    func firstProcessingJob() -> ClaimedShareJob? {
        guard let directories = try? FileManager.default.contentsOfDirectory(
            at: processingURL,
            includingPropertiesForKeys: nil,
            options: []
        ) else { return nil }
        for directory in directories.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if let job = loadProcessingJob(transferId: directory.lastPathComponent) {
                return job
            }
        }
        return nil
    }

    func deleteJob(transferId: String) {
        guard ShareHandoffValidator.isValidTransferID(transferId) else { return }
        let manager = FileManager.default
        for base in [pendingURL, processingURL] {
            if let directory = try? safeChild(of: base, component: transferId) {
                try? manager.removeItem(at: directory)
            }
        }
    }

    func deletePendingJob(transferId: String) {
        guard ShareHandoffValidator.isValidTransferID(transferId) else { return }
        if let directory = try? safeChild(of: pendingURL, component: transferId) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    // MARK: - Validation

    private func loadAndValidateManifest(in directory: URL, expectedTransferID: String) throws -> ShareHandoffManifest {
        try rejectSymlink(directory, directory: true)
        guard ShareHandoffValidator.isValidTransferID(expectedTransferID) else {
            throw ShareHandoffError.invalidTransferID
        }
        let manifestURL = directory.appendingPathComponent(ShareHandoffConstants.manifestFileName, isDirectory: false)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: manifestURL.path)
        } catch {
            throw ShareHandoffError.missingFile
        }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw ShareHandoffError.symlinkRejected
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            throw ShareHandoffError.missingFile
        }
        let manifestSize = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        guard manifestSize >= 0, manifestSize <= Int64(ShareHandoffConstants.maxManifestBytes) else {
            throw ShareHandoffError.invalidManifest("Manifestgröße ungültig")
        }
        let data: Data
        do {
            data = try Data(contentsOf: manifestURL)
        } catch {
            throw ShareHandoffError.ioFailure
        }
        guard data.count <= ShareHandoffConstants.maxManifestBytes else {
            throw ShareHandoffError.invalidManifest("zu groß")
        }
        let manifest: ShareHandoffManifest
        do {
            manifest = try JSONDecoder().decode(ShareHandoffManifest.self, from: data)
        } catch {
            throw ShareHandoffError.invalidManifest("nicht lesbar")
        }
        try ShareHandoffValidator.validate(manifest)
        guard manifest.transferId == expectedTransferID else {
            throw ShareHandoffError.invalidTransferID
        }
        return manifest
    }

    private func buildJob(manifest: ShareHandoffManifest, directory: URL) throws -> ClaimedShareJob {
        let itemsDirectory = directory.appendingPathComponent(ShareHandoffConstants.itemsDirectoryName, isDirectory: true)
        try validateItemsDirectory(itemsDirectory, manifest: manifest)
        var urls: [URL] = []
        for item in manifest.items {
            let url = try safeFileURL(of: itemsDirectory, component: item.storedFileName)
            try validateItemFile(url, item: item)
            urls.append(url)
        }
        return ClaimedShareJob(manifest: manifest, directoryURL: directory, itemURLs: urls)
    }

    private func validateItemsDirectory(_ itemsDirectory: URL, manifest: ShareHandoffManifest) throws {
        try rejectSymlink(itemsDirectory, directory: true)
        let entries: [URL]
        do {
            entries = try FileManager.default.contentsOfDirectory(
                at: itemsDirectory,
                includingPropertiesForKeys: nil,
                options: []
            )
        } catch {
            throw ShareHandoffError.missingFile
        }
        let expected = Set(manifest.items.map { $0.storedFileName })
        let actual = Set(entries.map { $0.lastPathComponent })
        guard actual == expected else {
            throw ShareHandoffError.invalidManifest("Dateiliste passt nicht")
        }
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isSymbolicLinkKey])
            if values?.isSymbolicLink == true { throw ShareHandoffError.symlinkRejected }
        }
    }

    private func validateItemFile(_ url: URL, item: ShareHandoffItem) throws {
        let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        if values?.isSymbolicLink == true { throw ShareHandoffError.symlinkRejected }
        guard values?.isRegularFile == true else { throw ShareHandoffError.missingFile }
        let result: (byteCount: Int64, sha256: String)
        do {
            result = try ShareHandoffFileIO.sha256Hex(ofFileAt: url, maxBytes: ShareHandoffConstants.maxFileBytes)
        } catch let error as ShareHandoffError {
            throw error
        } catch {
            throw ShareHandoffError.ioFailure
        }
        guard result.byteCount == item.byteCount else { throw ShareHandoffError.sizeMismatch }
        guard result.sha256 == item.sha256 else { throw ShareHandoffError.hashMismatch }
    }
}

// MARK: - Local outgoing job builder (no App Group)

struct ShareOutgoingLimits: Sendable {
    let maxItems: Int
    let maxFileBytes: Int64
    let maxTotalBytes: Int64

    /// Limits for files picked inside the main app.
    static let app = ShareOutgoingLimits(
        maxItems: ShareHandoffConstants.maxItems,
        maxFileBytes: ShareHandoffConstants.maxFileBytes,
        maxTotalBytes: ShareHandoffConstants.maxTotalBytes
    )

    /// The share-sheet transfer stays in the foreground and uses Bluetooth LE.
    /// Large files are not realistic there, so count and total size are capped.
    static let shareSheet = ShareOutgoingLimits(
        maxItems: 10,
        maxFileBytes: 10 * 1024 * 1024,
        maxTotalBytes: 10 * 1024 * 1024
    )
}

enum ShareOutgoingJobError: Error, LocalizedError, Equatable {
    case noFiles
    case tooManyItems(Int)
    case itemTooLarge(Int64)
    case totalTooLarge(Int64)
    case folderNotSupported(String)
    case symlinkRejected(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .noFiles:
            return "Es wurden keine Dateien ausgewählt."
        case .tooManyItems(let max):
            return "Es wurden zu viele Dateien ausgewählt (maximal \(max))."
        case .itemTooLarge(let max):
            return "Eine Datei ist zu groß (maximal \(ByteCountFormatter.string(fromByteCount: max, countStyle: .file)))."
        case .totalTooLarge(let max):
            return "Die Auswahl ist zu groß (maximal \(ByteCountFormatter.string(fromByteCount: max, countStyle: .file)))."
        case .folderNotSupported(let name):
            return "Ordner können nicht gesendet werden: \(name)."
        case .symlinkRejected(let name):
            return "Symbolische Links können nicht gesendet werden: \(name)."
        case .unreadable(let name):
            return "Die Datei kann nicht gelesen werden: \(name)."
        }
    }
}

/// Stages files picked from the Files app (or file URLs) into a local protected
/// job: bounded streaming copy, SHA-256, sanitized display names and full
/// manifest validation before the job is claimed.
enum ShareOutgoingJobBuilder {
    static func stageFiles(urls: [URL], store: ShareInboxStore, limits: ShareOutgoingLimits) throws -> ClaimedShareJob {
        guard !urls.isEmpty else { throw ShareOutgoingJobError.noFiles }
        guard urls.count <= limits.maxItems else { throw ShareOutgoingJobError.tooManyItems(limits.maxItems) }

        let staging = try store.createStagingDirectory()
        var items: [ShareHandoffItem] = []
        var total: Int64 = 0
        let manifestTransferID = UUID().uuidString.lowercased()
        do {
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }

                let rawName = url.lastPathComponent
                let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
                if values?.isSymbolicLink == true { throw ShareOutgoingJobError.symlinkRejected(rawName) }
                if values?.isDirectory == true { throw ShareOutgoingJobError.folderNotSupported(rawName) }
                guard values?.isRegularFile == true else { throw ShareOutgoingJobError.unreadable(rawName) }

                let fileName = ShareHandoffValidator.sanitizeFileName(rawName)
                guard ShareHandoffValidator.isValidFileName(fileName) else {
                    throw ShareHandoffError.invalidFileName
                }
                let itemID = UUID().uuidString.lowercased()
                let destination = try store.stagedItemURL(in: staging, itemID: itemID)
                let perFileLimit = min(limits.maxFileBytes, ShareHandoffConstants.maxFileBytes)
                let written: (byteCount: Int64, sha256: String)
                do {
                    written = try ShareHandoffFileIO.copyBounded(from: url, to: destination, maxBytes: perFileLimit)
                } catch let error as ShareHandoffError where error == .itemTooLarge {
                    throw ShareOutgoingJobError.itemTooLarge(perFileLimit)
                }
                let (sum, overflow) = total.addingReportingOverflow(written.byteCount)
                guard !overflow, sum <= limits.maxTotalBytes else {
                    throw ShareOutgoingJobError.totalTooLarge(limits.maxTotalBytes)
                }
                total = sum
                items.append(ShareHandoffItem(
                    id: itemID,
                    fileName: fileName,
                    contentType: contentType(for: fileName),
                    byteCount: written.byteCount,
                    sha256: written.sha256,
                    kind: .file
                ))
            }

            let manifest = ShareHandoffManifest(
                version: ShareHandoffConstants.manifestVersion,
                transferId: manifestTransferID,
                createdAtMillis: ShareHandoffValidator.nowMillis(),
                items: items
            )
            try ShareHandoffValidator.validate(manifest)
            try store.finalizeStagingDirectory(staging, manifest: manifest)
            let claim = store.claimNextJob(preferredTransferId: manifest.transferId)
            guard let job = claim.job else {
                store.deletePendingJob(transferId: manifest.transferId)
                throw ShareHandoffError.ioFailure
            }
            return job
        } catch {
            store.discardStagingDirectory(staging)
            throw error
        }
    }

    static func contentType(for fileName: String) -> String {
        let ext = (fileName as NSString).pathExtension
        if !ext.isEmpty, let type = UTType(filenameExtension: ext), let mime = type.preferredMIMEType,
           ShareHandoffValidator.isValidContentType(mime) {
            return mime
        }
        return "application/octet-stream"
    }
}
