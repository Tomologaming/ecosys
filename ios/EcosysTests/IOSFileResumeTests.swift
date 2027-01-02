import XCTest

@MainActor
final class IOSFileResumeTests: XCTestCase {
    private func makeOffer(data: Data) -> IOSIncomingFileOffer {
        let chunks = IOSFileTransferRules.chunkCount(for: UInt64(data.count)) ?? 0
        return IOSIncomingFileOffer(
            transferID: UUID().uuidString.lowercased(),
            fileName: "resume-\\(UUID().uuidString.lowercased()).bin",
            size: UInt64(data.count),
            chunks: chunks,
            sha256: IOSFileChunker.sha256Hex(of: data)
        )
    }

    private func senderID(_ seed: String) -> String {
        "noise-" + String(repeating: seed, count: 64).prefix(64)
    }

    // MARK: - Record validation and binding

    func testIncomingResumeRecordValidatesAndBindsPeerTransferAndFile() throws {
        let data = Data(repeating: 0xAB, count: 40_000)
        let offer = makeOffer(data: data)
        let peer = senderID("a")
        let record = IOSIncomingResumeRecord(
            transferId: offer.transferID,
            fileName: offer.fileName,
            size: offer.size,
            chunks: offer.chunks,
            sha256: offer.sha256,
            receivedChunks: 1,
            senderId: peer,
            partialPath: "/tmp/test.part",
            updatedAtMs: 1_000
        )
        XCTAssertTrue(record.validate())
        XCTAssertEqual(record.partialBytes, UInt64(IOSFileTransferRules.chunkBytes))
        XCTAssertTrue(record.matches(offer: offer, senderID: peer))
        // Foreign device must never resume the partial.
        XCTAssertFalse(record.matches(offer: offer, senderID: senderID("b")))
        // Changed file size or hash must never resume the partial.
        let changedHash = IOSIncomingFileOffer(
            transferID: offer.transferID, fileName: offer.fileName,
            size: offer.size, chunks: offer.chunks,
            sha256: String(repeating: "0", count: 64)
        )
        XCTAssertFalse(record.matches(offer: changedHash, senderID: peer))
        let changedSize = IOSIncomingFileOffer(
            transferID: offer.transferID, fileName: offer.fileName,
            size: offer.size + 1, chunks: offer.chunks + 1,
            sha256: offer.sha256
        )
        XCTAssertFalse(record.matches(offer: changedSize, senderID: peer))

        let advanced = record.advance(receivedChunks: 2, nowMs: 2_000)
        XCTAssertEqual(advanced?.receivedChunks, 2)
        XCTAssertEqual(advanced?.partialBytes, offer.size)
        XCTAssertNil(record.advance(receivedChunks: 0, nowMs: 2_000))
        XCTAssertNil(record.advance(receivedChunks: offer.chunks + 1, nowMs: 2_000))

        XCTAssertFalse(record.isExpired(nowMs: 1_000 + IOSIncomingResumeRecord.retentionMs))
        XCTAssertTrue(record.isExpired(nowMs: 1_000 + IOSIncomingResumeRecord.retentionMs + 1))

        var bad = record
        bad = IOSIncomingResumeRecord(
            transferId: record.transferId, fileName: record.fileName, size: record.size,
            chunks: record.chunks, sha256: record.sha256, receivedChunks: record.receivedChunks,
            senderId: "device-1", partialPath: record.partialPath, updatedAtMs: record.updatedAtMs
        )
        XCTAssertFalse(bad.validate())
    }

