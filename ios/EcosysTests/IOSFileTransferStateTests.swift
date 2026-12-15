import XCTest

final class IOSFileTransferStateTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("EcosysTransferStateTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    // MARK: - Chunking and hashing

    func testChunkerProducesOrderedOffsetsAndLengths() {
        XCTAssertEqual(IOSFileChunker.chunks(for: 0), [])
        let chunks = IOSFileChunker.chunks(for: 32_769)
        XCTAssertEqual(chunks, [
            IOSFileChunk(index: 0, offset: 0, length: 32_768),
            IOSFileChunk(index: 1, offset: 32_768, length: 1)
        ])
        let maxChunks = IOSFileChunker.chunks(for: 100 * 1024 * 1024)
        XCTAssertEqual(maxChunks.count, 3200)
        XCTAssertEqual(maxChunks.last?.index, UInt32(3199))
        XCTAssertEqual(maxChunks.last?.offset, UInt64(3199 * 32_768))
        XCTAssertEqual(maxChunks.last?.length, Int(32_768))
        XCTAssertEqual(IOSFileChunker.chunks(for: 100 * 1024 * 1024 + 1), [])
    }

    func testSHA256KnownVector() {
        XCTAssertEqual(
            IOSFileChunker.sha256Hex(of: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            ShareHandoffFileIO.sha256Hex(of: Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
    }

    func testChunkSourceReadsExactOrderedChunksAndRejectsInvalidIndex() throws {
        let payload = Data((0..<(32_768 * 2 + 17)).map { UInt8($0 % 251) })
        let url = tempRoot.appendingPathComponent("payload.bin")
        try payload.write(to: url)

        let source = try IOSFileChunkSource(url: url)
        XCTAssertEqual(source.size, UInt64(payload.count))
        XCTAssertEqual(source.chunks, 3)
        XCTAssertEqual(source.sha256, IOSFileChunker.sha256Hex(of: payload))

        let chunk0 = try source.readChunk(at: 0)
        let chunk1 = try source.readChunk(at: 1)
        let chunk2 = try source.readChunk(at: 2)
        XCTAssertEqual(chunk0.count, 32_768)
        XCTAssertEqual(chunk1.count, 32_768)
        XCTAssertEqual(chunk2.count, 17)
        XCTAssertEqual(chunk0 + chunk1 + chunk2, payload)

        XCTAssertThrowsError(try source.readChunk(at: 3)) { error in
            XCTAssertEqual(error as? IOSFileChunkError, .invalidIndex)
        }
        source.close()
        XCTAssertThrowsError(try source.readChunk(at: 0)) { error in
            XCTAssertEqual(error as? IOSFileChunkError, .unreadable)
        }
    }

    func testChunkSourceRejectsDirectoriesAndOversizedFiles() throws {
        let directory = tempRoot.appendingPathComponent("folder", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        XCTAssertThrowsError(try IOSFileChunkSource(url: directory)) { error in
            XCTAssertEqual(error as? IOSFileChunkError, .notRegularFile)
        }

        let fileURL = tempRoot.appendingPathComponent("large.bin")
        try Data(repeating: 0, count: 16).write(to: fileURL)
        XCTAssertThrowsError(try IOSFileChunker.sha256Hex(ofFileAt: fileURL, maxBytes: 15)) { error in
            XCTAssertEqual(error as? IOSFileChunkError, .tooLarge)
        }
    }

    // MARK: - Sender state machine (happy path, order, duplicates, terminal cases)

    func testSenderHappyPathWithDuplicateAckAndAuthenticatedComplete() {
        let offer = makeOffer(size: 32_768 * 2 + 5, chunks: 3)
        var machine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 3)
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.accepted), .sendChunk(index: 0))
        XCTAssertEqual(machine.handle(.accepted), .none)
        XCTAssertEqual(machine.handle(.ack(index: 0)), .sendChunk(index: 1))
        XCTAssertEqual(machine.handle(.ack(index: 0)), .none, "stale duplicate ack must be ignored")
        XCTAssertEqual(machine.handle(.ack(index: 1)), .sendChunk(index: 2))
        XCTAssertEqual(machine.handle(.ack(index: 2)), .sendFinish)
        XCTAssertEqual(machine.handle(.complete(sha256: offer.sha256)), .succeeded)
        XCTAssertTrue(machine.isTerminal)
        XCTAssertEqual(machine.handle(.complete(sha256: offer.sha256)), .none)
        XCTAssertEqual(machine.handle(.cancel), .none)
    }

    func testSenderEmptyFileFinishesWithoutChunks() {
        let emptySHA = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let offer = makeOffer(size: 0, chunks: 0, sha256: emptySHA)
        var machine = IOSFileSenderStateMachine(offer: offer)
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.accepted), .sendFinish)
        XCTAssertEqual(machine.handle(.complete(sha256: emptySHA)), .succeeded)
    }

    func testSenderRejectsInvalidOffersAndProtocolViolations() {
        for badOffer in [
            makeOffer(fileName: "../evil.bin"),
            makeOffer(transferID: "bad id"),
            makeOffer(sha256: String(repeating: "A", count: 64)),
            makeOffer(size: IOSFileTransferRules.maxFileBytes + 1, chunks: 1),
            makeOffer(size: 32_769, chunks: 1)
        ] {
            var machine = IOSFileSenderStateMachine(offer: badOffer)
            XCTAssertEqual(machine.handle(.start), .failed("invalid_offer"))
            XCTAssertTrue(machine.isTerminal)
        }

        let offer = makeOffer(size: 32_768 * 2, chunks: 2)
        var machine = IOSFileSenderStateMachine(offer: offer)
        XCTAssertEqual(machine.handle(.accepted), .none, "accept before start is ignored")
        XCTAssertEqual(machine.handle(.complete(sha256: offer.sha256)), .none, "complete before offer is ignored")
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.accepted), .sendChunk(index: 0))
        XCTAssertEqual(machine.handle(.ack(index: 1)), .failed("protocol_error"), "future ack must fail closed")
        XCTAssertTrue(machine.isTerminal)
    }

    func testSenderRejectsWrongCompleteDigest() {
        let offer = makeOffer(size: 32_768, chunks: 1)
        var machine = IOSFileSenderStateMachine(offer: offer)
        _ = machine.handle(.start)
        _ = machine.handle(.accepted)
        XCTAssertEqual(machine.handle(.ack(index: 0)), .sendFinish)
        XCTAssertEqual(machine.handle(.complete(sha256: String(repeating: "f", count: 64))), .failed("hash_mismatch"))
        XCTAssertTrue(machine.isTerminal)
    }

    // MARK: - Retries, timeouts, cancel and errors

    func testSenderOfferTimeoutRetriesAreBounded() {
        let offer = makeOffer(size: 100, chunks: 1)
        var machine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 3)
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.timeout), .sendOffer)
        XCTAssertEqual(machine.handle(.timeout), .sendOffer)
        XCTAssertEqual(machine.handle(.timeout), .failed("timeout"))
        XCTAssertTrue(machine.isTerminal)
    }

    func testSenderChunkTimeoutRetriesSameChunkAndResetsAfterAck() {
        let offer = makeOffer(size: 32_768 * 2, chunks: 2)
        var machine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 2)
        _ = machine.handle(.start)
        XCTAssertEqual(machine.handle(.accepted), .sendChunk(index: 0))
        XCTAssertEqual(machine.handle(.timeout), .sendChunk(index: 0))
        XCTAssertEqual(machine.handle(.timeout), .failed("timeout"))

        var retryMachine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 2)
        _ = retryMachine.handle(.start)
        _ = retryMachine.handle(.accepted)
        _ = retryMachine.handle(.timeout)
        XCTAssertEqual(retryMachine.handle(.ack(index: 0)), .sendChunk(index: 1))
        XCTAssertEqual(retryMachine.handle(.timeout), .sendChunk(index: 1))
        XCTAssertEqual(retryMachine.handle(.ack(index: 1)), .sendFinish)
        XCTAssertEqual(retryMachine.handle(.timeout), .sendFinish)
        XCTAssertEqual(retryMachine.handle(.timeout), .failed("timeout"))
    }

    func testSenderFinishTimeoutIsBounded() {
        let offer = makeOffer(size: 100, chunks: 1)
        var machine = IOSFileSenderStateMachine(offer: offer, maxAttempts: 2)
        _ = machine.handle(.start)
        _ = machine.handle(.accepted)
        XCTAssertEqual(machine.handle(.ack(index: 0)), .sendFinish)
        XCTAssertEqual(machine.handle(.timeout), .sendFinish)
        XCTAssertEqual(machine.handle(.timeout), .failed("timeout"))
    }

    func testSenderCancelPeerErrorAndDisconnect() {
        let offer = makeOffer(size: 100, chunks: 1)
        var cancelled = IOSFileSenderStateMachine(offer: offer)
        _ = cancelled.handle(.start)
        XCTAssertEqual(cancelled.handle(.cancel), .cancelled)
        XCTAssertTrue(cancelled.isTerminal)
        XCTAssertEqual(cancelled.handle(.timeout), .none)

        var peerError = IOSFileSenderStateMachine(offer: offer)
        _ = peerError.handle(.start)
        XCTAssertEqual(peerError.handle(.peerError(code: "declined")), .failed("declined"))

        var unknownError = IOSFileSenderStateMachine(offer: offer)
        _ = unknownError.handle(.start)
        XCTAssertEqual(unknownError.handle(.peerError(code: "not-a-code")), .failed("protocol_error"))

        var disconnected = IOSFileSenderStateMachine(offer: offer)
        _ = disconnected.handle(.start)
        XCTAssertEqual(disconnected.handle(.disconnected), .failed("connection_lost"))
    }

    // MARK: - Persistence and recovery

    func testPersistedStateValidation() {
        let validID = UUID().uuidString.lowercased()
        let valid = PersistedTransferState(
            jobTransferID: UUID().uuidString.lowercased(),
            phase: .transferring,
            completedItemIDs: [validID],
            currentItemIndex: 1,
            bytesTransferred: 100,
            totalBytes: 200,
            peerName: "Ecosys-iPhone",
            errorMessage: nil
        )
        XCTAssertTrue(valid.validate())

        XCTAssertFalse(PersistedTransferState(jobTransferID: "../x", phase: .scanning).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, bytesTransferred: 201, totalBytes: 200).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, bytesTransferred: -1, totalBytes: 200).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, totalBytes: ShareHandoffConstants.maxTotalBytes + 1).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, currentItemIndex: ShareHandoffConstants.maxItems + 1).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, completedItemIDs: [validID, validID]).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, completedItemIDs: ["../bad"]).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, peerName: String(repeating: "x", count: 129)).validate())
        XCTAssertFalse(PersistedTransferState(jobTransferID: valid.jobTransferID, phase: .transferring, errorMessage: String(repeating: "x", count: 513)).validate())
    }

    func testStateStoreRoundTripClearAndTamperedFile() throws {
        let store = try TransferStateStore(baseDirectory: tempRoot.appendingPathComponent("state"))
        let snapshot = PersistedTransferState(
            jobTransferID: UUID().uuidString.lowercased(),
            phase: .transferring,
            completedItemIDs: [],
            currentItemIndex: 0,
            bytesTransferred: 4096,
            totalBytes: 8192,
            peerName: "Ecosys-iPhone",
            errorMessage: nil
        )
        try store.save(snapshot)
        XCTAssertEqual(store.load(), snapshot)

        let tampered = PersistedTransferState(
            jobTransferID: snapshot.jobTransferID,
            phase: .transferring,
            bytesTransferred: 9000,
            totalBytes: 8192
        )
        XCTAssertThrowsError(try store.save(tampered))

        try Data("not-json".utf8).write(to: store.fileURL)
        XCTAssertNil(store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL.path))

        try store.save(snapshot)
        store.clear()
        XCTAssertNil(store.load())
    }

    func testRelaunchReconciliationMarksInProgressAsInterruptedAndKeepsTerminalStates() {
        let inProgress = PersistedTransferState(
            jobTransferID: UUID().uuidString.lowercased(),
            phase: .transferring,
            completedItemIDs: [],
            currentItemIndex: 0,
            bytesTransferred: 50,
            totalBytes: 100
        )
        let reconciled = TransferStateStore.reconcileAfterRelaunch(inProgress)
        XCTAssertEqual(reconciled.phase, .interrupted)
        XCTAssertEqual(reconciled.errorMessage, TransferStateStore.interruptMessage)
        XCTAssertEqual(reconciled.bytesTransferred, inProgress.bytesTransferred)
        XCTAssertEqual(reconciled.jobTransferID, inProgress.jobTransferID)
        XCTAssertFalse(reconciled.phase.isInProgress)

        let failed = PersistedTransferState(
            jobTransferID: inProgress.jobTransferID,
            phase: .failed,
            errorMessage: "previous failure"
        )
        XCTAssertEqual(TransferStateStore.reconcileAfterRelaunch(failed), failed)

        let completed = PersistedTransferState(
            jobTransferID: inProgress.jobTransferID,
            phase: .completed,
            bytesTransferred: 100,
            totalBytes: 100
        )
        XCTAssertEqual(TransferStateStore.reconcileAfterRelaunch(completed), completed)

        for phase in [PersistedTransferState.Phase.claimed, .scanning, .deviceSelected, .connecting, .awaitingSAS, .authenticated, .transferring] {
            XCTAssertTrue(phase.isInProgress, "\(phase)")
        }
        for phase in [PersistedTransferState.Phase.completed, .failed, .cancelled, .interrupted] {
            XCTAssertFalse(phase.isInProgress, "\(phase)")
        }
    }

    // MARK: - Helpers

    private func makeOffer(
        transferID: String = UUID().uuidString.lowercased(),
        fileName: String = "file.bin",
        size: UInt64 = 100,
        chunks: UInt32 = 1,
        sha256: String = String(repeating: "a", count: 64)
    ) -> IOSIncomingFileOffer {
        IOSIncomingFileOffer(
            transferID: transferID,
            fileName: fileName,
            size: size,
            chunks: chunks,
            sha256: sha256
        )
    }
}
