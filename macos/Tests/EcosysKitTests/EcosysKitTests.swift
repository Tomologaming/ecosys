import XCTest
@testable import EcosysKit

final class FileTransferRulesTests: XCTestCase {
    func testChunkCountAndLengths() {
        XCTAssertEqual(FileTransferRules.chunkCount(for: 0), 0)
        XCTAssertEqual(FileTransferRules.chunkCount(for: 1), 1)
        XCTAssertEqual(FileTransferRules.chunkCount(for: 32_768), 1)
        XCTAssertEqual(FileTransferRules.chunkCount(for: 32_769), 2)
        XCTAssertEqual(FileTransferRules.chunkCount(for: 100 * 1024 * 1024), 3200)
        XCTAssertNil(FileTransferRules.chunkCount(for: 100 * 1024 * 1024 + 1))

        XCTAssertEqual(FileTransferRules.chunkLength(forFileSize: 32_769, index: 0), 32_768)
        XCTAssertEqual(FileTransferRules.chunkLength(forFileSize: 32_769, index: 1), 1)
        XCTAssertNil(FileTransferRules.chunkLength(forFileSize: 32_769, index: 2))
        XCTAssertNil(FileTransferRules.chunkLength(forFileSize: 0, index: 0))
        XCTAssertEqual(FileTransferRules.chunkLength(forFileSize: 100 * 1024 * 1024, index: 3199), 32_768)
    }

    func testFileNameAndIdentifierValidation() {
        XCTAssertTrue(FileTransferRules.isValidFileName("photo 1.JPG"))
        XCTAssertTrue(FileTransferRules.isValidFileName("Bericht-2027.pdf"))
        XCTAssertFalse(FileTransferRules.isValidFileName("../photo.jpg"))
        XCTAssertFalse(FileTransferRules.isValidFileName(".hidden"))
        XCTAssertFalse(FileTransferRules.isValidFileName("a/b"))
        XCTAssertFalse(FileTransferRules.isValidFileName("a\\b"))
        XCTAssertFalse(FileTransferRules.isValidFileName("a:b"))
        XCTAssertFalse(FileTransferRules.isValidFileName("a\u{0}b"))
        XCTAssertFalse(FileTransferRules.isValidFileName(""))
        XCTAssertFalse(FileTransferRules.isValidFileName(String(repeating: "x", count: 256)))

        let transferID = FileTransferRules.randomTransferID()
        XCTAssertTrue(FileTransferRules.isValidTransferID(transferID))
        XCTAssertTrue(FileTransferRules.isValidTransferID("transfer_1:A-B.c"))
        XCTAssertFalse(FileTransferRules.isValidTransferID("../x"))
        XCTAssertFalse(FileTransferRules.isValidTransferID("with space"))

        XCTAssertTrue(FileTransferRules.isValidSHA256(String(repeating: "a", count: 64)))
        XCTAssertFalse(FileTransferRules.isValidSHA256(String(repeating: "A", count: 64)))
        XCTAssertFalse(FileTransferRules.isValidSHA256("abc"))
    }

