import XCTest

final class BLEFragmentationTests: XCTestCase {
    func testFragmentsNeverExceedNegotiatedLimitAndReassemble() throws {
        let message = Data((0..<5000).map { UInt8($0 % 251) })
        for limit in [4, 20, 185, 244, 517] {
            let fragments = try BLEFragmentCodec.fragment(message, maxPacketBytes: limit)
            XCTAssertGreaterThan(fragments.count, 1)
            XCTAssertTrue(fragments.allSatisfy { $0.count <= limit }, "limit \(limit)")
            XCTAssertEqual(fragments.first![0], BLEFragmentCodec.firstKind)
            XCTAssertEqual(fragments.last![0], BLEFragmentCodec.lastKind)
            XCTAssertTrue(fragments.dropFirst().dropLast().allSatisfy { $0[0] == BLEFragmentCodec.continuationKind })

            var reassembler = BLEFragmentCodec.Reassembler()
            var result = Data()
            for fragment in fragments {
                if let completed = try reassembler.feed(fragment) {
                    result = completed
                }
            }
            XCTAssertEqual(result, message, "limit \(limit)")
            XCTAssertFalse(reassembler.isAssembling)
            XCTAssertEqual(reassembler.bufferedBytes, 0)
        }
    }

    func testFirstFragmentCarriesBigEndianTotalLengthAndReassemblesManyFragments() throws {
        let message = Data(repeating: 0x7E, count: 300)
        let fragments = try BLEFragmentCodec.fragment(message, maxPacketBytes: 4)
        XCTAssertEqual(fragments[0][0], BLEFragmentCodec.firstKind)
        XCTAssertEqual(fragments[0][1], 0x01)
        XCTAssertEqual(fragments[0][2], 0x2C)
        XCTAssertEqual(fragments[0].count, 4)
        XCTAssertEqual(fragments[1][0], BLEFragmentCodec.continuationKind)
        XCTAssertEqual(fragments[1].count, 4)
        XCTAssertEqual(fragments.last![0], BLEFragmentCodec.lastKind)
        XCTAssertLessThanOrEqual(fragments.last!.count, 4)
        XCTAssertEqual(fragments.count, 101)

        var reassembler = BLEFragmentCodec.Reassembler()
        var result = Data()
        for fragment in fragments {
            if let completed = try reassembler.feed(fragment) {
                result = completed
            }
        }
        XCTAssertEqual(result, message)
    }

    func testSmallMessageUsesSinglePacket() throws {
        let message = Data("hello".utf8)
        let fragments = try BLEFragmentCodec.fragment(message, maxPacketBytes: 64)
        XCTAssertEqual(fragments.count, 1)
        XCTAssertEqual(fragments[0][0], BLEFragmentCodec.singleKind)
        XCTAssertEqual(Array(fragments[0].dropFirst()), Array(message))
        var reassembler = BLEFragmentCodec.Reassembler()
        XCTAssertEqual(try reassembler.feed(fragments[0]), message)
    }