    func testOutgoingResumeRecordMatchesOnlySamePeerFileAndSource() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ecosys-resume-\\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("source.bin")
        let data = Data(repeating: 0x5C, count: 4_000)
        try data.write(to: source)
        let offer = makeOffer(data: data)
        let peer = senderID("c")
        let record = IOSOutgoingResumeRecord(
            transferId: offer.transferID, fileName: offer.fileName, size: offer.size,
            chunks: offer.chunks, sha256: offer.sha256, peerId: peer,
            sourcePath: source.path, sentChunks: 0, updatedAtMs: 1_000
        )
        XCTAssertTrue(record.validate())
        XCTAssertTrue(record.matches(
            sourceURL: source, fileName: offer.fileName, size: offer.size,
            chunks: offer.chunks, sha256: offer.sha256, peerId: peer
        ))
        XCTAssertFalse(record.matches(
            sourceURL: source, fileName: offer.fileName, size: offer.size,
            chunks: offer.chunks, sha256: offer.sha256, peerId: senderID("d")
        ))
        XCTAssertFalse(record.matches(
            sourceURL: directory.appendingPathComponent("other.bin"),
            fileName: offer.fileName, size: offer.size,
            chunks: offer.chunks, sha256: offer.sha256, peerId: peer
        ))
        XCTAssertTrue(record.isExpired(nowMs: 1_000 + IOSIncomingResumeRecord.retentionMs + 1))
    }

    // MARK: - Store persistence

    func testStorePersistsDeletesAndPrunesIncomingRecords() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ecosys-resume-store-\\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try TransferResumeStore(baseDirectory: base)
        let quarantine = try IOSFileQuarantineReceiver.quarantineDirectory()
        let partial = quarantine.appendingPathComponent("resume-\\(UUID().uuidString).part", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: partial) }
        let data = Data(repeating: 0x33, count: 40_000)
        let offer = makeOffer(data: data)
        let record = IOSIncomingResumeRecord(
            transferId: offer.transferID, fileName: offer.fileName, size: offer.size,
            chunks: offer.chunks, sha256: offer.sha256, receivedChunks: 1,
            senderId: senderID("e"), partialPath: partial.path, updatedAtMs: 10_000
        )
        // Partial must exist with exact persisted size before saving.
        try Data(repeating: 0x33, count: IOSFileTransferRules.chunkBytes).write(to: partial)
        try store.saveIncoming(record)
        XCTAssertEqual(store.loadIncoming(nowMs: 20_000).map(\.transferId), [offer.transferID])
        XCTAssertEqual(store.incomingRecord(transferId: offer.transferID), record)

        // Expired records are pruned together with their partial file.
        let loadedAfterExpiry = store.loadIncoming(nowMs: 10_000 + IOSIncomingResumeRecord.retentionMs + 1)
        XCTAssertTrue(loadedAfterExpiry.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertNil(store.incomingRecord(transferId: offer.transferID))
    }

    func testStoreDeleteRemovesPartialAndOutgoingRecord() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ecosys-resume-store-\\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = try TransferResumeStore(baseDirectory: base)
        let quarantine = try IOSFileQuarantineReceiver.quarantineDirectory()
        let partial = quarantine.appendingPathComponent("resume-\\(UUID().uuidString).part", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: partial) }
        let data = Data(repeating: 0x44, count: 2_000)
        let offer = makeOffer(data: data)
        let record = IOSIncomingResumeRecord(
            transferId: offer.transferID, fileName: offer.fileName, size: offer.size,
            chunks: offer.chunks, sha256: offer.sha256, receivedChunks: offer.chunks,
            senderId: senderID("f"), partialPath: partial.path, updatedAtMs: 10_000
        )
        try data.write(to: partial)
        try store.saveIncoming(record)
        store.deleteIncoming(transferId: offer.transferID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertNil(store.incomingRecord(transferId: offer.transferID))

        let outgoing = IOSOutgoingResumeRecord(
            transferId: offer.transferID, fileName: offer.fileName, size: offer.size,
            chunks: offer.chunks, sha256: offer.sha256, peerId: senderID("a"),
            sourcePath: "/tmp/source.bin", sentChunks: 0, updatedAtMs: 10_000
        )
        try store.saveOutgoing(outgoing)
        XCTAssertEqual(store.loadOutgoing(nowMs: 20_000).count, 1)
        store.deleteOutgoing(transferId: offer.transferID)
        XCTAssertTrue(store.loadOutgoing(nowMs: 20_000).isEmpty)
    }

    // MARK: - Sender state machine offset

    func testSenderStateMachineStartsAtResumeOffset() {
        let data = Data(repeating: 0x77, count: 32_768 * 3)
        let offer = makeOffer(data: data)
        var machine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 3)
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.acceptedOffset(offset: 2)), .sendChunk(index: 2))
        XCTAssertEqual(machine.currentChunkIndex, 2)
        XCTAssertEqual(machine.handle(.ack(index: 1)), .none, "stale ack is ignored")
        XCTAssertEqual(machine.handle(.ack(index: 2)), .sendFinish)
        XCTAssertEqual(machine.handle(.complete(sha256: offer.sha256)), .succeeded)
    }

    func testSenderStateMachineRejectsOutOfRangeOffset() {
        let offer = makeOffer(data: Data(repeating: 0x11, count: 32_768))
        var machine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 3)
        _ = machine.handle(.start)
        XCTAssertEqual(machine.handle(.acceptedOffset(offset: 5)), .failed("protocol_error"))
        XCTAssertTrue(machine.isTerminal)
    }

    // MARK: - Receiver resume

    func testReceiverResumesPersistedPartialAndVerifiesWholeFile() throws {
        let data = Data((0..<(32_768 * 2 + 123)).map { UInt8($0 % 251) })
        let offer = makeOffer(data: data)
        let chunks = [
            data.subdata(in: 0..<32_768),
            data.subdata(in: 32_768..<65_536),
            data.subdata(in: 65_536..<data.count)
        ]
        let receiver = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        try receiver.accept()
        XCTAssertTrue(try receiver.appendChunk(index: 0, base64: chunks[0].base64EncodedString()))
        XCTAssertEqual(receiver.receivedChunks, 1)
        guard let partial = receiver.partialFileURL else {
            return XCTFail("Partial file missing")
        }
        try receiver.suspend()

        let resumed = try IOSFileQuarantineReceiver(
            offer: offer, capacityProvider: { _ in Int64.max }, resumePartialURL: partial
        )
        try resumed.accept(resumeFromChunks: 1)
        XCTAssertEqual(resumed.receivedChunks, 1)
        XCTAssertTrue(try resumed.appendChunk(index: 1, base64: chunks[1].base64EncodedString()))
        XCTAssertTrue(try resumed.appendChunk(index: 2, base64: chunks[2].base64EncodedString()))
        let destination = try resumed.finish()
        defer { try? FileManager.default.removeItem(at: destination) }
        XCTAssertEqual(try Data(contentsOf: destination), data)
    }
}
