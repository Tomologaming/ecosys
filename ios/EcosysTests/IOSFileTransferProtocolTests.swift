import XCTest

final class IOSFileTransferProtocolTests: XCTestCase {
    // MARK: - Chunking rules

    func testChunkCountAndLengths() {
        XCTAssertEqual(IOSFileTransferRules.chunkCount(for: 0), 0)
        XCTAssertEqual(IOSFileTransferRules.chunkCount(for: 1), 1)
        XCTAssertEqual(IOSFileTransferRules.chunkCount(for: 32_768), 1)
        XCTAssertEqual(IOSFileTransferRules.chunkCount(for: 32_769), 2)
        XCTAssertEqual(IOSFileTransferRules.chunkCount(for: 100 * 1024 * 1024), 3200)
        XCTAssertNil(IOSFileTransferRules.chunkCount(for: 100 * 1024 * 1024 + 1))

        XCTAssertEqual(IOSFileTransferRules.chunkLength(forFileSize: 32_769, index: 0), 32_768)
        XCTAssertEqual(IOSFileTransferRules.chunkLength(forFileSize: 32_769, index: 1), 1)
        XCTAssertNil(IOSFileTransferRules.chunkLength(forFileSize: 32_769, index: 2))
        XCTAssertNil(IOSFileTransferRules.chunkLength(forFileSize: 0, index: 0))
        XCTAssertEqual(IOSFileTransferRules.chunkLength(forFileSize: 100 * 1024 * 1024, index: 3199), 32_768)
    }