    func testFragmentationRejectsEmptyOversizedTinyAndInvalidLimit() {
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(Data(), maxPacketBytes: 20)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .emptyMessage)
        }
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(Data([1, 2]), maxPacketBytes: 20)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(Data(repeating: 1, count: 64), maxPacketBytes: 3)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidLimit)
        }
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(Data(repeating: 1, count: 64), maxPacketBytes: BLEFragmentCodec.maxPacketBytes + 1)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidLimit)
        }
        let oversized = Data(repeating: 0, count: BLEFragmentCodec.maxMessageBytes + 1)
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(oversized, maxPacketBytes: 100)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .messageTooLarge)
        }
    }

    func testLANStreamCodecFramesAndReassemblesAcrossChunks() throws {
        let message = Data((0..<1000).map { UInt8($0 % 253) })
        let framed = try LANStreamCodec.encode(message)
        XCTAssertEqual(Array(framed.prefix(2)), [0x03, 0xE8])
        var reassembler = LANStreamCodec.Reassembler()
        var complete: [Data] = []
        var index = 0
        while index < framed.count {
            let end = min(index + 137, framed.count)
            complete.append(contentsOf: try reassembler.feed(framed.subdata(in: index..<end)))
            index = end
        }
        XCTAssertEqual(complete, [message])
        XCTAssertEqual(reassembler.bufferedBytes, 0)
    }

    func testLANStreamCodecRejectsEmptyLengthPrefix() throws {
        var reassembler = LANStreamCodec.Reassembler()
        XCTAssertThrowsError(try reassembler.feed(Data([0x00, 0x00])))
        XCTAssertEqual(reassembler.bufferedBytes, 0)
        let decoded = try reassembler.feed(Data([0x00, 0x02, 0x41, 0x42]))
        XCTAssertEqual(decoded, [Data([0x41, 0x42])])
    }

    func testLANInfoResponseParserRequiresCompleteValidDocument() {
        let body = LANDeviceInfo.infoBody(port: 53318, name: "  Test iPhone  ", platform: "ios")
        let header = "HTTP/1.0 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        XCTAssertNil(LANDeviceInfo.parseInfoResponse(Data(response.dropLast()), host: "192.168.1.20"))
        let parsed = LANDeviceInfo.parseInfoResponse(response, host: "192.168.1.20")
        XCTAssertEqual(parsed?.name, "Test iPhone")
        XCTAssertEqual(parsed?.platform, "ios")
        XCTAssertEqual(parsed?.port, 53318)
        XCTAssertEqual(parsed?.host, "192.168.1.20")

        let wrongBody = Data("{\"service\":\"other\",\"version\":1,\"port\":53318}".utf8)
        let wrongHeader = "HTTP/1.0 200 OK\r\nContent-Length: \(wrongBody.count)\r\n\r\n"
        var wrong = Data(wrongHeader.utf8)
        wrong.append(wrongBody)
        XCTAssertNil(LANDeviceInfo.parseInfoResponse(wrong, host: "192.168.1.20"))
    }

    func testReassemblerRejectsInvalidSequencesAndResets() throws {
        var reassembler = BLEFragmentCodec.Reassembler()

        // Empty packet.
        XCTAssertThrowsError(try reassembler.feed(Data())) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }

        // Unknown packet kind.
        XCTAssertThrowsError(try reassembler.feed(Data([0x05, 0x00, 0x00, 0x41]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }

        // Single packet must carry at least a 3-byte frame.
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.singleKind, 0x00]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }

        // Orphan continuation/last without a first fragment.
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.continuationKind, 0x41]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .staleFragment)
        }
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.lastKind, 0x41]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .staleFragment)
        }

        // First fragment cannot already contain the complete frame.
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.firstKind, 0x00, 0x05, 1, 2, 3, 4, 5]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.firstKind, 0x00, 0x02, 1]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }

        // A fresh first fragment while assembling is rejected.
        let first = Data([BLEFragmentCodec.firstKind, 0x00, 0x05, 1, 2])
        XCTAssertNil(try reassembler.feed(first))
        XCTAssertThrowsError(try reassembler.feed(first)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .staleFragment)
        }
        XCTAssertFalse(reassembler.isAssembling)

        // Continuation cannot complete the frame; last must reach the exact total.
        XCTAssertNil(try reassembler.feed(first))
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.continuationKind, 3, 4, 5]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }
        XCTAssertFalse(reassembler.isAssembling)

        XCTAssertNil(try reassembler.feed(first))
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.lastKind, 3]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }
        XCTAssertFalse(reassembler.isAssembling)

        // Buffer overflow is rejected and state resets.
        XCTAssertNil(try reassembler.feed(first))
        XCTAssertThrowsError(try reassembler.feed(Data([BLEFragmentCodec.lastKind, 3, 4, 5, 6]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .bufferOverflow)
        }
        XCTAssertFalse(reassembler.isAssembling)

        // Reassembler can be reused after an error.
        let valid = try BLEFragmentCodec.fragment(Data("ok!".utf8), maxPacketBytes: 20)
        XCTAssertEqual(try reassembler.feed(valid[0]), Data("ok!".utf8))
    }

    func testL2CAPStreamCodecRoundTripsAcrossArbitraryChunksAndMultipleMessages() throws {
        let first = Data((0..<64).map { UInt8($0 % 251) })
        let second = Data(repeating: 0xA5, count: 44_000)
        let third = Data("ack".utf8)
        let wire = try L2CAPStreamCodec.encode(first)
            + L2CAPStreamCodec.encode(second)
            + L2CAPStreamCodec.encode(third)
        XCTAssertEqual(Array(wire.prefix(4)), [0, 0, 0, UInt8(first.count)])

        var reassembler = L2CAPStreamCodec.Reassembler()
        var received: [Data] = []
        for chunkSize in [1, 3, 7, 185, 1024] {
            reassembler.reset()
            received = []
            var offset = 0
            while offset < wire.count {
                let end = min(offset + chunkSize, wire.count)
                received.append(contentsOf: try reassembler.feed(wire.subdata(in: offset..<end)))
                offset = end
            }
            XCTAssertEqual(received, [first, second, third], "chunk size \(chunkSize)")
            XCTAssertEqual(reassembler.bufferedBytes, 0)
        }
    }

    func testL2CAPStreamCodecRejectsInvalidLengthsAndKeepsBoundedState() throws {
        XCTAssertThrowsError(try L2CAPStreamCodec.encode(Data())) { error in
            XCTAssertEqual(error as? BLEFragmentError, .emptyMessage)
        }
        XCTAssertThrowsError(try L2CAPStreamCodec.encode(Data(repeating: 1, count: L2CAPStreamCodec.maxMessageBytes + 1))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .messageTooLarge)
        }

        var reassembler = L2CAPStreamCodec.Reassembler()
        // Zero length, oversized length and incomplete header are rejected.
        XCTAssertThrowsError(try reassembler.feed(Data([0, 0, 0, 0]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }
        XCTAssertThrowsError(try reassembler.feed(Data([0, 1, 0x10, 0x00]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }
        XCTAssertTrue(try reassembler.feed(Data([0, 0, 0, 5, 1, 2])).isEmpty)
        XCTAssertEqual(reassembler.bufferedBytes, 6)
        XCTAssertEqual(try reassembler.feed(Data([3, 4, 5])), [Data([1, 2, 3, 4, 5])])
        XCTAssertEqual(reassembler.bufferedBytes, 0)
        // A fresh message is accepted after an error cleared the state.
        XCTAssertThrowsError(try reassembler.feed(Data([0xFF, 0xFF, 0xFF, 0xFF])))
        XCTAssertEqual(try reassembler.feed(try L2CAPStreamCodec.encode(Data("ok".utf8))), [Data("ok".utf8)])
    }
}