    func testSenderStateMachineSendsChunksInOrderAndConfirmsDigest() {
        let offer = IncomingFileOffer(
            transferID: "transfer-1",
            fileName: "photo.jpg",
            size: 32_769,
            chunks: 2,
            sha256: String(repeating: "c", count: 64)
        )
        var machine = FileSenderStateMachine(offer: offer)
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.accepted), .sendChunk(index: 0))
        XCTAssertEqual(machine.handle(.ack(index: 0)), .sendChunk(index: 1))
        // Duplicate ack for an earlier chunk is ignored safely.
        XCTAssertEqual(machine.handle(.ack(index: 0)), .none)
        XCTAssertEqual(machine.handle(.ack(index: 1)), .sendFinish)
        XCTAssertEqual(machine.handle(.complete(sha256: offer.sha256)), .succeeded)
        XCTAssertTrue(machine.isTerminal)
    }

    func testSenderStateMachineRetriesBoundedAndRejectsWrongDigest() {
        let offer = IncomingFileOffer(
            transferID: "transfer-2",
            fileName: "small.txt",
            size: 5,
            chunks: 1,
            sha256: String(repeating: "e", count: 64)
        )
        var machine = FileSenderStateMachine(offer: offer, maxAttempts: 3)
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.timeout), .sendOffer)
        XCTAssertEqual(machine.handle(.timeout), .sendOffer)
        XCTAssertEqual(machine.handle(.timeout), .failed(code: "timeout"))

        var mismatch = FileSenderStateMachine(offer: offer)
        _ = mismatch.handle(.start)
        _ = mismatch.handle(.accepted)
        _ = mismatch.handle(.ack(index: 0))
        XCTAssertEqual(mismatch.handle(.complete(sha256: String(repeating: "f", count: 64))), .failed(code: "hash_mismatch"))
    }

    func testSenderStateMachineHandlesEmptyFile() {
        let offer = IncomingFileOffer(
            transferID: "empty-1",
            fileName: "empty.txt",
            size: 0,
            chunks: 0,
            sha256: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        var machine = FileSenderStateMachine(offer: offer)
        XCTAssertEqual(machine.handle(.start), .sendOffer)
        XCTAssertEqual(machine.handle(.accepted), .sendFinish)
        XCTAssertEqual(machine.handle(.complete(sha256: offer.sha256)), .succeeded)
    }
}

final class WireParserTests: XCTestCase {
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

    func testParserAcceptsOfferAckFinishCompleteAndErrors() {
        let transferID = "transfer-1"
        let sha = String(repeating: "c", count: 64)
        let offer = FileTransferWireParser.parse(envelope: envelope(type: "file.offer", payload: [
            "transferId": transferID, "fileName": "photo.jpg", "size": NSNumber(value: 4),
            "chunks": NSNumber(value: 1), "sha256": sha
        ]))
        XCTAssertEqual(offer, .offer(IncomingFileOffer(transferID: transferID, fileName: "photo.jpg", size: 4, chunks: 1, sha256: sha)))

        let legacy = FileTransferWireParser.parse(envelope: envelope(type: "file.start", payload: [
            "transferId": transferID, "fileName": "photo.jpg", "size": NSNumber(value: 0),
            "chunks": NSNumber(value: 0), "sha256": sha
        ]))
        XCTAssertNotNil(legacy)

        XCTAssertEqual(
            FileTransferWireParser.parse(envelope: envelope(type: "file.ack", payload: [
                "transferId": transferID, "index": NSNumber(value: 2)
            ])),
            .ack(transferID: transferID, index: 2)
        )
        XCTAssertEqual(
            FileTransferWireParser.parse(envelope: envelope(type: "file.complete", payload: [
                "transferId": transferID, "sha256": sha
            ])),
            .complete(transferID: transferID, sha256: sha)
        )
        XCTAssertEqual(
            FileTransferWireParser.parse(envelope: envelope(type: "file.error", payload: [
                "transferId": transferID, "code": "hash_mismatch"
            ])),
            .error(transferID: transferID, code: .hashMismatch, message: nil)
        )
    }

    func testParserRejectsUnsafeOffersAndChunks() {
        let transferID = "transfer-1"
        let sha = String(repeating: "a", count: 64)
        let base: [String: Any] = [
            "transferId": transferID, "fileName": "photo.jpg", "size": NSNumber(value: 4),
            "chunks": NSNumber(value: 1), "sha256": sha
        ]
        var unsafeName = base
        unsafeName["fileName"] = "../photo.jpg"
        XCTAssertNil(FileTransferWireParser.parse(envelope: envelope(type: "file.offer", payload: unsafeName)))

        var wrongChunks = base
        wrongChunks["size"] = NSNumber(value: 32_769)
        XCTAssertNil(FileTransferWireParser.parse(envelope: envelope(type: "file.offer", payload: wrongChunks)))

        XCTAssertNil(FileTransferWireParser.parse(envelope: envelope(type: "file.chunk", payload: [
            "transferId": transferID, "index": NSNumber(value: 0), "data": "not base64!"
        ])))
        let oversizedChunk = Data(repeating: 1, count: FileTransferRules.chunkBytes + 1).base64EncodedString()
        XCTAssertNil(FileTransferWireParser.parse(envelope: envelope(type: "file.chunk", payload: [
            "transferId": transferID, "index": NSNumber(value: 0), "data": oversizedChunk
        ])))
        XCTAssertNil(FileTransferWireParser.parse(envelope: [
            "protocol": "ecosys/2", "type": "file.accept", "messageId": "m1",
            "sender": "noise-abc", "timestamp": 1, "payload": ["transferId": transferID]
        ]))
    }
}

