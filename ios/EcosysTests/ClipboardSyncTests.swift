import XCTest

/// Same clipboard rules as the Android JVM tests and the Windows self-test.
/// The helper is compiled into this test target and has no UIKit dependency.
final class ClipboardSyncTests: XCTestCase {
    func testHashMatchesTheDocumentedSHA256Prefix() {
        // sha256("hallo") = d3751d33f9cd5049... trimmed to 16 hex characters.
        XCTAssertEqual("sha256:d3751d33f9cd5049", ClipboardSyncState.hashOf("hallo"))
    }

    func testEmptyAndOversizedTextIsRejected() {
        XCTAssertNil(ClipboardSyncState.create(nil))
        XCTAssertNil(ClipboardSyncState.create(""))
        XCTAssertNil(ClipboardSyncState.create(String(repeating: "a", count: ClipboardSyncState.maxChars + 1)))
        XCTAssertNotNil(ClipboardSyncState.create(String(repeating: "a", count: ClipboardSyncState.maxChars)))
    }

    func testByteLengthCountsUTF8WhileTheLimitCountsUnicodeScalars() {
        let gruen = ClipboardSyncState.create("grün")
        XCTAssertEqual(5, gruen?.bytes)
        XCTAssertEqual(4, gruen?.text.count)

        let wave = ClipboardSyncState.create("👋")
        XCTAssertEqual(4, wave?.bytes)
        XCTAssertEqual(1, wave?.text.unicodeScalars.count)
    }

    func testIncomingValuesAreValidated() {
        let update = ClipboardSyncState.create("hallo")!
        XCTAssertEqual(update, ClipboardSyncState.accept(text: "hallo", hash: update.hash, bytes: update.bytes))

        // Mismatching hash, byte count, missing hash, unknown or missing format.
        XCTAssertNil(ClipboardSyncState.accept(text: "hallo", hash: "sha256:0000000000000000", bytes: update.bytes))
        XCTAssertNil(ClipboardSyncState.accept(text: "hallo", hash: update.hash, bytes: 99))
        XCTAssertNil(ClipboardSyncState.accept(text: "hallo", hash: nil, bytes: update.bytes))
        XCTAssertNil(ClipboardSyncState.accept(text: "hallo", hash: update.hash, bytes: update.bytes, format: "text/html"))
        XCTAssertNil(ClipboardSyncState.accept(text: "hallo", hash: update.hash, bytes: update.bytes, format: ""))

        // Missing byte count is tolerated; the hash still has to match.
        XCTAssertEqual(update, ClipboardSyncState.accept(text: "hallo", hash: update.hash))
    }

    func testSharingIsOffByDefaultAndSendsNothing() {
        let sync = ClipboardSyncState()
        XCTAssertFalse(sync.enabled)
        XCTAssertNil(sync.outgoing("hallo"))
        XCTAssertNil(sync.incoming(text: "hallo", hash: ClipboardSyncState.hashOf("hallo")))
    }

    func testEnabledSharingSendsOncePerDistinctValue() {
        let sync = ClipboardSyncState()
        XCTAssertTrue(sync.setEnabled(true))
        XCTAssertFalse(sync.setEnabled(true))

        let first = sync.outgoing("hallo")
        XCTAssertEqual("hallo", first?.text)
        XCTAssertNil(sync.outgoing("hallo"))
        XCTAssertNil(sync.outgoing(""))
        XCTAssertNotNil(sync.outgoing("welt"))
    }