    func testFileNamesIdentifiersDigestsAndRandomIDs() {
        XCTAssertTrue(IOSFileTransferRules.isValidFileName("photo 1.JPG"))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName("../photo.jpg"))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName(".hidden"))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName("a/b"))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName("a\\b"))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName("a:b"))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName("a\u{0}b"))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName(""))
        XCTAssertFalse(IOSFileTransferRules.isValidFileName(String(repeating: "x", count: 256)))

        let transferID = IOSFileTransferRules.randomTransferID()
        XCTAssertTrue(IOSFileTransferRules.isValidTransferID(transferID))
        XCTAssertTrue(IOSFileTransferRules.isValidTransferID("transfer_1:A-B.c"))
        XCTAssertFalse(IOSFileTransferRules.isValidTransferID("../x"))
        XCTAssertFalse(IOSFileTransferRules.isValidTransferID("with space"))
        XCTAssertFalse(IOSFileTransferRules.isValidTransferID(""))

        let messageID = IOSFileTransferRules.randomMessageID()
        XCTAssertTrue(IOSFileTransferRules.isValidIdentifier(messageID))
        XCTAssertEqual(messageID.count, 32)

        XCTAssertTrue(IOSFileTransferRules.isValidSHA256(String(repeating: "a", count: 64)))
        XCTAssertFalse(IOSFileTransferRules.isValidSHA256(String(repeating: "A", count: 64)))
        XCTAssertFalse(IOSFileTransferRules.isValidSHA256("abc"))
    }

    // MARK: - Wire parser

    func testParserAcceptsAllFileMessages() {
        let transferID = "transfer-1"
        let sha = String(repeating: "c", count: 64)
        let chunkData = Data([1, 2, 3, 4]).base64EncodedString()

        let offer = parse(envelope(type: "file.offer", payload: [
            "transferId": transferID, "fileName": "photo.jpg", "size": NSNumber(value: 4),
            "chunks": NSNumber(value: 1), "sha256": sha
        ]))
        XCTAssertEqual(offer, .offer(IOSIncomingFileOffer(transferID: transferID, fileName: "photo.jpg", size: 4, chunks: 1, sha256: sha)))

        let legacyOffer = parse(envelope(type: "file.start", payload: [
            "transferId": transferID, "fileName": "photo.jpg", "size": 0,
            "chunks": 0, "sha256": String(repeating: "e", count: 64)
        ]))
        XCTAssertNotNil(legacyOffer)

        XCTAssertEqual(parse(envelope(type: "file.accept", payload: ["transferId": transferID])), .accept(transferID: transferID, offset: 0))
        XCTAssertEqual(
            parse(envelope(type: "file.accept", payload: ["transferId": transferID, "offset": NSNumber(value: 3)])),
            .accept(transferID: transferID, offset: 3)
        )
        XCTAssertNil(parse(envelope(type: "file.accept", payload: ["transferId": transferID, "offset": NSNumber(value: -1)])))
        XCTAssertNil(parse(envelope(type: "file.accept", payload: ["transferId": transferID, "offset": "1"])))
        XCTAssertNil(parse(envelope(type: "file.accept", payload: ["transferId": transferID, "offset": NSNumber(value: 99999)])))
        XCTAssertEqual(parse(envelope(type: "file.reject", payload: ["transferId": transferID])), .reject(transferID: transferID))
        XCTAssertEqual(parse(envelope(type: "file.cancel", payload: ["transferId": transferID])), .cancel(transferID: transferID))
        XCTAssertEqual(
            parse(envelope(type: "file.chunk", payload: [
                "transferId": transferID, "index": NSNumber(value: 0), "data": chunkData
            ])),
            .chunk(transferID: transferID, index: 0, data: Data([1, 2, 3, 4]))
        )
        XCTAssertEqual(
            parse(envelope(type: "file.ack", payload: ["transferId": transferID, "index": NSNumber(value: 2)])),
            .ack(transferID: transferID, index: 2)
        )
        XCTAssertEqual(
            parse(envelope(type: "file.finish", payload: ["transferId": transferID, "sha256": sha])),
            .finish(transferID: transferID, sha256: sha)
        )
        XCTAssertEqual(
            parse(envelope(type: "file.complete", payload: ["transferId": transferID, "sha256": sha])),
            .complete(transferID: transferID, sha256: sha)
        )
        XCTAssertEqual(
            parse(envelope(type: "file.error", payload: [
                "transferId": transferID, "code": "hash_mismatch", "message": "Digest mismatch"
            ])),
            .error(transferID: transferID, code: .hashMismatch, message: "Digest mismatch")
        )
        XCTAssertEqual(parse(envelope(type: "file.error", payload: ["transferId": transferID, "code": "timeout"])),
                       .error(transferID: transferID, code: .timeout, message: nil))
    }

    func testParserRejectsMalformedOrUnsafeMessages() {
        let transferID = "transfer-1"
        let validOfferPayload: [String: Any] = [
            "transferId": transferID, "fileName": "photo.jpg", "size": NSNumber(value: 4),
            "chunks": NSNumber(value: 1), "sha256": String(repeating: "a", count: 64)
        ]

        // Wrong protocol / sender / timestamp.
        XCTAssertNil(IOSFileTransferWireParser.parse(envelope: [
            "protocol": "ecosys/2", "type": "file.accept", "messageId": "m1",
            "sender": "noise-abc", "timestamp": 1, "payload": ["transferId": transferID]
        ]))
        XCTAssertNil(IOSFileTransferWireParser.parse(envelope: [
            "protocol": "ecosys/1", "type": "file.accept", "messageId": "m1",
            "sender": "device_1", "timestamp": 1, "payload": ["transferId": transferID]
        ]))
        XCTAssertNil(IOSFileTransferWireParser.parse(envelope: [
            "protocol": "ecosys/1", "type": "file.accept", "messageId": "m1",
            "sender": "noise-abc", "timestamp": -1, "payload": ["transferId": transferID]
        ]))
        XCTAssertNil(IOSFileTransferWireParser.parse(envelope: [
            "protocol": "ecosys/1", "type": "file.accept", "messageId": "bad id",
            "sender": "noise-abc", "timestamp": 1, "payload": ["transferId": transferID]
        ]))

        // Unsafe offer fields.
        var unsafeName = validOfferPayload
        unsafeName["fileName"] = "../photo.jpg"
        XCTAssertNil(parse(envelope(type: "file.offer", payload: unsafeName)))

        var wrongChunks = validOfferPayload
        wrongChunks["size"] = NSNumber(value: 32_769)
        wrongChunks["chunks"] = NSNumber(value: 1)
        XCTAssertNil(parse(envelope(type: "file.offer", payload: wrongChunks)))

        var uppercaseDigest = validOfferPayload
        uppercaseDigest["sha256"] = String(repeating: "A", count: 64)
        XCTAssertNil(parse(envelope(type: "file.offer", payload: uppercaseDigest)))

        var invalidId = validOfferPayload
        invalidId["transferId"] = "../bad"
        XCTAssertNil(parse(envelope(type: "file.offer", payload: invalidId)))

        // Invalid chunk payloads.
        XCTAssertNil(parse(envelope(type: "file.chunk", payload: [
            "transferId": transferID, "index": NSNumber(value: 0), "data": "not base64!"
        ])))
        XCTAssertNil(parse(envelope(type: "file.chunk", payload: [
            "transferId": transferID, "index": NSNumber(value: 0), "data": ""
        ])))
        let oversizedChunk = Data(repeating: 1, count: IOSFileTransferRules.chunkBytes + 1).base64EncodedString()
        XCTAssertNil(parse(envelope(type: "file.chunk", payload: [
            "transferId": transferID, "index": NSNumber(value: 0), "data": oversizedChunk
        ])))
        XCTAssertNil(parse(envelope(type: "file.chunk", payload: [
            "transferId": transferID, "index": NSNumber(value: 3200), "data": Data([1]).base64EncodedString()
        ])))

        // Invalid ack index and error message.
        XCTAssertNil(parse(envelope(type: "file.ack", payload: [
            "transferId": transferID, "index": NSNumber(value: -1)
        ])))
        XCTAssertNil(parse(envelope(type: "file.error", payload: [
            "transferId": transferID, "code": "unknown_code"
        ])))
        XCTAssertNil(parse(envelope(type: "file.error", payload: [
            "transferId": transferID, "code": "timeout", "message": "bad\u{0}message"
        ])))
        XCTAssertNil(parse(envelope(type: "file.finish", payload: [
            "transferId": transferID, "sha256": "short"
        ])))
    }

    // MARK: - Authorization gate

    func testAuthorizationGateRequiresAllSessionPreconditions() {
        XCTAssertTrue(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: true, isNoiseAuthenticated: true,
            areApplicationFramesReady: true, hasAuthenticatedSession: true
        ))
        XCTAssertFalse(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: false, isNoiseAuthenticated: true,
            areApplicationFramesReady: true, hasAuthenticatedSession: true
        ))
        XCTAssertFalse(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: true, isNoiseAuthenticated: false,
            areApplicationFramesReady: true, hasAuthenticatedSession: true
        ))
        XCTAssertFalse(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: true, isNoiseAuthenticated: true,
            areApplicationFramesReady: false, hasAuthenticatedSession: true
        ))
        XCTAssertFalse(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: true, isNoiseAuthenticated: true,
            areApplicationFramesReady: true, hasAuthenticatedSession: false
        ))
    }

    func testAuthorizationGateBindsTransferID() {
        XCTAssertTrue(IOSFileTransferAuthorization.isActiveTransfer(activeTransferID: "t1", messageTransferID: "t1"))
        XCTAssertFalse(IOSFileTransferAuthorization.isActiveTransfer(activeTransferID: "t1", messageTransferID: "t2"))
        XCTAssertFalse(IOSFileTransferAuthorization.isActiveTransfer(activeTransferID: nil, messageTransferID: "t1"))
        XCTAssertFalse(IOSFileTransferAuthorization.isActiveTransfer(activeTransferID: "", messageTransferID: ""))
    }

    private func envelope(type: String, payload: [String: Any]) -> [String: Any] {
        [
            "protocol": "ecosys/1",
            "type": type,
            "messageId": "m-1",
            "sender": "noise-" + String(repeating: "a", count: 64),
            "timestamp": NSNumber(value: 1_770_000_000_000),
            "payload": payload
        ]
    }

    private func parse(_ envelope: [String: Any]) -> IOSFileTransferWire? {
        IOSFileTransferWireParser.parse(envelope: envelope)
    }
}
