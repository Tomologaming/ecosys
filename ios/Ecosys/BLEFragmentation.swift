import Foundation

/// Transport-level fragmentation for BLE writes/notifications.
///
/// Every Noise message (handshake control message or encrypted application
/// frame) is split into packets that fit the negotiated ATT payload limit.
/// Packet layout (big-endian):
///
///     [flags: 1][fragment index: 2][payload: n]
///
/// `flags` bit 0 marks the first fragment and bit 1 marks the last fragment.
/// The reassembler is strict: gaps, duplicates, stale fragments, reserved flags
/// and oversized messages are rejected. Noise authentication still protects the
/// reassembled message; this framing is not a trust boundary.
enum BLEFragmentError: Error, Equatable {
    case invalidLimit
    case emptyMessage
    case messageTooLarge
    case invalidPacket
    case reservedFlags
    case unexpectedStart
    case staleFragment
    case duplicateOrOutOfOrder
    case tooManyFragments
    case bufferOverflow
}

struct BLEFragmentCodec {
    static let headerBytes = 3
    static let startFlag: UInt8 = 0x01
    static let endFlag: UInt8 = 0x02
    static let reservedMask: UInt8 = 0xFC
    static let maxMessageBytes = 65_537
    static let maxFragments = 65_536

    static func fragment(_ message: Data, maxPacketBytes: Int) throws -> [Data] {
        guard !message.isEmpty else { throw BLEFragmentError.emptyMessage }
        guard message.count <= maxMessageBytes else { throw BLEFragmentError.messageTooLarge }
        let payloadCapacity = maxPacketBytes - headerBytes
        guard payloadCapacity >= 1 else { throw BLEFragmentError.invalidLimit }
        let count = (message.count + payloadCapacity - 1) / payloadCapacity
        guard count <= maxFragments else { throw BLEFragmentError.tooManyFragments }

        var fragments: [Data] = []
        fragments.reserveCapacity(count)
        try message.withUnsafeBytes { raw in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                throw BLEFragmentError.emptyMessage
            }
            var offset = 0
            var index = 0
            while offset < message.count {
                let payloadLength = min(payloadCapacity, message.count - offset)
                var flags: UInt8 = 0
                if index == 0 { flags |= startFlag }
                if offset + payloadLength == message.count { flags |= endFlag }
                var fragment = Data()
                fragment.reserveCapacity(headerBytes + payloadLength)
                fragment.append(flags)
                fragment.append(UInt8((index >> 8) & 0xFF))
                fragment.append(UInt8(index & 0xFF))
                fragment.append(base.advanced(by: offset), count: payloadLength)
                fragments.append(fragment)
                offset += payloadLength
                index += 1
            }
        }
        return fragments
    }

    struct Reassembler {
        private var buffer = Data()
        private var expectedIndex = 0
        private var assembling = false

        var isAssembling: Bool { assembling }
        var bufferedBytes: Int { buffer.count }

        mutating func reset() {
            buffer = Data()
            expectedIndex = 0
            assembling = false
        }

        /// Returns a complete message when the end flag arrives, otherwise nil.
        /// On any error the partial state is cleared.
        mutating func feed(_ packet: Data) throws -> Data? {
            guard packet.count > BLEFragmentCodec.headerBytes else {
                reset()
                throw BLEFragmentError.invalidPacket
            }
            let header = [UInt8](packet.prefix(BLEFragmentCodec.headerBytes))
            let flags = header[0]
            guard flags & BLEFragmentCodec.reservedMask == 0 else {
                reset()
                throw BLEFragmentError.reservedFlags
            }
            let isStart = flags & BLEFragmentCodec.startFlag != 0
            let isEnd = flags & BLEFragmentCodec.endFlag != 0
            let index = Int(header[1]) << 8 | Int(header[2])

            if isStart {
                guard !assembling, index == 0 else {
                    reset()
                    throw BLEFragmentError.unexpectedStart
                }
                assembling = true
                expectedIndex = 0
                buffer = Data()
            } else {
                guard assembling else {
                    reset()
                    throw BLEFragmentError.staleFragment
                }
            }

            guard index == expectedIndex else {
                reset()
                throw BLEFragmentError.duplicateOrOutOfOrder
            }
            guard index < BLEFragmentCodec.maxFragments else {
                reset()
                throw BLEFragmentError.tooManyFragments
            }

            let payload = Data(packet.dropFirst(BLEFragmentCodec.headerBytes))
            guard buffer.count + payload.count <= BLEFragmentCodec.maxMessageBytes else {
                reset()
                throw BLEFragmentError.bufferOverflow
            }
            buffer.append(payload)
            expectedIndex += 1

            if isEnd {
                guard !buffer.isEmpty else {
                    reset()
                    throw BLEFragmentError.invalidPacket
                }
                let message = buffer
                reset()
                return message
            }
            return nil
        }
    }
}
