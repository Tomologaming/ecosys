import XCTest

final class KnownDeviceStoreTests: XCTestCase {
    private func makeKey(_ value: UInt8) -> Data {
        Data(repeating: value, count: 32)
    }

    private func deviceID(_ key: Data) -> String {
        // Same Rust-owned mapping as the app; the test target links the core.
        (try? IOSNoiseMessageEncoder.deviceID(fromStaticKey: key)) ?? "noise-test"
    }

    func testRememberListRenameAndForgetRoundTrip() throws {
        let store = try KnownDeviceStore(path: "")
        let key = makeKey(7)
        let id = deviceID(key)

        let outcome = store.rememberConfirmed(
            id: id,
            name: "  Momos iPhone  ",
            platform: "iOS",
            publicKey: key,
            lastAddress: "lan:192.168.1.23:53318",
            lastConnectedAt: 1_000
        )
        XCTAssertEqual(outcome, .added)

        let listed = store.list()
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed.first?.id, id)
        XCTAssertEqual(listed.first?.name, "Momos iPhone")
        XCTAssertEqual(listed.first?.platform, "ios")
        XCTAssertEqual(listed.first?.publicKey, key)
        XCTAssertEqual(listed.first?.lastAddress, "lan:192.168.1.23:53318")
        XCTAssertEqual(store.keyStatus(id: id, publicKey: key), .matches)

        XCTAssertTrue(store.rename(id: id, name: "Arbeits-iPhone"))
        XCTAssertEqual(store.list().first?.name, "Arbeits-iPhone")
        XCTAssertFalse(store.rename(id: id, name: "   "))
        XCTAssertEqual(store.list().first?.name, "Arbeits-iPhone")

        XCTAssertTrue(store.recordConnection(id: id, lastAddress: "lan:192.168.1.44:53318", nowMs: 5_000))
        XCTAssertEqual(store.list().first?.lastAddress, "lan:192.168.1.44:53318")
        XCTAssertEqual(store.list().first?.lastConnectedAt, 5_000)

        XCTAssertTrue(store.forget(id: id))
        XCTAssertTrue(store.list().isEmpty)
        XCTAssertFalse(store.forget(id: id))
    }

    func testKeyChangeRequiresConfirmationAndKeepsOldKey() throws {
        let store = try KnownDeviceStore(path: "")
        let originalKey = makeKey(9)
        let changedKey = makeKey(10)
        let id = deviceID(originalKey)
        store.rememberConfirmed(
            id: id,
            name: "PC",
            platform: "windows",
            publicKey: originalKey,
            lastAddress: "ble:test",
            lastConnectedAt: 100
        )

        XCTAssertEqual(store.keyStatus(id: id, publicKey: changedKey), .changed)
        XCTAssertEqual(store.keyStatus(id: "noise-unknown", publicKey: changedKey), .unknown)

        // Without explicit confirmation nothing is overwritten.
        let rejected = store.rememberConfirmed(
            id: id,
            name: "PC neu",
            platform: "windows",
            publicKey: changedKey,
            lastAddress: nil,
            lastConnectedAt: 200
        )
        XCTAssertEqual(rejected, .keyChangedRequiresConfirmation)
        XCTAssertEqual(store.list().first?.publicKey, originalKey)

        // After the user confirmed the new SAS, the new key replaces the old one.
        let replaced = store.rememberConfirmed(
            id: id,
            name: "PC neu",
            platform: "windows",
            publicKey: changedKey,
            lastAddress: nil,
            lastConnectedAt: 200,
            replaceChangedKey: true
        )
        XCTAssertEqual(replaced, .updated)
        XCTAssertEqual(store.list().first?.publicKey, changedKey)
        XCTAssertEqual(store.keyStatus(id: id, publicKey: changedKey), .matches)
    }

    func testDecodeIsTolerantAndSortedByCore() {
        let key = String(repeating: "ab", count: 32)
        let json = """
        [{"id":"noise-1","name":"Eins","platform":"windows","publicKey":"\(key)","lastAddress":"lan:10.0.0.2:53318","lastConnectedAt":50},
         {"id":"broken","name":"X","platform":"ios","publicKey":"zz"},
         {"id":"noise-2","name":"Zwei","platform":"android","publicKey":"\(key)","lastConnectedAt":10}]
        """
        let devices = KnownDeviceStore.decode(Data(json.utf8))
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices.first?.id, "noise-1")
        XCTAssertEqual(devices.first?.publicKey.count, 32)
        XCTAssertEqual(devices.last?.lastAddress, nil)
        XCTAssertTrue(KnownDeviceStore.decode(Data("not json".utf8)).isEmpty)
    }
}