    func testAppliedRemoteValueIsNotEchoedBack() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)

        let remote = ClipboardSyncState.create("von windows")!
        let applied = sync.incoming(text: remote.text, hash: remote.hash, bytes: remote.bytes)
        XCTAssertEqual("von windows", applied?.text)

        // The pasteboard poll fires after the value was applied locally.
        XCTAssertNil(sync.outgoing("von windows"))

        // A genuinely new local value still goes out.
        XCTAssertEqual("lokal", sync.outgoing("lokal")?.text)
    }

    func testUnknownFormatIsIgnoredEvenWhenTheTextWouldMatch() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        let remote = ClipboardSyncState.create("reich text")!
        XCTAssertNil(sync.incoming(
            text: remote.text,
            hash: remote.hash,
            bytes: remote.bytes,
            format: "text/html"
        ))
        XCTAssertEqual("reich text", sync.outgoing("reich text")?.text)
    }

    func testDisablingSharingStopsBothDirectionsAndResetsTheSendCache() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        XCTAssertNotNil(sync.outgoing("hallo"))

        XCTAssertTrue(sync.setEnabled(false))
        XCTAssertNil(sync.outgoing("hallo"))
        XCTAssertNil(sync.incoming(text: "hallo", hash: ClipboardSyncState.hashOf("hallo")))

        sync.setEnabled(true)
        XCTAssertNotNil(sync.outgoing("hallo"))
    }

    func testResendAllowsTheSameValueAgain() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        XCTAssertNotNil(sync.outgoing("hallo"))
        XCTAssertNil(sync.outgoing("hallo"))
        sync.allowResend()
        XCTAssertNotNil(sync.outgoing("hallo"))
    }

    func testRemoteValueCanBeSentAgainAfterANewerLocalValue() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        let remote = ClipboardSyncState.create("von windows")!
        XCTAssertNotNil(sync.incoming(text: remote.text, hash: remote.hash, bytes: remote.bytes))

        // The applied value is still suppressed immediately after the remote write.
        XCTAssertNil(sync.outgoing(remote.text))
        XCTAssertEqual("lokal", sync.outgoing("lokal")?.text)

        // After a newer local value was sent, copying the old remote value is a
        // genuine local change and must be sent again.
        XCTAssertEqual(remote.text, sync.outgoing(remote.text)?.text)
    }

    func testManualResendCanPushAValueLastReceivedFromThePeer() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        let remote = ClipboardSyncState.create("von android")!
        XCTAssertNotNil(sync.incoming(text: remote.text, hash: remote.hash, bytes: remote.bytes))
        XCTAssertNil(sync.outgoing(remote.text))

        sync.allowResend()
        XCTAssertEqual(remote.text, sync.outgoing(remote.text)?.text)
        XCTAssertNil(sync.outgoing(remote.text))
    }

    func testDisablingClearsAPendingResendFlag() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        let remote = ClipboardSyncState.create("von ios")!
        XCTAssertNotNil(sync.incoming(text: remote.text, hash: remote.hash, bytes: remote.bytes))
        sync.allowResend()

        XCTAssertTrue(sync.setEnabled(false))
        XCTAssertTrue(sync.setEnabled(true))
        // The remote value is still an echo after re-enabling.
        XCTAssertNil(sync.outgoing(remote.text))
    }

    func testFailedSendAllowsExactlyOneAutomaticRetry() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        XCTAssertNotNil(sync.outgoing("hallo"))
        XCTAssertNil(sync.outgoing("hallo"))

        sync.sendFailed()
        XCTAssertNotNil(sync.outgoing("hallo"))
        XCTAssertNil(sync.outgoing("hallo"))
    }

    func testFailedSendDoesNotTurnARemoteEchoIntoAnAutomaticSend() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        let remote = ClipboardSyncState.create("von windows")!
        XCTAssertNotNil(sync.incoming(text: remote.text, hash: remote.hash, bytes: remote.bytes))

        sync.sendFailed()
        XCTAssertNil(sync.outgoing(remote.text))
    }

    func testFailedManualResendConsumesTheResendFlag() {
        let sync = ClipboardSyncState()
        sync.setEnabled(true)
        let remote = ClipboardSyncState.create("von android")!
        XCTAssertNotNil(sync.incoming(text: remote.text, hash: remote.hash, bytes: remote.bytes))

        sync.allowResend()
        XCTAssertNotNil(sync.outgoing(remote.text))
        sync.sendFailed()
        // The failed manual attempt must not turn the remote value into an echo.
        XCTAssertNil(sync.outgoing(remote.text))
    }
}
