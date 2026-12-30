import XCTest

final class TransferSecurityBoundaryTests: XCTestCase {
    func testSASCodeIsDerivedFromHandshakeAndMatchingOnBothSides() throws {
        let pair = try makePendingPair()
        XCTAssertEqual(pair.initiator.pairingCode, pair.responder.pairingCode)
        XCTAssertEqual(pair.initiator.pairingCode.count, 9)
        for scalar in pair.initiator.pairingCode.unicodeScalars {
            XCTAssertTrue((scalar.value >= 48 && scalar.value <= 57) || scalar == " ")
        }
    }

    func testDeclinedSASConfirmationCannotBeUsedAndFailsClosed() throws {
        let pairA = try makePendingPair()
        XCTAssertThrowsError(try pairA.initiator.sendConfirmation(localUserConfirmed: false))

        // A fresh session that never confirmed must not authorize.
        let pairB = try makePendingPair()
        let keychain = TransferBoundaryKeychain()
        let store = IOSNoiseIdentityStore(backend: keychain)
        XCTAssertThrowsError(try pairB.initiator.authorize(using: store))
    }

    func testEncryptedRejectionAbortsPeerAndCannotAuthorize() throws {
        let pair = try makePendingPair()
        let rejection = try pair.responder.sendRejection()
        XCTAssertThrowsError(try pair.initiator.receiveConfirmation(rejection))
        XCTAssertThrowsError(try pair.responder.sendConfirmation(localUserConfirmed: true))

        let initiatorStore = IOSNoiseIdentityStore(backend: TransferBoundaryKeychain())
        let responderStore = IOSNoiseIdentityStore(backend: TransferBoundaryKeychain())
        XCTAssertThrowsError(try pair.initiator.authorize(using: initiatorStore))
        XCTAssertThrowsError(try pair.responder.authorize(using: responderStore))
    }

    func testOnlyExplicitMutualConfirmationAuthorizesAndPinsNoiseKeys() throws {
        let pair = try makePendingPair()
        let initiatorConfirmation = try pair.initiator.sendConfirmation(localUserConfirmed: true)
        let responderConfirmation = try pair.responder.sendConfirmation(localUserConfirmed: true)
        try pair.initiator.receiveConfirmation(responderConfirmation)
        try pair.responder.receiveConfirmation(initiatorConfirmation)

        let initiatorBackend = TransferBoundaryKeychain()
        let responderBackend = TransferBoundaryKeychain()
        let initiatorStore = IOSNoiseIdentityStore(backend: initiatorBackend)
        let responderStore = IOSNoiseIdentityStore(backend: responderBackend)

        let initiatorSession = try pair.initiator.authorize(using: initiatorStore)
        defer { initiatorSession.close() }
        let responderSession = try pair.responder.authorize(using: responderStore)
        defer { responderSession.close() }

        let initiatorKey = Data(pair.initiatorIdentity.publicKey)
        let responderKey = Data(pair.responderIdentity.publicKey)
        XCTAssertEqual(try initiatorStore.trustedStaticKeys(), [responderKey])
        XCTAssertEqual(try responderStore.trustedStaticKeys(), [initiatorKey])
        XCTAssertTrue(try initiatorStore.isTrusted(responderKey))
        XCTAssertTrue(try responderStore.isTrusted(initiatorKey))
        XCTAssertNotEqual(initiatorKey, responderKey)

        let plaintext = Data("authenticated file payload".utf8)
        let frame = try initiatorSession.encryptFrame(plaintext)
        XCTAssertNotEqual(frame, plaintext)
        let decrypted = try responderSession.decryptFrame(frame)
        XCTAssertEqual(decrypted, plaintext)

        // The identity backend is the only trust persistence; a new store
        // instance sees the pinned Noise static key after an app relaunch.
        let reloadedStore = IOSNoiseIdentityStore(backend: initiatorBackend)
        XCTAssertTrue(try reloadedStore.isTrusted(responderKey))
    }

    func testTamperedConfirmationIsRejectedAndDoesNotAuthorize() throws {
        let pair = try makePendingPair()
        let initiatorConfirmation = try pair.initiator.sendConfirmation(localUserConfirmed: true)
        let responderConfirmation = try pair.responder.sendConfirmation(localUserConfirmed: true)

        var tampered = initiatorConfirmation
        tampered[tampered.count / 2] ^= 0x01
        XCTAssertThrowsError(try pair.responder.receiveConfirmation(tampered))
        let store = IOSNoiseIdentityStore(backend: TransferBoundaryKeychain())
        XCTAssertThrowsError(try pair.responder.authorize(using: store))
    }

