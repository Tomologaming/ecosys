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

/// Length-prefixed framing for byte-stream transports such as the CoreBluetooth
/// L2CAP connection-oriented channel (iOS <-> iOS fast path). Each complete
/// Noise message (handshake control or encrypted frame) is prefixed with a
/// 4-byte big-endian length. Transport-only: payloads stay opaque ciphertext or
/// handshake bytes until the Noise layer processes them; GATT keeps using the
/// shared `BLEFragmentCodec` framing above.
enum L2CAPStreamCodec {
    static let headerBytes = 4
    /// Maximum Noise message size: 2-byte frame prefix plus maximum ciphertext.
    static let maxMessageBytes = 65_537
    static let maxBufferedBytes = headerBytes + maxMessageBytes + 64 * 1024

    static func encode(_ message: Data) throws -> Data {
        guard !message.isEmpty else { throw BLEFragmentError.emptyMessage }
        guard message.count <= maxMessageBytes else { throw BLEFragmentError.messageTooLarge }
        let length = UInt32(message.count)
        var framed = Data(capacity: headerBytes + message.count)
        framed.append(UInt8((length >> 24) & 0xFF))
        framed.append(UInt8((length >> 16) & 0xFF))
        framed.append(UInt8((length >> 8) & 0xFF))
        framed.append(UInt8(length & 0xFF))
        framed.append(message)
        return framed
    }

    struct Reassembler {
        private var buffer = Data()

        var bufferedBytes: Int { buffer.count }

        mutating func reset() {
            buffer = Data()
        }

        /// Feeds arbitrary stream bytes and returns every complete message in order.
        /// Invalid or oversized length prefixes reset the partial state and throw.
        mutating func feed(_ data: Data) throws -> [Data] {
            guard !data.isEmpty else { return [] }
            guard buffer.count + data.count <= L2CAPStreamCodec.maxBufferedBytes else {
                reset()
                throw BLEFragmentError.bufferOverflow
            }
            buffer.append(data)
            var messages: [Data] = []
            while buffer.count >= L2CAPStreamCodec.headerBytes {
                let length = (Int(buffer[buffer.startIndex]) << 24)
                    | (Int(buffer[buffer.startIndex + 1]) << 16)
                    | (Int(buffer[buffer.startIndex + 2]) << 8)
                    | Int(buffer[buffer.startIndex + 3])
                guard length >= 1, length <= L2CAPStreamCodec.maxMessageBytes else {
                    reset()
                    throw BLEFragmentError.invalidPacket
                }
                let total = L2CAPStreamCodec.headerBytes + length
                guard buffer.count >= total else { break }
                let start = buffer.startIndex + L2CAPStreamCodec.headerBytes
                let end = buffer.startIndex + total
                messages.append(Data(buffer[start..<end]))
                buffer = Data(buffer[end...])
            }
            return messages
        }
    }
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
