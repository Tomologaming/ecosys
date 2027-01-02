import XCTest

@MainActor
final class IOSFileTransferTests: XCTestCase {
    // MARK: - Quarantine receiver

    func testReceiverRejectsChunkBeforeAcceptAndInsufficientSpace() throws {
        let data = Data(repeating: 0x11, count: 4096)
        let offer = makeOffer(data: data)

        let receiver = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        XCTAssertThrowsError(try receiver.appendChunk(index: 0, base64: data.base64EncodedString())) { error in
            XCTAssertEqual(error as? IOSFileQuarantineReceiver.StoreError, .notAccepted)
        }
        receiver.discard()

        let noSpace = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in 0 })
        XCTAssertThrowsError(try noSpace.accept()) { error in
            XCTAssertEqual(error as? IOSFileQuarantineReceiver.StoreError, .insufficientSpace)
        }
        noSpace.discard()
    }

    func testReceiverRejectsInvalidOffer() {
        let offer = IOSIncomingFileOffer(
            transferID: "transfer-1",
            fileName: "../escape.bin",
            size: 0,
            chunks: 0,
            sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertThrowsError(try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })) { error in
            XCTAssertEqual(error as? IOSFileQuarantineReceiver.StoreError, .invalidOffer)
        }
    }

    func testReceiverAcceptsOrderedChunksHandlesDuplicateLastChunkAndVerifiesHash() throws {
        let data = Data((0..<(32_768 * 2 + 17)).map { UInt8($0 % 251) })
        let offer = makeOffer(data: data)
        let receiver = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        try receiver.accept()
        XCTAssertTrue(receiver.isAccepted)

        let chunks = split(data)
        XCTAssertTrue(try receiver.appendChunk(index: 0, base64: chunks[0].base64EncodedString()))
        XCTAssertTrue(try receiver.appendChunk(index: 1, base64: chunks[1].base64EncodedString()))
        XCTAssertTrue(try receiver.appendChunk(index: 2, base64: chunks[2].base64EncodedString()))
        // Retransmission of the last chunk is acknowledged without writing again.
        XCTAssertFalse(try receiver.appendChunk(index: 2, base64: chunks[2].base64EncodedString()))

        let destination = try receiver.finish()
        defer { try? FileManager.default.removeItem(at: destination) }
        let saved = try Data(contentsOf: destination)
        XCTAssertEqual(saved, data)
    }

    func testReceiverRejectsOutOfOrderOversizedAndConflictingChunks() throws {
        let data = Data(repeating: 0x22, count: 32_768 * 2)
        let offer = makeOffer(data: data)
        let chunks = split(data)

        let outOfOrder = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        try outOfOrder.accept()
        XCTAssertThrowsError(try outOfOrder.appendChunk(index: 1, base64: chunks[1].base64EncodedString())) { error in
            XCTAssertEqual(error as? IOSFileQuarantineReceiver.StoreError, .invalidChunk)
        }
        outOfOrder.discard()

        let oversized = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        try oversized.accept()
        let tooBig = Data(repeating: 0x33, count: 32_769)
        XCTAssertThrowsError(try oversized.appendChunk(index: 0, base64: tooBig.base64EncodedString())) { error in
            XCTAssertEqual(error as? IOSFileQuarantineReceiver.StoreError, .invalidChunk)
        }
        oversized.discard()

        let conflicting = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        try conflicting.accept()
        XCTAssertTrue(try conflicting.appendChunk(index: 0, base64: chunks[0].base64EncodedString()))
        let mutated = Data(repeating: 0x44, count: 32_768)
        XCTAssertThrowsError(try conflicting.appendChunk(index: 0, base64: mutated.base64EncodedString())) { error in
            XCTAssertEqual(error as? IOSFileQuarantineReceiver.StoreError, .invalidChunk)
        }
        conflicting.discard()

        let badBase64 = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        try badBase64.accept()
        XCTAssertThrowsError(try badBase64.appendChunk(index: 0, base64: "not base64!")) { error in
            XCTAssertEqual(error as? IOSFileQuarantineReceiver.StoreError, .invalidChunk)
        }
        badBase64.discard()
    }

    func testReceiverFinishRejectsHashMismatchAndDoesNotPublishFile() throws {
        let data = Data("content with wrong expected hash".utf8)
        let fileName = "mismatch-\(UUID().uuidString.lowercased()).bin"
        let offer = IOSIncomingFileOffer(
            transferID: UUID().uuidString.lowercased(),
            fileName: fileName,
            size: UInt64(data.count),
            chunks: UInt32(IOSFileTransferRules.chunkCount(for: UInt64(data.count)) ?? 0),
            sha256: String(repeating: "0", count: 64)
        )
        let receiver = try IOSFileQuarantineReceiver(offer: offer, capacityProvider: { _ in Int64.max })
        try receiver.accept()
        XCTAssertTrue(try receiver.appendChunk(index: 0, base64: data.base64EncodedString()))
        XCTAssertThrowsError(try receiver.finish())
        XCTAssertNil(try? receiver.finish())

        let documents = try FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        let published = documents.appendingPathComponent("Received Files", isDirectory: true)
            .appendingPathComponent(fileName, isDirectory: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: published.path))
    }

    func testPurgeStaleQuarantineFilesRemovesOnlyPartFiles() throws {
        let directory = try IOSFileQuarantineReceiver.quarantineDirectory()
        let stale = directory.appendingPathComponent("stale-\(UUID().uuidString).part")
        let keep = directory.appendingPathComponent("keep-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: keep) }
        try Data([1, 2, 3]).write(to: stale)
        try Data([4, 5, 6]).write(to: keep)

        IOSFileQuarantineReceiver.purgeStaleQuarantineFiles()
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
    }

    // MARK: - Rust encoder round trips

    func testEncoderRoundTripsAllFileMessageTypes() throws {
        let localKey = Data((0..<32).map { UInt8($0) })
        let payload = Data("encoder round trip".utf8)
        let offer = makeOffer(data: payload, fileName: "roundtrip.txt")

        let offerData = try IOSFileMessageEncoder.offer(localPublicKey: localKey, localPrivateKey: localKey, offer: offer)
        guard case .offer(let parsedOffer)? = IOSFileTransferWireParser.parse(envelopeData: offerData) else {
            return XCTFail("Expected parsed signed offer")
        }
        XCTAssertEqual(parsedOffer.transferID, offer.transferID)
        XCTAssertEqual(parsedOffer.fileName, offer.fileName)
        XCTAssertEqual(parsedOffer.sha256, offer.sha256)
        XCTAssertTrue(IOSClientIntegrity.isLowercaseHex(parsedOffer.signer, bytes: 32))
        XCTAssertTrue(IOSClientIntegrity.isLowercaseHex(parsedOffer.signature, bytes: 64))
        XCTAssertTrue(IOSClientIntegrity.verifyFileSignature(
            signer: parsedOffer.signer, transferID: parsedOffer.transferID,
            fileName: parsedOffer.fileName, size: parsedOffer.size, chunks: parsedOffer.chunks,
            sha256: parsedOffer.sha256, signature: parsedOffer.signature
        ))

        let acceptData = try IOSFileMessageEncoder.accept(localPublicKey: localKey, transferID: offer.transferID)
        XCTAssertEqual(IOSFileTransferWireParser.parse(envelopeData: acceptData), .accept(transferID: offer.transferID))

        let rejectData = try IOSFileMessageEncoder.reject(localPublicKey: localKey, transferID: offer.transferID)
        XCTAssertEqual(IOSFileTransferWireParser.parse(envelopeData: rejectData), .reject(transferID: offer.transferID))

        let chunkData = try IOSFileMessageEncoder.chunk(
            localPublicKey: localKey, transferID: offer.transferID, index: 0, data: payload
        )
        XCTAssertEqual(
            IOSFileTransferWireParser.parse(envelopeData: chunkData),
            .chunk(transferID: offer.transferID, index: 0, data: payload)
        )

        let ackData = try IOSFileMessageEncoder.ack(localPublicKey: localKey, transferID: offer.transferID, index: 0)
        XCTAssertEqual(IOSFileTransferWireParser.parse(envelopeData: ackData), .ack(transferID: offer.transferID, index: 0))

        let finishData = try IOSFileMessageEncoder.finish(
            localPublicKey: localKey, transferID: offer.transferID, sha256: offer.sha256
        )
        XCTAssertEqual(
            IOSFileTransferWireParser.parse(envelopeData: finishData),
            .finish(transferID: offer.transferID, sha256: offer.sha256)
        )

        let completeData = try IOSFileMessageEncoder.complete(
            localPublicKey: localKey, transferID: offer.transferID, sha256: offer.sha256
        )
        XCTAssertEqual(
            IOSFileTransferWireParser.parse(envelopeData: completeData),
            .complete(transferID: offer.transferID, sha256: offer.sha256)
        )

        let cancelData = try IOSFileMessageEncoder.cancel(localPublicKey: localKey, transferID: offer.transferID)
        XCTAssertEqual(IOSFileTransferWireParser.parse(envelopeData: cancelData), .cancel(transferID: offer.transferID))

        let errorData = try IOSFileMessageEncoder.error(
            localPublicKey: localKey,
            transferID: offer.transferID,
            code: .hashMismatch,
            message: "bad\nhash"
        )
        XCTAssertEqual(
            IOSFileTransferWireParser.parse(envelopeData: errorData),
            .error(transferID: offer.transferID, code: .hashMismatch, message: "badhash")
        )
    }

    func testEncoderSanitizesAndBoundsErrorMessage() throws {
        let localKey = Data(repeating: 0x5A, count: 32)
        let transferID = UUID().uuidString.lowercased()

        let controlOnly = try IOSFileMessageEncoder.error(
            localPublicKey: localKey, transferID: transferID, code: .timeout, message: "\n\r\t"
        )
        guard let parsedControl = IOSFileTransferWireParser.parse(envelopeData: controlOnly),
              case .error(_, .timeout, let message) = parsedControl else {
            return XCTFail("Expected error envelope without message")
        }
        XCTAssertNil(message)

        let longMessage = String(repeating: "x", count: 300)
        let long = try IOSFileMessageEncoder.error(
            localPublicKey: localKey, transferID: transferID, code: .ioFailure, message: longMessage
        )
        guard let parsedLong = IOSFileTransferWireParser.parse(envelopeData: long),
              case .error(_, .ioFailure, let bounded) = parsedLong else {
            return XCTFail("Expected bounded error envelope")
        }
        XCTAssertNotNil(bounded)
        XCTAssertLessThanOrEqual(bounded?.utf8.count ?? 0, IOSFileTransferRules.maxErrorMessageBytes)
    }

    func testEncoderRejectsInvalidKeyAndInvalidPayload() {
        let localKey = Data(repeating: 0x5A, count: 32)
        let invalidKey = Data(repeating: 0x5A, count: 31)
        let offer = makeOffer(data: Data("x".utf8))

        XCTAssertThrowsError(try IOSFileMessageEncoder.offer(localPublicKey: invalidKey, localPrivateKey: localKey, offer: offer)) { error in
            guard let noiseError = error as? IOSNoiseError,
                  case .invalidIdentity = noiseError else {
                return XCTFail("Expected invalidIdentity, got \(error)")
            }
        }

        let unsafeOffer = IOSIncomingFileOffer(
            transferID: offer.transferID,
            fileName: "../unsafe.txt",
            size: 1,
            chunks: 1,
            sha256: offer.sha256
        )
        XCTAssertThrowsError(try IOSFileMessageEncoder.offer(localPublicKey: localKey, localPrivateKey: localKey, offer: unsafeOffer))
    }

    // MARK: - Helpers

    private func makeOffer(data: Data, fileName: String? = nil) -> IOSIncomingFileOffer {
        let name = fileName ?? "receiver-\(UUID().uuidString.lowercased()).bin"
        let chunks = IOSFileTransferRules.chunkCount(for: UInt64(data.count)) ?? 0
        return IOSIncomingFileOffer(
            transferID: UUID().uuidString.lowercased(),
            fileName: name,
            size: UInt64(data.count),
            chunks: chunks,
            sha256: IOSFileChunker.sha256Hex(of: data)
        )
    }

    private func split(_ data: Data) -> [Data] {
        var result: [Data] = []
        var offset = 0
        while offset < data.count {
            let end = min(offset + IOSFileTransferRules.chunkBytes, data.count)
            result.append(data.subdata(in: offset..<end))
            offset = end
        }
        return result
    }
}