    func testConfirmationFromDifferentSessionIsRejected() throws {
        let pairA = try makePendingPair()
        let pairB = try makePendingPair()
        _ = try pairA.initiator.sendConfirmation(localUserConfirmed: true)
        let foreignConfirmation = try pairB.responder.sendConfirmation(localUserConfirmed: true)
        XCTAssertThrowsError(try pairA.initiator.receiveConfirmation(foreignConfirmation))
        let store = IOSNoiseIdentityStore(backend: TransferBoundaryKeychain())
        XCTAssertThrowsError(try pairA.initiator.authorize(using: store))
    }

    func testPinnedPeerIsRecognizedByNoiseKeyAndCanReconnectAfterFreshHandshake() throws {
        let first = try makePendingPair()
        let initiatorBackend = TransferBoundaryKeychain()
        let responderBackend = TransferBoundaryKeychain()
        let initiatorStore = IOSNoiseIdentityStore(backend: initiatorBackend)
        let responderStore = IOSNoiseIdentityStore(backend: responderBackend)
        let firstSessions = try authorizeMutually(first, initiatorStore: initiatorStore, responderStore: responderStore)
        firstSessions.forEach { $0.close() }

        // New connection, same long-term Noise identities. Pinning is based on
        // the Noise static keys, never on a Bluetooth identifier.
        let second = try makePendingPair(
            initiatorIdentity: first.initiatorIdentity,
            responderIdentity: first.responderIdentity
        )
        XCTAssertEqual(second.initiator.remoteStaticKey, Data(second.responderIdentity.publicKey))
        XCTAssertTrue(try initiatorStore.trustedStaticKeys().contains(second.initiator.remoteStaticKey))
        XCTAssertTrue(try responderStore.trustedStaticKeys().contains(second.responder.remoteStaticKey))

        let firstConfirmation = try second.initiator.sendConfirmation(localUserConfirmed: true)
        let secondConfirmation = try second.responder.sendConfirmation(localUserConfirmed: true)
        try second.initiator.receiveConfirmation(secondConfirmation)
        try second.responder.receiveConfirmation(firstConfirmation)
        let iSession = try second.initiator.authorize(using: initiatorStore)
        let rSession = try second.responder.authorize(using: responderStore)
        defer {
            iSession.close()
            rSession.close()
        }
        let data = Data("pinned reconnect".utf8)
        let frame = try iSession.encryptFrame(data)
        let decrypted = try rSession.decryptFrame(frame)
        XCTAssertEqual(decrypted, data)
    }

