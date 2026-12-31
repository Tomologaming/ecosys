import XCTest

final class ContinuityCameraTests: XCTestCase {
    func testAnnexBConversionReplacesAVCCLengthsWithStartCodes() {
        // Two NAL units: [0x67, 0x42] and [0x68, 0xCE, 0x3C, 0x80]
        var avcc = Data()
        avcc.append(contentsOf: [0x00, 0x00, 0x00, 0x02, 0x67, 0x42])
        avcc.append(contentsOf: [0x00, 0x00, 0x00, 0x04, 0x68, 0xCE, 0x3C, 0x80])
        let annexB = ContinuityAnnexB.convertAVCC(avcc)
        XCTAssertEqual(annexB, Data([
            0x00, 0x00, 0x00, 0x01, 0x67, 0x42,
            0x00, 0x00, 0x00, 0x01, 0x68, 0xCE, 0x3C, 0x80
        ]))
    }

    func testAnnexBConversionRejectsMalformedInput() {
        XCTAssertNil(ContinuityAnnexB.convertAVCC(Data()))
        XCTAssertNil(ContinuityAnnexB.convertAVCC(Data([0x00, 0x00, 0x00])))
        // Declared length exceeds the remaining bytes.
        XCTAssertNil(ContinuityAnnexB.convertAVCC(Data([0x00, 0x00, 0x00, 0x05, 0x67, 0x42])))
        // Zero-length NAL unit.
        XCTAssertNil(ContinuityAnnexB.convertAVCC(Data([0x00, 0x00, 0x00, 0x00])))
    }

    func testAnnexBConversionSupportsShorterLengthSizes() {
        let avcc = Data([0x00, 0x02, 0x67, 0x42])
        XCTAssertEqual(
            ContinuityAnnexB.convertAVCC(avcc, nalLengthSize: 2),
            Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42])
        )
    }

    func testKeyframeAccessUnitPrependsParameterSetsOnlyForKeyframes() throws {
        let parameterSets = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0x42, 0x00, 0x1E, 0x00, 0x00, 0x00, 0x01, 0x68, 0xCE])
        let avcc = Data([0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84])
        let key = try XCTUnwrap(ContinuityAnnexB.accessUnit(avcc: avcc, parameterSets: parameterSets, keyframe: true))
        XCTAssertTrue(key.starts(with: parameterSets))
        XCTAssertTrue(key.suffix(7) == Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84]))

        let delta = try XCTUnwrap(ContinuityAnnexB.accessUnit(avcc: avcc, parameterSets: parameterSets, keyframe: false))
        XCTAssertEqual(delta, Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84]))
    }

    func testChunkerSplitsIntoBoundedChunksAndBase64RoundTrips() throws {
        let unit = Data((0..<(50_000 + 7)).map { UInt8($0 % 251) })
        let chunks = ContinuityVideoChunker.chunks(for: unit)
        XCTAssertEqual(chunks.count, 3)
        XCTAssertTrue(chunks.allSatisfy { $0.data.count <= ContinuityCameraCodec.maxChunkBytes })
        XCTAssertEqual(chunks.map(\.index), [0, 1, 2])
        XCTAssertTrue(chunks.allSatisfy { $0.count == 3 })
        let joined = chunks.reduce(into: Data()) { $0.append($1.data) }
        XCTAssertEqual(joined, unit)

        let payload = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: ContinuityVideoChunker.framePayload(
                streamId: "v-1",
                frameId: 7,
                keyframe: true,
                timestampMs: 466,
                chunk: chunks[1]
            )) as? [String: Any]
        )
        XCTAssertEqual(payload["streamId"] as? String, "v-1")
        XCTAssertEqual(payload["frameId"] as? Int, 7)
        XCTAssertEqual(payload["chunkIndex"] as? Int, 1)
        XCTAssertEqual(payload["chunkCount"] as? Int, 3)
        XCTAssertEqual(payload["keyframe"] as? Bool, true)
        XCTAssertEqual(payload["timestampMs"] as? Int, 466)
        let base64 = try XCTUnwrap(payload["data"] as? String)
        XCTAssertEqual(Data(base64Encoded: base64), chunks[1].data)
    }

    func testChunkerClampsTimestampAndRejectsEmptyOrOversizedFrames() {
        let chunk = ContinuityVideoChunker.Chunk(index: 0, count: 1, data: Data([1, 2, 3]))
        let payload = ContinuityVideoChunker.framePayload(
            streamId: "v-1",
            frameId: 0,
            keyframe: false,
            timestampMs: 99 * 60 * 60 * 1000,
            chunk: chunk
        )
        let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
        XCTAssertEqual(object?["timestampMs"] as? Int, 24 * 60 * 60 * 1000 - 1)
        XCTAssertTrue(ContinuityVideoChunker.chunks(for: Data()).isEmpty)
        // More than the 64 chunk limit is rejected instead of producing an invalid envelope.
        let oversized = Data(repeating: 0x41, count: ContinuityCameraCodec.maxChunkBytes * 65)
        XCTAssertTrue(ContinuityVideoChunker.chunks(for: oversized).isEmpty)
    }

    func testStartStopAndRequestPayloadsMatchTheProtocolSchema() throws {
        let start = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: ContinuityVideoChunker.startPayload(streamId: "v-abc")) as? [String: Any]
        )
        XCTAssertEqual(start["streamId"] as? String, "v-abc")
        XCTAssertEqual(start["codec"] as? String, "h264")
        XCTAssertEqual(start["width"] as? Int, 1280)
        XCTAssertEqual(start["height"] as? Int, 720)
        XCTAssertEqual(start["fps"] as? Int, 15)

        let stop = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: ContinuityVideoChunker.stopPayload(streamId: "v-abc")) as? [String: Any]
        )
        XCTAssertEqual(stop["streamId"] as? String, "v-abc")

        XCTAssertEqual(ContinuityVideoChunker.requestActive(from: ["active": true]), true)
        XCTAssertEqual(ContinuityVideoChunker.requestActive(from: ["active": false]), false)
        XCTAssertNil(ContinuityVideoChunker.requestActive(from: [:]))
    }

    func testTextSelectionDefaultsToGermanAndSwitchesForEnglish() {
        XCTAssertTrue(ContinuityCameraText.isEnglish(locale: Locale(identifier: "en_US")))
        XCTAssertFalse(ContinuityCameraText.isEnglish(locale: Locale(identifier: "de_DE")))
        XCTAssertFalse(ContinuityCameraText.isEnglish(locale: Locale(identifier: "fr_FR")))
        XCTAssertEqual(
            ContinuityCameraText.text(german: "Kamera", english: "Camera", locale: Locale(identifier: "de_DE")),
            "Kamera"
        )
        XCTAssertEqual(
            ContinuityCameraText.text(german: "Kamera", english: "Camera", locale: Locale(identifier: "en_GB")),
            "Camera"
        )
    }
}
