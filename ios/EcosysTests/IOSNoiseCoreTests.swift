import XCTest
import CryptoKit

final class IOSNoiseCoreTests: XCTestCase {
    func testIdentityStorePersistsAcrossLoads() throws {
        let store = IOSNoiseIdentityStore(backend: InMemoryIOSNoiseKeychain())
        let first = try store.loadOrCreateIdentity()
        let second = try store.loadOrCreateIdentity()

        XCTAssertEqual(first.publicKey.count, 32)
        XCTAssertEqual(first.publicKey, second.publicKey)
    }

    func testMissingIdentityWithExistingTrustPinsFailsClosed() throws {
        let backend = InMemoryIOSNoiseKeychain()
        _ = try backend.add(
            service: "com.tomologaming.ecosys.noise.trust.v1",
            account: "existing-peer",
            data: Data(repeating: 0x42, count: 32)
        )
        let store = IOSNoiseIdentityStore(backend: backend)

        XCTAssertThrowsError(try store.loadOrCreateIdentity()) { error in
            guard let noiseError = error as? IOSNoiseError,
                  case .invalidIdentity = noiseError else {
                return XCTFail("Expected missing identity to fail closed, got: \(error)")
            }
        }
    }

    func testPairingAttemptLimiterAllowsFiveAttemptsThenBlocksUntilWindowExpires() {
        let limiter = IOSPairingAttemptLimiter()
        let start: TimeInterval = 1_000

        for offset in 0..<5 {
            XCTAssertTrue(limiter.tryAcquire(peerID: "test-peer", now: start + Double(offset)))
        }
        XCTAssertFalse(limiter.tryAcquire(peerID: "test-peer", now: start + 5))
        XCTAssertTrue(limiter.tryAcquire(peerID: "test-peer", now: start + 601))
    }

    func testPairingAttemptLimiterCountsTransportStepsOfOneConnectionOnce() {
        let limiter = IOSPairingAttemptLimiter()
        let start: TimeInterval = 1_000

        // GATT subscribe and L2CAP open of the same connection count once.
        XCTAssertTrue(limiter.tryAcquireTransportStep(peerID: "test-peer", dedupeWindow: 30, now: start))
        XCTAssertTrue(limiter.tryAcquireTransportStep(peerID: "test-peer", dedupeWindow: 30, now: start + 2))
        // Four more connections are allowed; the sixth attempt is blocked.
        for index in 1...4 {
            XCTAssertTrue(limiter.tryAcquireTransportStep(
                peerID: "test-peer",
                dedupeWindow: 30,
                now: start + Double(index) * 60
            ))
        }
        XCTAssertFalse(limiter.tryAcquireTransportStep(peerID: "test-peer", dedupeWindow: 30, now: start + 300))
        XCTAssertTrue(limiter.tryAcquireTransportStep(peerID: "test-peer", dedupeWindow: 30, now: start + 601))
    }

    func testNoiseXXPairingAndEncryptedFrameRoundTrip() throws {
        var initiatorIdentity = try generateIdentity()
        var responderIdentity = try generateIdentity()
        defer {
            wipe(&initiatorIdentity.privateKey)
            wipe(&responderIdentity.privateKey)
        }

        let initiator = try IOSNoiseHandshake(
            role: .initiator,
            privateKey: initiatorIdentity.privateKey
        )
        let responder = try IOSNoiseHandshake(
            role: .responder,
            privateKey: responderIdentity.privateKey
        )

        let message1 = try initiator.write()
        XCTAssertTrue(try responder.read(message1).isEmpty)

        let responderPayload = Data("responder hello".utf8)
        let message2 = try responder.write(responderPayload)
        XCTAssertEqual(try initiator.read(message2), responderPayload)

        let initiatorPayload = Data("initiator hello".utf8)
        let message3 = try initiator.write(initiatorPayload)
        XCTAssertEqual(try responder.read(message3), initiatorPayload)
        XCTAssertTrue(initiator.isFinished)
        XCTAssertTrue(responder.isFinished)

        let initiatorPending = try initiator.finish()
        let responderPending = try responder.finish()
        XCTAssertEqual(initiatorPending.pairingCode, responderPending.pairingCode)

        let initiatorConfirmation = try initiatorPending.sendConfirmation(localUserConfirmed: true)
        let responderConfirmation = try responderPending.sendConfirmation(localUserConfirmed: true)
        try initiatorPending.receiveConfirmation(responderConfirmation)
        try responderPending.receiveConfirmation(initiatorConfirmation)

        let keychain = IOSNoiseIdentityStore(backend: InMemoryIOSNoiseKeychain())
        let initiatorSession = try initiatorPending.authorize(using: keychain)
        let responderSession = try responderPending.authorize(using: keychain)
        let storedPins = try keychain.trustedStaticKeys()
        XCTAssertTrue(storedPins.contains(Data(initiatorIdentity.publicKey)))
        XCTAssertTrue(storedPins.contains(Data(responderIdentity.publicKey)))

        let plaintext = Data("Ecosys encrypted iPad test".utf8)
        let ciphertext = try initiatorSession.encryptFrame(plaintext)
        XCTAssertNotEqual(ciphertext, plaintext)
        XCTAssertEqual(try responderSession.decryptFrame(ciphertext), plaintext)

        initiatorSession.close()
        responderSession.close()
    }

