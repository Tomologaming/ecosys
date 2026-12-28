import XCTest

final class BLEFragmentationTests: XCTestCase {
    func testFragmentsNeverExceedNegotiatedLimitAndReassemble() throws {
        let message = Data((0..<5000).map { UInt8($0 % 251) })
        for limit in [4, 20, 185, 244, 517] {
            let fragments = try BLEFragmentCodec.fragment(message, maxPacketBytes: limit)
            XCTAssertFalse(fragments.isEmpty)
            XCTAssertTrue(fragments.allSatisfy { $0.count <= limit }, "limit \(limit)")
            XCTAssertEqual(fragments.first![0] & BLEFragmentCodec.startFlag, BLEFragmentCodec.startFlag)
            XCTAssertEqual(fragments.last![0] & BLEFragmentCodec.endFlag, BLEFragmentCodec.endFlag)

            var reassembler = BLEFragmentCodec.Reassembler()
            var result = Data()
            for fragment in fragments {
                if let completed = try reassembler.feed(fragment) {
                    result = completed
                }
            }
            XCTAssertEqual(result, message, "limit \(limit)")
            XCTAssertFalse(reassembler.isAssembling)
        }
    }

    func testFragmentIndexIsBigEndianAndSupportsManyFragments() throws {
        let message = Data(repeating: 0x7E, count: 300)
        let fragments = try BLEFragmentCodec.fragment(message, maxPacketBytes: 4)
        XCTAssertEqual(fragments.count, 300)
        XCTAssertEqual(fragments[0][1], 0x00)
        XCTAssertEqual(fragments[0][2], 0x00)
        XCTAssertEqual(fragments[1][2], 0x01)
        XCTAssertEqual(fragments[255][1], 0x00)
        XCTAssertEqual(fragments[255][2], 0xFF)
        XCTAssertEqual(fragments[256][1], 0x01)
        XCTAssertEqual(fragments[256][2], 0x00)
        XCTAssertEqual(fragments[299][1], 0x01)
        XCTAssertEqual(fragments[299][2], 0x2B)

        var reassembler = BLEFragmentCodec.Reassembler()
        var result = Data()
        for fragment in fragments {
            if let completed = try reassembler.feed(fragment) {
                result = completed
            }
        }
        XCTAssertEqual(result, message)
    }

    func testSingleFragmentHasStartAndEndFlags() throws {
        let fragments = try BLEFragmentCodec.fragment(Data("hello".utf8), maxPacketBytes: 64)
        XCTAssertEqual(fragments.count, 1)
        XCTAssertEqual(fragments[0][0], BLEFragmentCodec.startFlag | BLEFragmentCodec.endFlag)
        XCTAssertEqual(Array(fragments[0].dropFirst(3)), Array("hello".utf8))
    }

    func testFragmentationRejectsEmptyOversizedAndInvalidLimit() {
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(Data(), maxPacketBytes: 20)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .emptyMessage)
        }
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(Data("x".utf8), maxPacketBytes: 3)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidLimit)
        }
        let oversized = Data(repeating: 0, count: BLEFragmentCodec.maxMessageBytes + 1)
        XCTAssertThrowsError(try BLEFragmentCodec.fragment(oversized, maxPacketBytes: 100)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .messageTooLarge)
        }
    }

    func testReassemblerRejectsInvalidSequencesAndResets() throws {
        var reassembler = BLEFragmentCodec.Reassembler()

        // Too short header.
        XCTAssertThrowsError(try reassembler.feed(Data([0x01, 0x00]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .invalidPacket)
        }

        // Reserved flags.
        XCTAssertThrowsError(try reassembler.feed(Data([0x05, 0x00, 0x00, 0x41]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .reservedFlags)
        }

        // Stale fragment without a start.
        var stale = Data([0x00, 0x00, 0x00])
        stale.append(Data("x".utf8))
        XCTAssertThrowsError(try reassembler.feed(stale)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .staleFragment)
        }

        // Start at non-zero index.
        XCTAssertThrowsError(try reassembler.feed(Data([0x01, 0x00, 0x01, 0x41]))) { error in
            XCTAssertEqual(error as? BLEFragmentError, .unexpectedStart)
        }

        // Duplicate start while assembling.
        let startOnly = Data([0x01, 0x00, 0x00, 0x41])
        XCTAssertNil(try reassembler.feed(startOnly))
        XCTAssertThrowsError(try reassembler.feed(startOnly)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .unexpectedStart)
        }
        XCTAssertFalse(reassembler.isAssembling)

        // Duplicate / out-of-order fragment.
        let start = Data([0x01, 0x00, 0x00, 0x41])
        let duplicate = Data([0x00, 0x00, 0x00, 0x42])
        XCTAssertNil(try reassembler.feed(start))
        XCTAssertThrowsError(try reassembler.feed(duplicate)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .duplicateOrOutOfOrder)
        }
        XCTAssertFalse(reassembler.isAssembling)

        // Buffer overflow is rejected and state resets.
        var huge = Data([BLEFragmentCodec.startFlag | BLEFragmentCodec.endFlag, 0x00, 0x00])
        huge.append(Data(repeating: 0x41, count: BLEFragmentCodec.maxMessageBytes + 1))
        XCTAssertThrowsError(try reassembler.feed(huge)) { error in
            XCTAssertEqual(error as? BLEFragmentError, .bufferOverflow)
        }
        XCTAssertFalse(reassembler.isAssembling)

        // Reassembler can be reused after an error.
        let valid = try BLEFragmentCodec.fragment(Data("ok".utf8), maxPacketBytes: 20)
        XCTAssertEqual(try reassembler.feed(valid[0]), Data("ok".utf8))
    }
}
