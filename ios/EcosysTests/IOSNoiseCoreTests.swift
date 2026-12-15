import XCTest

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