    func testBleFrameFragmentationRoundTripsAndRejectsMalformedPackets() throws {
        let frame = Data((0..<600).map { UInt8($0 % 251) })
        let writer = try IOSBleFrameWriter(frame: frame)
        var packets: [Data] = []
        while let packet = try writer.nextPacket(maxPacket: 40) {
            XCTAssertLessThanOrEqual(packet.count, 40)
            packets.append(packet)
        }
        XCTAssertGreaterThan(packets.count, 1)

        let reassembler = try IOSBleFrameReassembler()
        for packet in packets.dropLast() {
            XCTAssertNil(try reassembler.push(packet))
        }
        XCTAssertEqual(try reassembler.push(packets[packets.count - 1]), frame)

        let shortFrame = Data("kurz".utf8)
        let singleWriter = try IOSBleFrameWriter(frame: shortFrame)
        var singlePackets: [Data] = []
        while let packet = try singleWriter.nextPacket(maxPacket: 64) {
            singlePackets.append(packet)
        }
        XCTAssertEqual(singlePackets.count, 1)
        let singleReassembler = try IOSBleFrameReassembler()
        XCTAssertEqual(try singleReassembler.push(singlePackets[0]), shortFrame)

        let broken = try IOSBleFrameReassembler()
        XCTAssertThrowsError(try broken.push(packets[1]))
        // A malformed packet clears the state; the next first packet starts cleanly.
        XCTAssertNil(try broken.push(packets[0]))
        for packet in packets.dropFirst().dropLast() {
            XCTAssertNil(try broken.push(packet))
        }
        XCTAssertEqual(try broken.push(packets[packets.count - 1]), frame)
    }