final class FileSafetyTests: XCTestCase {
    func testNonCollidingDestinationStaysInsideReceiveFolder() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ecosys-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let first = try XCTUnwrap(FileSafety.nonCollidingURL(in: directory, preferredName: "photo.jpg"))
        XCTAssertEqual(first.lastPathComponent, "photo.jpg")
        XCTAssertTrue(FileSafety.isContained(first, in: directory))
        FileManager.default.createFile(atPath: first.path, contents: Data("a".utf8))

        let second = try XCTUnwrap(FileSafety.nonCollidingURL(in: directory, preferredName: "photo.jpg"))
        XCTAssertEqual(second.lastPathComponent, "photo (1).jpg")
        XCTAssertTrue(FileSafety.isContained(second, in: directory))

        XCTAssertNil(FileSafety.nonCollidingURL(in: directory, preferredName: "../escape.txt"))
        XCTAssertNil(FileSafety.nonCollidingURL(in: directory, preferredName: "sub/dir.txt"))
        XCTAssertNil(FileSafety.nonCollidingURL(in: directory, preferredName: ".hidden"))
    }

    func testChunkerComputesDigestAndReadsOrderedChunks() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ecosys-chunk-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let content = Data((0..<(FileTransferRules.chunkBytes + 7)).map { UInt8($0 % 251) })
        try content.write(to: url)

        let digest = try FileChunker.sha256Hex(ofFileAt: url)
        XCTAssertEqual(digest.size, UInt64(content.count))
        XCTAssertEqual(digest.sha256, FileChunker.sha256Hex(of: content))

        let source = try FileChunkSource(url: url)
        XCTAssertEqual(source.chunks, 2)
        XCTAssertEqual(try source.readChunk(at: 0), content.prefix(FileTransferRules.chunkBytes))
        XCTAssertEqual(try source.readChunk(at: 1), content.suffix(7))
        source.close()
    }
}

final class LANFramingTests: XCTestCase {
    func testStreamCodecFramesAndReassemblesAcrossChunks() throws {
        let messageA = Data("hello noise".utf8)
        let messageB = Data(repeating: 7, count: 200)
        var stream = Data()
        stream.append(try LANStreamCodec.encode(messageA))
        stream.append(try LANStreamCodec.encode(messageB))

        var reassembler = LANStreamCodec.Reassembler()
        var received: [Data] = []
        // Feed byte by byte to exercise partial headers and bodies.
        for byte in stream {
            received.append(contentsOf: try reassembler.feed(Data([byte])))
        }
        XCTAssertEqual(received, [messageA, messageB])
        XCTAssertEqual(reassembler.bufferedBytes, 0)

        var broken = LANStreamCodec.Reassembler()
        XCTAssertThrowsError(try broken.feed(Data([0, 0])))
        XCTAssertThrowsError(try LANStreamCodec.encode(Data()))
        XCTAssertThrowsError(try LANStreamCodec.encode(Data(repeating: 1, count: 65_536)))
    }

