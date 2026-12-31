import Foundation
import CoreMedia

/// Pure protocol/codec helpers for the Continuity Camera stream. They contain
/// no capture or transport state so the unit tests can cover them without a
/// camera, a network or a Noise session.
enum ContinuityCameraCodec {
    static let width = 1280
    static let height = 720
    static let fps = 15
    static let averageBitRate = 2_000_000
    static let keyFrameInterval = 30
    /// Raw H.264 bytes per `video.frame` chunk. 24 KiB becomes ~32 KiB Base64,
    /// which keeps every envelope well below the 60 KiB Noise/ecosys limit.
    static let maxChunkBytes = 24 * 1024
    /// Maximum H.264 access units that may be queued for sending at once.
    static let maxFramesInFlight = 2
    static let maximumFrameChunks = 64
    static let maximumFrameBytes = 2 * 1024 * 1024
}

/// H.264 bitstream helpers. VideoToolbox emits AVCC (4-byte big-endian length
/// prefixed NAL units); the Windows Media Foundation H.264 decoder expects an
/// Annex B byte stream (start codes) including SPS/PPS before every keyframe.
enum ContinuityAnnexB {
    static let startCode = Data([0x00, 0x00, 0x00, 0x01])

    /// Converts AVCC length-prefixed NAL units into Annex B. Returns nil on any
    /// truncated or zero-length NAL unit so a malformed frame is never sent.
    static func convertAVCC(_ data: Data, nalLengthSize: Int = 4) -> Data? {
        guard nalLengthSize == 1 || nalLengthSize == 2 || nalLengthSize == 4, !data.isEmpty else {
            return nil
        }
        let bytes = [UInt8](data)
        var output = Data()
        output.reserveCapacity(bytes.count + 16)
        var offset = 0
        while offset < bytes.count {
            guard offset + nalLengthSize <= bytes.count else { return nil }
            var length = 0
            for index in 0..<nalLengthSize {
                length = (length << 8) | Int(bytes[offset + index])
            }
            offset += nalLengthSize
            guard length > 0, offset + length <= bytes.count else { return nil }
            output.append(startCode)
            output.append(contentsOf: bytes[offset..<(offset + length)])
            offset += length
        }
        return output.isEmpty ? nil : output
    }

    /// Length size of the AVCC NAL length prefixes described by a format description.
    static func nalLengthSize(from formatDescription: CMFormatDescription) -> Int {
        var size: Int32 = 4
        _ = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: &size
        )
        return (size == 1 || size == 2 || size == 4) ? Int(size) : 4
    }

    /// Extracts SPS/PPS from an H.264 format description as Annex B bytes.
    static func parameterSets(from formatDescription: CMFormatDescription) -> Data? {
        var count = 0
        let countStatus = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: 0,
            parameterSetPointerOut: nil,
            parameterSetSizeOut: nil,
            parameterSetCountOut: &count,
            nalUnitHeaderLengthOut: nil
        )
        guard countStatus == noErr, count >= 2 else { return nil }
        var output = Data()
        for index in 0..<min(count, 8) {
            var pointer: UnsafePointer<UInt8>?
            var size = 0
            let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                formatDescription,
                parameterSetIndex: index,
                parameterSetPointerOut: &pointer,
                parameterSetSizeOut: &size,
                parameterSetCountOut: nil,
                nalUnitHeaderLengthOut: nil
            )
            guard status == noErr, let pointer, size > 0 else { return nil }
            output.append(startCode)
            output.append(pointer, count: size)
        }
        return output.isEmpty ? nil : output
    }

    /// Builds one Annex B access unit; keyframes carry the SPS/PPS prefix so the
    /// Windows decoder can start decoding after any reconnect or packet loss.
    static func accessUnit(
        avcc: Data,
        parameterSets: Data?,
        keyframe: Bool,
        nalLengthSize: Int = 4
    ) -> Data? {
        guard let converted = convertAVCC(avcc, nalLengthSize: nalLengthSize) else { return nil }
        var output = Data()
        if keyframe, let parameterSets, !parameterSets.isEmpty {
            output.append(parameterSets)
        }
        output.append(converted)
        return output
    }
}

/// Splits one H.264 access unit into bounded `video.frame` chunks and builds the
/// JSON payload objects for the Rust core's `video.*` envelope encoder.
enum ContinuityVideoChunker {
    struct Chunk: Equatable {
        let index: Int
        let count: Int
        let data: Data
    }

    static func chunks(
        for accessUnit: Data,
        maxChunkBytes: Int = ContinuityCameraCodec.maxChunkBytes
    ) -> [Chunk] {
        guard !accessUnit.isEmpty, maxChunkBytes > 0 else { return [] }
        let total = (accessUnit.count + maxChunkBytes - 1) / maxChunkBytes
        guard total >= 1, total <= ContinuityCameraCodec.maximumFrameChunks else { return [] }
        var chunks: [Chunk] = []
        chunks.reserveCapacity(total)
        var offset = 0
        var index = 0
        while offset < accessUnit.count {
            let end = min(offset + maxChunkBytes, accessUnit.count)
            chunks.append(Chunk(index: index, count: total, data: accessUnit.subdata(in: offset..<end)))
            offset = end
            index += 1
        }
        return chunks
    }

    static func startPayload(streamId: String) -> Data {
        payload([
            "streamId": streamId,
            "codec": "h264",
            "width": ContinuityCameraCodec.width,
            "height": ContinuityCameraCodec.height,
            "fps": ContinuityCameraCodec.fps
        ])
    }

    static func framePayload(
        streamId: String,
        frameId: Int,
        keyframe: Bool,
        timestampMs: Int,
        chunk: Chunk
    ) -> Data {
        let clampedTimestamp = max(0, min(timestampMs, 24 * 60 * 60 * 1000 - 1))
        return payload([
            "streamId": streamId,
            "frameId": frameId,
            "chunkIndex": chunk.index,
            "chunkCount": chunk.count,
            "keyframe": keyframe,
            "timestampMs": clampedTimestamp,
            "data": chunk.data.base64EncodedString()
        ])
    }

    static func stopPayload(streamId: String) -> Data {
        payload(["streamId": streamId])
    }

    /// Returns the `active` flag of an authenticated `video.request` payload.
    static func requestActive(from payload: [String: Any]) -> Bool? {
        payload["active"] as? Bool
    }

    private static func payload(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [])) ?? Data()
    }
}

/// Chooses English when the device language is English and German otherwise,
/// matching the rest of the app (German default, no separate language switch).
enum ContinuityCameraText {
    static func isEnglish(locale: Locale = .current) -> Bool {
        let code = locale.language.languageCode?.identifier.lowercased() ?? "de"
        return code == "en"
    }

    static func text(german: String, english: String, locale: Locale = .current) -> String {
        isEnglish(locale: locale) ? english : german
    }
}