    func testFileEncodersAndReceiverFFI() throws {
        var identity = try generateIdentity()
        defer { wipe(&identity.privateKey) }
        let key = Data(identity.publicKey)
        let content = Data((0..<40_000).map { UInt8(($0 * 7) % 251) })
        let chunks: UInt32 = 2
        let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        let timestamp: Int64 = 1_700_000_000_000

        let offer = try IOSNoiseMessageEncoder.fileOffer(
            localPublicKey: key, localPrivateKey: Data(identity.privateKey), messageID: "m-offer", timestampMs: timestamp,
            transferID: "t-1", fileName: "photo.jpg", size: UInt64(content.count), chunks: chunks, sha256: digest
        )
        let offerJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: offer) as? [String: Any])
        XCTAssertEqual(offerJSON["type"] as? String, "file.offer")
        let offerPayload = try XCTUnwrap(offerJSON["payload"] as? [String: Any])
        XCTAssertEqual(offerPayload["transferId"] as? String, "t-1")
        XCTAssertEqual(offerPayload["fileName"] as? String, "photo.jpg")
        XCTAssertEqual((offerPayload["chunks"] as? NSNumber)?.uint32Value, chunks)
        XCTAssertEqual(offerPayload["sha256"] as? String, digest)
        let signer = try XCTUnwrap(offerPayload["signer"] as? String)
        let signature = try XCTUnwrap(offerPayload["signature"] as? String)
        XCTAssertTrue(IOSClientIntegrity.isLowercaseHex(signer, bytes: 32))
        XCTAssertTrue(IOSClientIntegrity.isLowercaseHex(signature, bytes: 64))
        XCTAssertTrue(IOSClientIntegrity.verifyFileSignature(
            signer: signer, transferID: "t-1", fileName: "photo.jpg",
            size: UInt64(content.count), chunks: chunks, sha256: digest, signature: signature
        ))
        XCTAssertFalse(IOSClientIntegrity.verifyFileSignature(
            signer: signer, transferID: "t-2", fileName: "photo.jpg",
            size: UInt64(content.count), chunks: chunks, sha256: digest, signature: signature
        ))
        XCTAssertNotEqual(signer, IOSClientIntegrity.signingPublicKey(noisePrivateKey: Data(identity.privateKey)) ?? "")

        let accept = try IOSNoiseMessageEncoder.fileAccept(
            localPublicKey: key, messageID: "m-accept", timestampMs: timestamp, transferID: "t-1"
        )
        XCTAssertEqual((try JSONSerialization.jsonObject(with: accept) as? [String: Any])?["type"] as? String, "file.accept")
        let reject = try IOSNoiseMessageEncoder.fileReject(
            localPublicKey: key, messageID: "m-reject", timestampMs: timestamp, transferID: "t-1"
        )
        XCTAssertEqual((try JSONSerialization.jsonObject(with: reject) as? [String: Any])?["type"] as? String, "file.reject")

        let first = Data(content.prefix(32 * 1024))
        let chunk = try IOSNoiseMessageEncoder.fileChunk(
            localPublicKey: key, messageID: "m-chunk", timestampMs: timestamp,
            transferID: "t-1", index: 0, data: first
        )
        let chunkPayload = try XCTUnwrap(
            (try JSONSerialization.jsonObject(with: chunk) as? [String: Any])?["payload"] as? [String: Any]
        )
        XCTAssertEqual(chunkPayload["data"] as? String, first.base64EncodedString())

        let complete = try IOSNoiseMessageEncoder.fileComplete(
            localPublicKey: key, messageID: "m-complete", timestampMs: timestamp,
            transferID: "t-1", sha256: digest
        )
        let completePayload = try XCTUnwrap(
            (try JSONSerialization.jsonObject(with: complete) as? [String: Any])?["payload"] as? [String: Any]
        )
        XCTAssertEqual(completePayload["sha256"] as? String, digest)

        let transfer = Array("t-1".utf8)
        let name = Array("photo.jpg".utf8)
        let digestBytes = Array(digest.utf8)
        let receiver = transfer.withUnsafeBufferPointer { transferBuffer in
            name.withUnsafeBufferPointer { nameBuffer in
                digestBytes.withUnsafeBufferPointer { digestBuffer in
                    ecosys_ios_file_receiver_new(
                        transferBuffer.baseAddress, transferBuffer.count,
                        nameBuffer.baseAddress, nameBuffer.count,
                        UInt64(content.count), chunks,
                        digestBuffer.baseAddress, digestBuffer.count
                    )
                }
            }
        }
        let handle = try XCTUnwrap(receiver)
        defer { ecosys_ios_file_receiver_free(handle) }
        XCTAssertEqual(ecosys_ios_file_receiver_accept(handle), 0)
        let second = Data(content.dropFirst(32 * 1024))
        let firstResult = first.withUnsafeBytes { raw in
            ecosys_ios_file_receiver_accept_chunk(
                handle, 0, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count
            )
        }
        XCTAssertEqual(firstResult, 0)
        let secondResult = second.withUnsafeBytes { raw in
            ecosys_ios_file_receiver_accept_chunk(
                handle, 1, raw.baseAddress?.assumingMemoryBound(to: UInt8.self), raw.count
            )
        }
        XCTAssertEqual(secondResult, 0)
        XCTAssertEqual(ecosys_ios_file_receiver_finish(handle), 0)
    }

    private func generateIdentity() throws -> (publicKey: [UInt8], privateKey: [UInt8]) {
        var publicKey = [UInt8](repeating: 0, count: 32)
        var privateKey = [UInt8](repeating: 0, count: 32)
        let result = publicKey.withUnsafeMutableBufferPointer { publicBuffer in
            privateKey.withUnsafeMutableBufferPointer { privateBuffer in
                ecosys_ios_identity_generate(publicBuffer.baseAddress, privateBuffer.baseAddress)
            }
        }
        guard result == 0 else {
            throw IOSNoiseError.coreFailure(result)
        }
        return (publicKey, privateKey)
    }

    private func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBufferPointer { buffer in
            for index in buffer.indices {
                buffer[index] = 0
            }
        }
    }
}


private final class InMemoryIOSNoiseKeychain: IOSNoiseKeychainBackend {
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
        guard let serviceRecords = records[service] else {
            return []
        }
        return Array(serviceRecords.values)
    }
}