    func testFileDataGateRejectsTransportOnlyOrUnconfirmedState() {
        // Transport connected and BLE identifier known, but no authenticated
        // Noise session / authorized application frames.
        XCTAssertFalse(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: false, isNoiseAuthenticated: false,
            areApplicationFramesReady: false, hasAuthenticatedSession: false
        ))
        // SAS code displayed is not yet an authenticated session.
        XCTAssertFalse(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: false, isNoiseAuthenticated: false,
            areApplicationFramesReady: true, hasAuthenticatedSession: false
        ))
        XCTAssertTrue(IOSFileTransferAuthorization.canExchangeFileData(
            canSend: true, isNoiseAuthenticated: true,
            areApplicationFramesReady: true, hasAuthenticatedSession: true
        ))
        XCTAssertFalse(IOSFileTransferAuthorization.isActiveTransfer(activeTransferID: "id-a", messageTransferID: "id-b"))
    }

    func testTrustPolicySkipsSASOnlyForPinnedRecentlyVerifiedKey() {
        let now: Int64 = 1_800_000_000_000
        XCTAssertFalse(IOSNoiseTrustPolicy.canSkipSAS(isPinned: false, lastVerifiedAtMillis: now - 1_000, nowMillis: now))
        XCTAssertFalse(IOSNoiseTrustPolicy.canSkipSAS(isPinned: true, lastVerifiedAtMillis: nil, nowMillis: now))
        XCTAssertTrue(IOSNoiseTrustPolicy.canSkipSAS(isPinned: true, lastVerifiedAtMillis: now - 1_000, nowMillis: now))
        XCTAssertTrue(IOSNoiseTrustPolicy.canSkipSAS(isPinned: true, lastVerifiedAtMillis: now - 15 * 60 * 1000, nowMillis: now))
        XCTAssertFalse(IOSNoiseTrustPolicy.canSkipSAS(isPinned: true, lastVerifiedAtMillis: now - 15 * 60 * 1000 - 1, nowMillis: now))
        XCTAssertFalse(IOSNoiseTrustPolicy.canSkipSAS(isPinned: true, lastVerifiedAtMillis: now + 1, nowMillis: now))
        XCTAssertFalse(IOSNoiseTrustPolicy.canSkipSAS(isPinned: true, lastVerifiedAtMillis: now, nowMillis: now, windowSeconds: 0))
        XCTAssertTrue(IOSNoiseTrustPolicy.canSkipSAS(isPinned: true, lastVerifiedAtMillis: now - 5_000, nowMillis: now, windowSeconds: 10))
    }

    func testTrustRecencyStoreIsBoundedAndIgnoresInvalidKeys() throws {
        let suiteName = "EcosysTrustRecencyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = IOSNoiseTrustRecencyStore(defaults: defaults)
        store.reset()
        let key = Data(repeating: 0xAB, count: 32)
        XCTAssertNil(store.lastVerifiedMillis(for: key))
        store.recordVerified(key, atMillis: 1_234)
        XCTAssertEqual(store.lastVerifiedMillis(for: key), 1_234)
        let reloaded = IOSNoiseTrustRecencyStore(defaults: defaults)
        XCTAssertEqual(reloaded.lastVerifiedMillis(for: key), 1_234)
        let invalidKey = Data(repeating: 0x01, count: 31)
        store.recordVerified(invalidKey, atMillis: 5)
        XCTAssertNil(store.lastVerifiedMillis(for: invalidKey))
        for index in 0..<200 {
            var bytes = Data(repeating: 0, count: 32)
            bytes[0] = UInt8(index)
            store.recordVerified(bytes, atMillis: Int64(10_000 + index))
        }
        let stored = try XCTUnwrap(defaults.dictionary(forKey: "com.tomologaming.ecosys.noise.trust-recent.v1"))
        XCTAssertEqual(stored.count, 128)
        var newest = Data(repeating: 0, count: 32)
        newest[0] = 199
        XCTAssertEqual(store.lastVerifiedMillis(for: newest), 10_199)
        var oldest = Data(repeating: 0, count: 32)
        oldest[0] = 0
        XCTAssertNil(store.lastVerifiedMillis(for: oldest))
        store.reset()
        XCTAssertNil(store.lastVerifiedMillis(for: key))
    }

    // MARK: - Helpers

    private struct PendingPair {
        let initiator: IOSNoisePendingSession
        let responder: IOSNoisePendingSession
        let initiatorIdentity: (publicKey: [UInt8], privateKey: [UInt8])
        let responderIdentity: (publicKey: [UInt8], privateKey: [UInt8])
    }

    private func makePendingPair(
        initiatorIdentity existingInitiator: (publicKey: [UInt8], privateKey: [UInt8])? = nil,
        responderIdentity existingResponder: (publicKey: [UInt8], privateKey: [UInt8])? = nil
    ) throws -> PendingPair {
        let initiatorIdentity: (publicKey: [UInt8], privateKey: [UInt8])
        if let existingInitiator {
            initiatorIdentity = existingInitiator
        } else {
            initiatorIdentity = try generateIdentity()
        }
        let responderIdentity: (publicKey: [UInt8], privateKey: [UInt8])
        if let existingResponder {
            responderIdentity = existingResponder
        } else {
            responderIdentity = try generateIdentity()
        }
        let initiator = try IOSNoiseHandshake(role: .initiator, privateKey: initiatorIdentity.privateKey)
        let responder = try IOSNoiseHandshake(role: .responder, privateKey: responderIdentity.privateKey)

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
        return PendingPair(
            initiator: initiatorPending,
            responder: responderPending,
            initiatorIdentity: initiatorIdentity,
            responderIdentity: responderIdentity
        )
    }

    private func authorizeMutually(
        _ pair: PendingPair,
        initiatorStore: IOSNoiseIdentityStore,
        responderStore: IOSNoiseIdentityStore
    ) throws -> [IOSNoiseSecureSession] {
        let iConfirmation = try pair.initiator.sendConfirmation(localUserConfirmed: true)
        let rConfirmation = try pair.responder.sendConfirmation(localUserConfirmed: true)
        try pair.initiator.receiveConfirmation(rConfirmation)
        try pair.responder.receiveConfirmation(iConfirmation)
        let iSession = try pair.initiator.authorize(using: initiatorStore)
        let rSession = try pair.responder.authorize(using: responderStore)
        let frame = try iSession.encryptFrame(Data("ok".utf8))
        let decrypted = try rSession.decryptFrame(frame)
        XCTAssertEqual(decrypted, Data("ok".utf8))
        return [iSession, rSession]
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
}

private final class TransferBoundaryKeychain: IOSNoiseKeychainBackend {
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
