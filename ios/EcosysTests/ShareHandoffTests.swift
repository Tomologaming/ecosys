import XCTest

final class ShareHandoffTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("EcosysShareHandoffTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Local path containment

    func testPathContainmentTreatsPrivateVarSpellingConsistentlyForNewChildren() {
        let stagingRoot = URL(
            fileURLWithPath: "/private/var/mobile/Containers/Data/Application/ABC/tmp/EcosysShareSessions/session/Inbox/staging",
            isDirectory: true
        )
        let stageDir = stagingRoot.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
        let notYetCreatedItem = stageDir.appendingPathComponent("item.bin", isDirectory: false)
        let siblingEscape = URL(
            fileURLWithPath: "/var/mobile/Containers/Data/Application/ABC/tmp/EcosysShareSessions/session/Inbox/staging-other/item.bin"
        )

        XCTAssertTrue(ShareHandoffPath.isContained(stageDir, in: stagingRoot))
        XCTAssertTrue(ShareHandoffPath.isContained(notYetCreatedItem, in: stagingRoot))
        XCTAssertTrue(ShareHandoffPath.isContained(notYetCreatedItem, in: stageDir))
        XCTAssertFalse(ShareHandoffPath.isContained(stagingRoot, in: stagingRoot))
        XCTAssertTrue(ShareHandoffPath.isContained(stagingRoot, in: stagingRoot, allowEqual: true))
        XCTAssertFalse(ShareHandoffPath.isContained(siblingEscape, in: stagingRoot))
        XCTAssertFalse(ShareHandoffPath.isContained(stagingRoot, in: stageDir))
        XCTAssertFalse(ShareHandoffPath.isContained(
            URL(fileURLWithPath: "/private/var/mobile/other/item.bin"),
            in: stageDir
        ))
        XCTAssertFalse(ShareHandoffPath.isContained(
            URL(fileURLWithPath: "/private/var/mobile/Containers/Data/Application/ABC/tmp/EcosysShareSessions/session/Inbox/staging/../pending/x"),
            in: stagingRoot
        ))
    }

    func testSafePathComponentsRejectTraversalAndSeparators() {
        XCTAssertTrue(ShareHandoffPath.isSafeComponent("5B1E5B1E-0000-4000-8000-000000000000"))
        XCTAssertTrue(ShareHandoffPath.isSafeComponent("item.bin"))
        for bad in ["", ".", "..", "a/b", "a\\b", "bad\u{0}name"] {
            XCTAssertFalse(ShareHandoffPath.isSafeComponent(bad), "Expected unsafe component: \(bad)")
        }
    }

    // MARK: - Manifest validation

    func testValidManifestAndItemPassValidation() throws {
        let manifest = makeManifest(items: [
            makeItem(name: "photo 1.JPG", data: Data("image".utf8), contentType: "image/jpeg"),
            makeItem(name: "notiz.txt", data: Data("text".utf8), contentType: "text/plain", kind: .text)
        ])
        XCTAssertNoThrow(try ShareHandoffValidator.validate(manifest))
    }

    func testRejectsUnsafeFileNames() {
        let names = [
            "../evil.txt", "..", ".", ".hidden", "dir/file.txt", "dir\\file.txt",
            "C:file.txt", "bad\u{0}name.txt", " leading.txt", "trailing.txt ",
            String(repeating: "a", count: 256)
        ]
        for name in names {
            let manifest = makeManifest(items: [makeItem(name: name)])
            XCTAssertThrowsError(try ShareHandoffValidator.validate(manifest), "Expected rejection for \(name)") { error in
                XCTAssertEqual(error as? ShareHandoffError, .invalidFileName, "Name: \(name)")
            }
        }
    }

    func testSanitizeFileNameRemovesPathAndControlCharacters() {
        XCTAssertEqual(ShareHandoffValidator.sanitizeFileName("../secret/report.pdf"), "report.pdf")
        XCTAssertEqual(ShareHandoffValidator.sanitizeFileName(".hidden"), "hidden")
        XCTAssertEqual(ShareHandoffValidator.sanitizeFileName("a:b\u{0}.txt"), "a_b_.txt")
        XCTAssertEqual(ShareHandoffValidator.sanitizeFileName("   "), "Datei")
        XCTAssertEqual(ShareHandoffValidator.sanitizeFileName("notes", fallbackExtension: "txt"), "notes.txt")
        XCTAssertFalse(ShareHandoffValidator.isValidFileName("../evil"))
        XCTAssertTrue(ShareHandoffValidator.isValidFileName(ShareHandoffValidator.sanitizeFileName("../evil")))
    }

    func testRejectsInvalidTransferIdVersionTimestampAndContentType() {
        let now = ShareHandoffValidator.nowMillis()
        let item = makeItem()

        let badVersion = ShareHandoffManifest(version: 2, transferId: "transfer-1", createdAtMillis: now, items: [item])
        assertInvalidManifest(badVersion)

        let badID = ShareHandoffManifest(version: 1, transferId: "../bad id", createdAtMillis: now, items: [item])
        XCTAssertThrowsError(try ShareHandoffValidator.validate(badID)) { error in
            XCTAssertEqual(error as? ShareHandoffError, .invalidTransferID)
        }

        let future = ShareHandoffManifest(
            version: 1, transferId: "transfer-1",
            createdAtMillis: now + ShareHandoffConstants.maxClockSkewMillis + 10_000,
            items: [item]
        )
        assertInvalidManifest(future)

        let invalidType = makeManifest(items: [makeItem(contentType: "text/plain; charset=utf-8")])
        XCTAssertThrowsError(try ShareHandoffValidator.validate(invalidType)) { error in
            XCTAssertEqual(error as? ShareHandoffError, .invalidContentType)
        }

        let invalidTextType = makeManifest(items: [makeItem(contentType: "application/pdf", kind: .text)])
        XCTAssertThrowsError(try ShareHandoffValidator.validate(invalidTextType)) { error in
            XCTAssertEqual(error as? ShareHandoffError, .invalidContentType)
        }
    }

    func testRejectsDuplicatesTooManyItemsOversizedItemAndTotal() {
        let duplicate = makeItem()
        let duplicateManifest = makeManifest(items: [duplicate, duplicate])
        XCTAssertThrowsError(try ShareHandoffValidator.validate(duplicateManifest)) { error in
            XCTAssertEqual(error as? ShareHandoffError, .invalidItemID)
        }

        let tooMany = (0..<(ShareHandoffConstants.maxItems + 1)).map { _ in makeItem() }
        XCTAssertThrowsError(try ShareHandoffValidator.validate(makeManifest(items: tooMany))) { error in
            XCTAssertEqual(error as? ShareHandoffError, .tooManyItems)
        }

        let oversized = ShareHandoffItem(
            id: UUID().uuidString.lowercased(),
            fileName: "big.bin",
            contentType: "application/octet-stream",
            byteCount: ShareHandoffConstants.maxFileBytes + 1,
            sha256: String(repeating: "a", count: 64),
            kind: .file
        )
        XCTAssertThrowsError(try ShareHandoffValidator.validate(makeManifest(items: [oversized]))) { error in
            XCTAssertEqual(error as? ShareHandoffError, .itemTooLarge)
        }

        let sixLarge = (0..<6).map { _ in
            ShareHandoffItem(
                id: UUID().uuidString.lowercased(),
                fileName: "large.bin",
                contentType: "application/octet-stream",
                byteCount: ShareHandoffConstants.maxFileBytes,
                sha256: String(repeating: "b", count: 64),
                kind: .file
            )
        }
        XCTAssertThrowsError(try ShareHandoffValidator.validate(makeManifest(items: sixLarge))) { error in
            XCTAssertEqual(error as? ShareHandoffError, .totalTooLarge)
        }

        let oversizedText = makeItem(
            name: "huge.txt",
            data: Data(repeating: 0x41, count: Int(ShareHandoffConstants.maxTextBytes) + 1),
            contentType: "text/plain",
            kind: .text
        )
        XCTAssertThrowsError(try ShareHandoffValidator.validate(makeManifest(items: [oversizedText]))) { error in
            XCTAssertEqual(error as? ShareHandoffError, .itemTooLarge)
        }

        let badDigest = ShareHandoffItem(
            id: UUID().uuidString.lowercased(),
            fileName: "x.bin",
            contentType: "application/octet-stream",
            byteCount: 1,
            sha256: String(repeating: "A", count: 64),
            kind: .file
        )
        XCTAssertThrowsError(try ShareHandoffValidator.validate(makeManifest(items: [badDigest]))) { error in
            XCTAssertEqual(error as? ShareHandoffError, .invalidDigest)
        }
    }

    // MARK: - File IO limits

    func testCancelChannelRoundTripsThroughStandardDefaults() {
        let key = TransferActivityCancelChannel.defaultsKey
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        TransferActivityCancelChannel.requestCancel(jobID: "job-123")
        XCTAssertEqual(TransferActivityCancelChannel.consumePendingCancel(), "job-123")
        XCTAssertNil(TransferActivityCancelChannel.consumePendingCancel())
        TransferActivityCancelChannel.requestCancel(jobID: "")
        XCTAssertNil(TransferActivityCancelChannel.consumePendingCancel())
    }

    func testBoundedCopyAndWriteEnforceLimitsAndCleanUp() throws {
        let source = tempRoot.appendingPathComponent("source.bin")
        try Data(repeating: 0x5A, count: 32).write(to: source)
        let destination = tempRoot.appendingPathComponent("destination.bin")

        let ok = try ShareHandoffFileIO.copyBounded(from: source, to: destination, maxBytes: 32)
        XCTAssertEqual(ok.byteCount, 32)
        XCTAssertEqual(ok.sha256, ShareHandoffFileIO.sha256Hex(of: Data(repeating: 0x5A, count: 32)))
        let copied = try Data(contentsOf: destination)
        XCTAssertEqual(copied, Data(repeating: 0x5A, count: 32))

        let tooLargeDestination = tempRoot.appendingPathComponent("too-large.bin")
        XCTAssertThrowsError(try ShareHandoffFileIO.copyBounded(from: source, to: tooLargeDestination, maxBytes: 31)) { error in
            XCTAssertEqual(error as? ShareHandoffError, .itemTooLarge)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: tooLargeDestination.path))

        let writeDestination = tempRoot.appendingPathComponent("write.bin")
        XCTAssertThrowsError(try ShareHandoffFileIO.writeBounded(Data(repeating: 1, count: 10), to: writeDestination, maxBytes: 9)) { error in
            XCTAssertEqual(error as? ShareHandoffError, .itemTooLarge)
        }
    }

    // MARK: - App Group handoff store (injected temporary root)

    func testStoreStagesPublishesClaimsOnceAndDeletes() throws {
        let store = try ShareInboxStore(rootURL: tempRoot.appendingPathComponent("Inbox"))
        let staging = try store.createStagingDirectory()
        let itemID = UUID().uuidString.lowercased()
        let payload = Data("secure handoff".utf8)
        let destination = try store.stagedItemURL(in: staging, itemID: itemID)
        let written = try ShareHandoffFileIO.writeBounded(payload, to: destination, maxBytes: ShareHandoffConstants.maxTextBytes)
        let item = ShareHandoffItem(
            id: itemID,
            fileName: "note.txt",
            contentType: "text/plain",
            byteCount: written.byteCount,
            sha256: written.sha256,
            kind: .file
        )
        let manifest = makeManifest(items: [item])
        try store.finalizeStagingDirectory(staging, manifest: manifest)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))

        let first = store.claimNextJob()
        XCTAssertEqual(first.job?.manifest, manifest)
        XCTAssertEqual(first.rejectedInvalidCount, 0)
        XCTAssertEqual(first.job?.itemURLs.count, 1)
        let claimedPayload = try Data(contentsOf: first.job!.itemURLs[0])
        XCTAssertEqual(claimedPayload, payload)

        // Duplicate processing must not happen.
        let second = store.claimNextJob()
        XCTAssertNil(second.job)

        XCTAssertEqual(store.loadProcessingJob(transferId: manifest.transferId)?.manifest, manifest)
        store.deleteJob(transferId: manifest.transferId)
        XCTAssertNil(store.loadProcessingJob(transferId: manifest.transferId))
    }

    func testStoreRejectsDuplicateTransferIDInPendingOrProcessing() throws {
        let store = try ShareInboxStore(rootURL: tempRoot.appendingPathComponent("Inbox"))
        let itemData = Data("duplicate-check".utf8)
        let manifest = makeManifest(items: [makeItem(data: itemData)])

        let firstStaging = try store.createStagingDirectory()
        try writeItem(manifest.items[0], data: itemData, in: firstStaging, store: store)
        try store.finalizeStagingDirectory(firstStaging, manifest: manifest)

        let duplicateStaging = try store.createStagingDirectory()
        try writeItem(manifest.items[0], data: itemData, in: duplicateStaging, store: store)
        XCTAssertThrowsError(try store.finalizeStagingDirectory(duplicateStaging, manifest: manifest)) { error in
            guard let handoffError = error as? ShareHandoffError,
                  case .invalidManifest = handoffError else {
                return XCTFail("Expected duplicate transfer ID rejection, got \(error)")
            }
        }
        store.discardStagingDirectory(duplicateStaging)

        let claimed = store.claimNextJob()
        XCTAssertEqual(claimed.job?.manifest, manifest)

        let thirdStaging = try store.createStagingDirectory()
        try writeItem(manifest.items[0], data: itemData, in: thirdStaging, store: store)
        XCTAssertThrowsError(try store.finalizeStagingDirectory(thirdStaging, manifest: manifest)) { error in
            guard let handoffError = error as? ShareHandoffError,
                  case .invalidManifest = handoffError else {
                return XCTFail("Expected duplicate processing rejection, got \(error)")
            }
        }
        store.discardStagingDirectory(thirdStaging)
    }

    func testPurgesOnlyStaleStagingDirectories() throws {
        let store = try ShareInboxStore(rootURL: tempRoot.appendingPathComponent("Inbox"))
        let stale = try store.createStagingDirectory()
        let fresh = try store.createStagingDirectory()
        let oldDate = Date().addingTimeInterval(-7_200)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: stale.path)
        store.purgeStaleStagingDirectories()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
        store.discardStagingDirectory(fresh)
    }

    func testTamperedPendingFileIsRejectedAndDeleted() throws {
        let root = tempRoot.appendingPathComponent("Inbox")
        let store = try ShareInboxStore(rootURL: root)
        let staging = try store.createStagingDirectory()
        let itemData = Data("original-image".utf8)
        let item = makeItem(name: "photo.jpg", data: itemData, contentType: "image/jpeg")
        try writeItem(item, data: itemData, in: staging, store: store)
        let manifest = makeManifest(items: [item])
        try store.finalizeStagingDirectory(staging, manifest: manifest)

        let tamperedURL = root
            .appendingPathComponent(ShareHandoffConstants.pendingDirectoryName, isDirectory: true)
            .appendingPathComponent(manifest.transferId, isDirectory: true)
            .appendingPathComponent(ShareHandoffConstants.itemsDirectoryName, isDirectory: true)
            .appendingPathComponent(item.storedFileName, isDirectory: false)
        try Data("manipulated".utf8).write(to: tamperedURL)

        let result = store.claimNextJob()
        XCTAssertNil(result.job)
        XCTAssertGreaterThanOrEqual(result.rejectedInvalidCount, 1)
        let pendingDir = root
            .appendingPathComponent(ShareHandoffConstants.pendingDirectoryName, isDirectory: true)
            .appendingPathComponent(manifest.transferId, isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingDir.path))
    }

    func testManipulatedManifestIsRejectedAndDeleted() throws {
        let root = tempRoot.appendingPathComponent("Inbox")
        let store = try ShareInboxStore(rootURL: root)
        let transferId = UUID().uuidString.lowercased()
        let pendingDir = root
            .appendingPathComponent(ShareHandoffConstants.pendingDirectoryName, isDirectory: true)
            .appendingPathComponent(transferId, isDirectory: true)
        try FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        let unsafe = makeManifest(items: [makeItem(name: "../escape.txt")], transferId: transferId)
        let data = try JSONEncoder().encode(unsafe)
        try data.write(to: pendingDir.appendingPathComponent(ShareHandoffConstants.manifestFileName))

        let result = store.claimNextJob()
        XCTAssertNil(result.job)
        XCTAssertEqual(result.rejectedInvalidCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pendingDir.path))
    }

    func testSymlinkInStagingIsRejected() throws {
        let store = try ShareInboxStore(rootURL: tempRoot.appendingPathComponent("Inbox"))
        let staging = try store.createStagingDirectory()
        let item = makeItem(name: "link.txt", data: Data("linked".utf8), contentType: "text/plain")
        let external = tempRoot.appendingPathComponent("external.txt")
        try Data("linked".utf8).write(to: external)
        let itemsDir = staging.appendingPathComponent(ShareHandoffConstants.itemsDirectoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: itemsDir, withIntermediateDirectories: true)
        let linkURL = itemsDir.appendingPathComponent(item.storedFileName)
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: external)
        let manifest = makeManifest(items: [item])

        XCTAssertThrowsError(try store.finalizeStagingDirectory(staging, manifest: manifest)) { error in
            XCTAssertEqual(error as? ShareHandoffError, .symlinkRejected)
        }
        store.discardStagingDirectory(staging)
    }

    func testStagedItemPathTraversalIsRejected() throws {
        let store = try ShareInboxStore(rootURL: tempRoot.appendingPathComponent("Inbox"))
        let staging = try store.createStagingDirectory()
        XCTAssertThrowsError(try store.stagedItemURL(in: staging, itemID: "../outside")) { error in
            XCTAssertEqual(error as? ShareHandoffError, .invalidItemID)
        }
        store.discardStagingDirectory(staging)
    }

    // MARK: - Local outgoing job builder (no App Group)

    func testOutgoingJobBuilderStagesFilesWithHashNamesAndLimits() throws {
        let store = try ShareInboxStore(rootURL: tempRoot.appendingPathComponent("Outbox"))
        let first = tempRoot.appendingPathComponent("report.pdf")
        let second = tempRoot.appendingPathComponent("foto 1.JPG")
        let firstData = Data("pdf-bytes".utf8)
        let secondData = Data("jpeg-bytes".utf8)
        try firstData.write(to: first)
        try secondData.write(to: second)

        let job = try ShareOutgoingJobBuilder.stageFiles(urls: [first, second], store: store, limits: .app)
        XCTAssertEqual(job.manifest.items.count, 2)
        XCTAssertEqual(job.manifest.items[0].fileName, "report.pdf")
        XCTAssertEqual(job.manifest.items[1].fileName, "foto 1.JPG")
        XCTAssertEqual(job.manifest.items[0].contentType, "application/pdf")
        XCTAssertEqual(job.manifest.items[1].contentType, "image/jpeg")
        XCTAssertEqual(job.manifest.totalBytes, Int64(firstData.count + secondData.count))
        XCTAssertEqual(try Data(contentsOf: job.itemURLs[0]), firstData)
        XCTAssertEqual(try Data(contentsOf: job.itemURLs[1]), secondData)
        XCTAssertEqual(job.manifest.items[0].sha256, ShareHandoffFileIO.sha256Hex(of: firstData))
        XCTAssertNoThrow(try ShareHandoffValidator.validate(job.manifest))
        XCTAssertNil(store.claimNextJob().job)
        XCTAssertEqual(store.loadProcessingJob(transferId: job.manifest.transferId)?.manifest, job.manifest)
    }

    func testOutgoingJobBuilderRejectsEmptyTooManyAndTooLargeSelections() throws {
        let outboxRoot = tempRoot.appendingPathComponent("Outbox")
        let store = try ShareInboxStore(rootURL: outboxRoot)
        XCTAssertThrowsError(try ShareOutgoingJobBuilder.stageFiles(urls: [], store: store, limits: .app)) { error in
            XCTAssertEqual(error as? ShareOutgoingJobError, .noFiles)
        }
        let urls = (0..<3).map { index -> URL in
            let url = tempRoot.appendingPathComponent("file-\(index).bin")
            try? Data(repeating: UInt8(index + 1), count: 8).write(to: url)
            return url
        }
        let tinyLimits = ShareOutgoingLimits(maxItems: 2, maxFileBytes: 16, maxTotalBytes: 24)
        XCTAssertThrowsError(try ShareOutgoingJobBuilder.stageFiles(urls: urls, store: store, limits: tinyLimits)) { error in
            XCTAssertEqual(error as? ShareOutgoingJobError, .tooManyItems(2))
        }
        XCTAssertThrowsError(try ShareOutgoingJobBuilder.stageFiles(
            urls: [urls[0]],
            store: store,
            limits: ShareOutgoingLimits(maxItems: 10, maxFileBytes: 4, maxTotalBytes: 24)
        )) { error in
            XCTAssertEqual(error as? ShareOutgoingJobError, .itemTooLarge(4))
        }
        XCTAssertThrowsError(try ShareOutgoingJobBuilder.stageFiles(
            urls: [urls[0], urls[1]],
            store: store,
            limits: ShareOutgoingLimits(maxItems: 10, maxFileBytes: 16, maxTotalBytes: 12)
        )) { error in
            XCTAssertEqual(error as? ShareOutgoingJobError, .totalTooLarge(12))
        }
        XCTAssertNil(store.claimNextJob().job)
        let stagingRoot = outboxRoot.appendingPathComponent(ShareHandoffConstants.stagingDirectoryName, isDirectory: true)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: stagingRoot.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testOutgoingJobBuilderRejectsFoldersAndSymlinks() throws {
        let outboxRoot = tempRoot.appendingPathComponent("Outbox")
        let store = try ShareInboxStore(rootURL: outboxRoot)
        let folder = tempRoot.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertThrowsError(try ShareOutgoingJobBuilder.stageFiles(urls: [folder], store: store, limits: .app)) { error in
            XCTAssertEqual(error as? ShareOutgoingJobError, .folderNotSupported("folder"))
        }
        let target = tempRoot.appendingPathComponent("target.txt")
        try Data("target".utf8).write(to: target)
        let link = tempRoot.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try ShareOutgoingJobBuilder.stageFiles(urls: [link], store: store, limits: .app)) { error in
            XCTAssertEqual(error as? ShareOutgoingJobError, .symlinkRejected("link.txt"))
        }
        XCTAssertNil(store.claimNextJob().job)
        let stagingRoot = outboxRoot.appendingPathComponent(ShareHandoffConstants.stagingDirectoryName, isDirectory: true)
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: stagingRoot.path)) ?? []
        XCTAssertTrue(leftovers.isEmpty)
    }

    // MARK: - Helpers

    private func makeManifest(items: [ShareHandoffItem], transferId: String = UUID().uuidString.lowercased()) -> ShareHandoffManifest {
        ShareHandoffManifest(
            version: ShareHandoffConstants.manifestVersion,
            transferId: transferId,
            createdAtMillis: ShareHandoffValidator.nowMillis(),
            items: items
        )
    }

    private func makeItem(
        name: String = "file.txt",
        data: Data = Data("hello".utf8),
        contentType: String = "text/plain",
        kind: ShareHandoffItem.Kind = .file
    ) -> ShareHandoffItem {
        ShareHandoffItem(
            id: UUID().uuidString.lowercased(),
            fileName: name,
            contentType: contentType,
            byteCount: Int64(data.count),
            sha256: ShareHandoffFileIO.sha256Hex(of: data),
            kind: kind
        )
    }

    private func writeItem(_ item: ShareHandoffItem, data: Data, in staging: URL, store: ShareInboxStore) throws {
        let destination = try store.stagedItemURL(in: staging, itemID: item.id)
        let written = try ShareHandoffFileIO.writeBounded(
            data,
            to: destination,
            maxBytes: ShareHandoffConstants.maxFileBytes
        )
        XCTAssertEqual(written.byteCount, item.byteCount)
        XCTAssertEqual(written.sha256, item.sha256)
    }

    private func assertInvalidManifest(_ manifest: ShareHandoffManifest, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try ShareHandoffValidator.validate(manifest), file: file, line: line) { error in
            guard let handoffError = error as? ShareHandoffError,
                  case .invalidManifest = handoffError else {
                return XCTFail("Expected invalidManifest, got \(error)", file: file, line: line)
            }
        }
    }
}