    func testInfoResponseParserRequiresCompleteValidDocument() {
        let body = LANDeviceInfo.infoBody(port: 53318, name: "Momo Mac", platform: "macos")
        let response = LANDeviceInfo.infoResponse(port: 53318, name: "Momo Mac", platform: "macos")
        XCTAssertNotNil(body)

        let device = LANDeviceInfo.parseInfoResponse(response, host: "192.168.1.20")
        XCTAssertEqual(device?.name, "Momo Mac")
        XCTAssertEqual(device?.platform, "macos")
        XCTAssertEqual(device?.host, "192.168.1.20")
        XCTAssertEqual(device?.port, 53318)
        XCTAssertEqual(device?.id, "lan:192.168.1.20:53318")

        // Incomplete body must not yield a device yet.
        XCTAssertNil(LANDeviceInfo.parseInfoResponse(Data(response.prefix(20)), host: "192.168.1.20"))

        var wrongService = Data("HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\n{}".utf8)
        XCTAssertNil(LANDeviceInfo.parseInfoResponse(wrongService, host: "192.168.1.20"))
        wrongService = Data("HTTP/1.0 404 Not Found\r\n\r\n".utf8)
        XCTAssertNil(LANDeviceInfo.parseInfoResponse(wrongService, host: "192.168.1.20"))

        let sanitized = LANDeviceInfo.sanitizedDeviceName("  Mono\u{0} Mac  ")
        XCTAssertEqual(sanitized, "Mono Mac")
        XCTAssertEqual(LANDeviceInfo.sanitizedDeviceName("   "), "Ecosys-Gerät")
        XCTAssertLessThanOrEqual(LANDeviceInfo.sanitizedDeviceName(String(repeating: "x", count: 200)).utf8.count, 64)
    }
}

final class LocalizationTests: XCTestCase {
    func testGermanAndEnglishTablesMatch() {
        // Both tables are private; exercise the public API for a sample of
        // keys in both languages and make sure no key is returned unchanged.
        let original = L10n.shared.language
        defer { L10n.shared.language = original }
        let keys = ["receive.accept", "files.send", "pairing.confirm", "error.hash_mismatch", "device.authenticated"]
        for language in [AppLanguage.de, AppLanguage.en] {
            L10n.shared.language = language
            for key in keys {
                let value = L10n.shared.t(key)
                XCTAssertNotEqual(value, key, "missing translation for \(key) in \(language.rawValue)")
                XCTAssertFalse(value.isEmpty)
            }
            let formatted = L10n.shared.f("files.send", "Test")
            XCTAssertTrue(formatted.contains("Test"))
            XCTAssertFalse(formatted.contains("{1}"))
        }
        L10n.shared.language = original
    }
}

private final class InMemoryNoiseBackend: NoiseKeychainBackend {
    private var records: [String: [String: Data]] = [:]

    func read(service: String, account: String) throws -> Data? {
        records[service]?[account]
    }

    func add(service: String, account: String, data: Data) throws -> Bool {
        if records[service]?[account] != nil {
            return false
        }
        records[service, default: [:]][account] = data
        return true
    }

    func readAll(service: String) throws -> [Data] {
        guard let serviceRecords = records[service] else { return [] }
        return Array(serviceRecords.values)
    }
}

final class NoiseCoreFFITests: XCTestCase {
    func testIdentityPersistsInBackend() throws {
        let store = NoiseIdentityStore(backend: InMemoryNoiseBackend())
        let first = try store.loadOrCreateIdentity()
        let second = try store.loadOrCreateIdentity()
        XCTAssertEqual(first.publicKey.count, 32)
        XCTAssertEqual(first.publicKey, second.publicKey)
        let deviceID = try NoiseMessageEncoder.deviceID(fromStaticKey: first.publicKey)
        XCTAssertTrue(deviceID.hasPrefix("noise-"))
        XCTAssertEqual(deviceID.count, 70)
    }

