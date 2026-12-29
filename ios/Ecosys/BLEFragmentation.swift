import Foundation

/// Transport-level fragmentation for BLE writes/notifications.
///
/// This is the shared wire framing used by both iOS and Windows BLE
/// (`core/src/ble_fragment.rs`). Every Noise message (handshake control message
/// or encrypted application frame) is split into packets that fit the
/// negotiated ATT payload limit. Packet layout:
///
///     kind 0x01: single packet, complete message follows
///     kind 0x02: first fragment, 2-byte big-endian total length, then bytes
///     kind 0x03: middle fragment, bytes follow
///     kind 0x04: last fragment, bytes follow and complete the message
///
/// The reassembler is strict: gaps, duplicates, stale fragments, unknown kinds,
/// non-canonical lengths and oversized messages are rejected. Noise
/// authentication still protects the reassembled message; this framing is not a
/// trust boundary.
enum BLEFragmentError: Error, Equatable {
    case invalidLimit
    case emptyMessage
    case messageTooLarge
    case invalidPacket
    case staleFragment
    case bufferOverflow
}

struct BLEFragmentCodec {
    static let singleKind: UInt8 = 0x01
    static let firstKind: UInt8 = 0x02
    static let continuationKind: UInt8 = 0x03
    static let lastKind: UInt8 = 0x04
    static let minPacketBytes = 4
    static let maxPacketBytes = 4096
    static let maxMessageBytes = 65_535

    static func fragment(_ message: Data, maxPacketBytes: Int) throws -> [Data] {
        guard !message.isEmpty else { throw BLEFragmentError.emptyMessage }
        guard (BLEFragmentCodec.minPacketBytes...BLEFragmentCodec.maxPacketBytes).contains(maxPacketBytes) else {
            throw BLEFragmentError.invalidLimit
        }
        guard message.count >= 3 else { throw BLEFragmentError.invalidPacket }
        guard message.count <= maxMessageBytes else { throw BLEFragmentError.messageTooLarge }

        if message.count + 1 <= maxPacketBytes {
            var single = Data()
            single.reserveCapacity(message.count + 1)
            single.append(singleKind)
            single.append(message)
            return [single]
        }

        let totalLength = UInt16(message.count)
        let firstCapacity = maxPacketBytes - 3
        let continuationCapacity = maxPacketBytes - 1
        guard firstCapacity >= 1, continuationCapacity >= 1 else {
            throw BLEFragmentError.invalidLimit
        }

        var fragments: [Data] = []
        fragments.reserveCapacity((message.count / continuationCapacity) + 2)
        let bytes = [UInt8](message)
        var offset = 0
        var first = true
        while offset < bytes.count {
            let remaining = bytes.count - offset
            if first {
                let take = min(remaining, firstCapacity)
                var fragment = Data()
                fragment.reserveCapacity(3 + take)
                fragment.append(firstKind)
                fragment.append(UInt8((totalLength >> 8) & 0xFF))
                fragment.append(UInt8(totalLength & 0xFF))
                fragment.append(contentsOf: bytes[offset..<(offset + take)])
                fragments.append(fragment)
                offset += take
                first = false
            } else {
                let take = min(remaining, continuationCapacity)
                let isLast = offset + take == bytes.count
                var fragment = Data()
                fragment.reserveCapacity(1 + take)
                fragment.append(isLast ? lastKind : continuationKind)
                fragment.append(contentsOf: bytes[offset..<(offset + take)])
                fragments.append(fragment)
                offset += take
            }
        }
        return fragments
    }

    struct Reassembler {
        private var buffer = Data()
        private var expectedLength: Int?

        var isAssembling: Bool { expectedLength != nil }
        var bufferedBytes: Int { buffer.count }

        mutating func reset() {
            buffer = Data()
            expectedLength = nil
        }

        /// Returns a complete message when the final fragment arrives, otherwise nil.
        /// On any error the partial state is cleared.
        mutating func feed(_ packet: Data) throws -> Data? {
            do {
                return try feedInner(packet)
            } catch {
                reset()
                throw error
            }
        }

        private mutating func feedInner(_ packet: Data) throws -> Data? {
            guard !packet.isEmpty else { throw BLEFragmentError.invalidPacket }
            let kind = packet[packet.startIndex]
            let body = packet.dropFirst()

            switch kind {
            case BLEFragmentCodec.singleKind:
                guard expectedLength == nil else { throw BLEFragmentError.invalidPacket }
                guard body.count >= 3, body.count <= BLEFragmentCodec.maxMessageBytes else {
                    throw BLEFragmentError.invalidPacket
                }
                return Data(body)

            case BLEFragmentCodec.firstKind:
                guard expectedLength == nil else { throw BLEFragmentError.staleFragment }
                guard body.count >= 3 else { throw BLEFragmentError.invalidPacket }
                let high = Int(body[body.startIndex])
                let low = Int(body[body.startIndex + 1])
                let total = (high << 8) | low
                guard total >= 3, total <= BLEFragmentCodec.maxMessageBytes else {
                    throw BLEFragmentError.invalidPacket
                }
                let payload = body.dropFirst(2)
                // A first fragment must leave room for at least one more packet.
                guard !payload.isEmpty, payload.count < total else {
                    throw BLEFragmentError.invalidPacket
                }
                buffer = Data(payload)
                expectedLength = total
                return nil

            case BLEFragmentCodec.continuationKind, BLEFragmentCodec.lastKind:
                guard let total = expectedLength else { throw BLEFragmentError.staleFragment }
                guard !body.isEmpty else { throw BLEFragmentError.invalidPacket }
                let newCount = buffer.count + body.count
                guard newCount <= total else { throw BLEFragmentError.bufferOverflow }
                if kind == BLEFragmentCodec.continuationKind {
                    guard newCount < total else { throw BLEFragmentError.invalidPacket }
                    buffer.append(contentsOf: body)
                    return nil
                }
                guard newCount == total else { throw BLEFragmentError.invalidPacket }
                buffer.append(contentsOf: body)
                let message = buffer
                reset()
                return message

            default:
                throw BLEFragmentError.invalidPacket
            }
        }
    }
}
