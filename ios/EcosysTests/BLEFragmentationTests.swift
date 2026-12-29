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
}