    func testNoiseXXPairingEncryptedFramesAndFileEnvelopeValidation() throws {
        let initiatorStore = NoiseIdentityStore(backend: InMemoryNoiseBackend())
        let responderStore = NoiseIdentityStore(backend: InMemoryNoiseBackend())
        let initiatorIdentity = try initiatorStore.loadOrCreateIdentity()
        let responderIdentity = try responderStore.loadOrCreateIdentity()

        let initiator = try NoiseHandshake(role: .initiator, identityStore: initiatorStore)
        let responder = try NoiseHandshake(role: .responder, identityStore: responderStore)

        let message1 = try initiator.write()
        XCTAssertTrue(try responder.read(message1).isEmpty)
        let message2 = try responder.write()
        XCTAssertTrue(try initiator.read(message2).isEmpty)
        let message3 = try initiator.write()
        XCTAssertTrue(try responder.read(message3).isEmpty)
        XCTAssertTrue(initiator.isFinished)
        XCTAssertTrue(responder.isFinished)

        let initiatorPending = try initiator.finish()
        let responderPending = try responder.finish()
        XCTAssertEqual(initiatorPending.pairingCode, responderPending.pairingCode)
        XCTAssertEqual(initiatorPending.pairingCode.count, 9)
        XCTAssertEqual(initiatorPending.remoteStaticKey, responderIdentity.publicKey)
        XCTAssertEqual(responderPending.remoteStaticKey, initiatorIdentity.publicKey)

        let initiatorConfirmation = try initiatorPending.sendConfirmation(localUserConfirmed: true)
        let responderConfirmation = try responderPending.sendConfirmation(localUserConfirmed: true)
        try initiatorPending.receiveConfirmation(responderConfirmation)
        try responderPending.receiveConfirmation(initiatorConfirmation)

        let initiatorSession = try initiatorPending.authorize(using: initiatorStore)
        let responderSession = try responderPending.authorize(using: responderStore)
        defer {
            initiatorSession.close()
            responderSession.close()
        }
        XCTAssertTrue(try initiatorStore.isTrusted(responderIdentity.publicKey))
        XCTAssertTrue(try responderStore.isTrusted(initiatorIdentity.publicKey))

        // Outbound file.offer is encoded by Rust, encrypted, decrypted and
        // validated (sender binding + replay guard) by the peer.
        let content = Data("hello encrypted file".utf8)
        let offer = IncomingFileOffer(
            transferID: "transfer-1",
            fileName: "hello.txt",
            size: UInt64(content.count),
            chunks: 1,
            sha256: FileChunker.sha256Hex(of: content)
        )
        let envelope = try NoiseMessageEncoder.offer(localPublicKey: initiatorIdentity.publicKey, offer: offer)
        let frame = try initiatorSession.encryptFrame(envelope)
        let decrypted = try responderSession.decryptFrame(frame)
        XCTAssertEqual(decrypted, envelope)
        XCTAssertNoThrow(try responderSession.validateMessage(decrypted))
        let wire = FileTransferWireParser.parse(envelopeData: decrypted)
        XCTAssertEqual(wire, .offer(offer))
        // Replaying the same message ID is rejected by the Rust replay guard.
        XCTAssertThrowsError(try responderSession.validateMessage(decrypted))
    }

    func testTamperedConfirmationFailsClosed() throws {
        let initiatorStore = NoiseIdentityStore(backend: InMemoryNoiseBackend())
        let responderStore = NoiseIdentityStore(backend: InMemoryNoiseBackend())
        let initiator = try NoiseHandshake(role: .initiator, identityStore: initiatorStore)
        let responder = try NoiseHandshake(role: .responder, identityStore: responderStore)

        let message1 = try initiator.write()
        _ = try responder.read(message1)
        let message2 = try responder.write()
        _ = try initiator.read(message2)
        let message3 = try initiator.write()
        _ = try responder.read(message3)

        let initiatorPending = try initiator.finish()
        let responderPending = try responder.finish()
        var confirmation = try initiatorPending.sendConfirmation(localUserConfirmed: true)
        confirmation[confirmation.count / 2] ^= 0x01
        XCTAssertThrowsError(try responderPending.receiveConfirmation(confirmation))
        XCTAssertThrowsError(try responderPending.authorize(using: responderStore))
    }
}
