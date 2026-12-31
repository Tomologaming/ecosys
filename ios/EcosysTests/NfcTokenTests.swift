import XCTest
import CryptoKit

final class NfcTokenTests: XCTestCase {
    private let pairVector = "ecosys-nfc/1|pair|0011223344556677|12345678|000102030405060708090a0b0c0d0e0f|86292302cb6b1f37ae6515cbcefe96db"
    private let sendVector = "ecosys-nfc/1|send|8899aabbccddeeff|00000000|f0e0d0c0b0a090807060504030201000|bf12cb0e347d408f0658dfe5d9ffcb7c"

    func testPairVectorParsesAndVerifies() throws {
        let token = try XCTUnwrap(NfcToken.parse(pairVector))
        XCTAssertEqual(token.kind, .pair)
        XCTAssertEqual(token.fingerprint, "0011223344556677")
        XCTAssertEqual(token.sas, "12345678")
        XCTAssertEqual(token.nonceHex, "000102030405060708090a0b0c0d0e0f")
        XCTAssertEqual(token.macHex, "86292302cb6b1f37ae6515cbcefe96db")
        XCTAssertEqual(pairVector.count, 109)
    }

    func testSendVectorParsesAndVerifies() throws {
        let token = try XCTUnwrap(NfcToken.parse(sendVector))
        XCTAssertEqual(token.kind, .send)
        XCTAssertEqual(token.fingerprint, "8899aabbccddeeff")
        XCTAssertEqual(token.sas, "00000000")
        XCTAssertEqual(token.nonceHex, "f0e0d0c0b0a090807060504030201000")
        XCTAssertEqual(token.macHex, "bf12cb0e347d408f0658dfe5d9ffcb7c")
    }

    func testMakeReproducesVectors() {
        XCTAssertEqual(
            NfcToken.make(
                kind: .pair,
                fingerprint: "0011223344556677",
                sas: "12345678",
                nonceHex: "000102030405060708090a0b0c0d0e0f"
            ),
            pairVector
        )
        XCTAssertEqual(
            NfcToken.make(
                kind: .send,
                fingerprint: "8899aabbccddeeff",
                sas: "00000000",
                nonceHex: "f0e0d0c0b0a090807060504030201000"
            ),
            sendVector
        )
    }

    func testMakeAcceptsDisplayedSASForPair() {
        XCTAssertEqual(
            NfcToken.make(
                kind: .pair,
                fingerprint: "0011223344556677",
                sas: "1234 5678",
                nonceHex: "000102030405060708090a0b0c0d0e0f"
            ),
            pairVector
        )
    }

    func testMakeRejectsInvalidFields() {
        XCTAssertEqual(NfcToken.make(kind: .pair, fingerprint: "0011223344556677", sas: "1234567", nonceHex: "000102030405060708090a0b0c0d0e0f"), "")
        XCTAssertEqual(NfcToken.make(kind: .pair, fingerprint: "0011223344556677", sas: "12345678", nonceHex: "000102030405060708090A0B0C0D0E0F"), "")
        XCTAssertEqual(NfcToken.make(kind: .pair, fingerprint: "001122334455667G", sas: "12345678", nonceHex: "000102030405060708090a0b0c0d0e0f"), "")
        XCTAssertEqual(NfcToken.make(kind: .send, fingerprint: "8899aabbccddeeff", sas: "12345678", nonceHex: "f0e0d0c0b0a090807060504030201000"), "")
    }

    func testRoundTripWithRandomNonce() throws {
        let nonce = NfcToken.randomNonceHex()
        XCTAssertEqual(nonce.count, 32)
        XCTAssertTrue(NfcToken.isLowerHex(nonce, length: 32))
        let raw = NfcToken.make(kind: .pair, fingerprint: "a1b2c3d4e5f60718", sas: "00998877", nonceHex: nonce)
        let parsed = try XCTUnwrap(NfcToken.parse(raw))
        XCTAssertEqual(parsed.kind, .pair)
        XCTAssertEqual(parsed.fingerprint, "a1b2c3d4e5f60718")
        XCTAssertEqual(parsed.sas, "00998877")
        XCTAssertEqual(parsed.nonceHex, nonce)
        XCTAssertNotEqual(NfcToken.randomNonceHex(), nonce)
    }

    func testParseRejectsMalformedInput() {
        XCTAssertNil(NfcToken.parse(""))
        XCTAssertNil(NfcToken.parse("garbage"))
        XCTAssertNil(NfcToken.parse(String(pairVector.dropLast())))
        XCTAssertNil(NfcToken.parse(pairVector + "|extra"))
        XCTAssertNil(NfcToken.parse(pairVector + "\n"))
        XCTAssertNil(NfcToken.parse(" " + pairVector))
        XCTAssertNil(NfcToken.parse(pairVector.replacingOccurrences(of: "ecosys-nfc/1", with: "ecosys-nfc/2")))
        XCTAssertNil(NfcToken.parse(pairVector.replacingOccurrences(of: "|pair|", with: "|other|")))
        XCTAssertNil(NfcToken.parse(pairVector.replacingOccurrences(of: "|pair|", with: "|PAIR|")))
    }

    func testParseRejectsUppercaseHex() {
        let upperFp = pairVector.replacingOccurrences(of: "0011223344556677", with: "001122334455667A")
        XCTAssertNil(NfcToken.parse(upperFp))
        let upperMac = String(sendVector.dropLast(32)) + "BF12CB0E347D408F0658DFE5D9FFCB7C"
        XCTAssertNil(NfcToken.parse(upperMac))
    }

    func testParseRejectsTamperedFields() {
        let tamperedSas = pairVector.replacingOccurrences(of: "|12345678|", with: "|12345679|")
        XCTAssertNil(NfcToken.parse(tamperedSas))
        let tamperedNonce = pairVector.replacingOccurrences(of: "000102030405060708090a0b0c0d0e0f", with: "000102030405060708090a0b0c0d0e00")
        XCTAssertNil(NfcToken.parse(tamperedNonce))
        let tamperedFp = pairVector.replacingOccurrences(of: "0011223344556677", with: "0011223344556670")
        XCTAssertNil(NfcToken.parse(tamperedFp))
        let tamperedMac = String(pairVector.dropLast()) + "0"
        XCTAssertNil(NfcToken.parse(tamperedMac))
    }

    func testParseRejectsInvalidSASFormat() {
        let nonDigit = pairVector.replacingOccurrences(of: "|12345678|", with: "|1234567a|")
        XCTAssertNil(NfcToken.parse(nonDigit))
        let sendWithPairSAS = NfcToken.make(kind: .pair, fingerprint: "8899aabbccddeeff", sas: "12345678", nonceHex: "f0e0d0c0b0a090807060504030201000")
        let rewritten = sendWithPairSAS.replacingOccurrences(of: "|pair|", with: "|send|")
        XCTAssertNil(NfcToken.parse(rewritten))
    }

    func testSASNormalizationAndFormatting() {
        XCTAssertEqual(NfcToken.normalizedSAS("1234 5678"), "12345678")
        XCTAssertEqual(NfcToken.normalizedSAS("12345678"), "12345678")
        XCTAssertEqual(NfcToken.normalizedSAS(" 1234 5678\n"), "12345678")
        XCTAssertNil(NfcToken.normalizedSAS("1234-5678"))
        XCTAssertNil(NfcToken.normalizedSAS("1234567"))
        XCTAssertNil(NfcToken.normalizedSAS("123456789"))
        XCTAssertNil(NfcToken.normalizedSAS("1234567a"))
        XCTAssertNil(NfcToken.normalizedSAS("١٢٣٤٥٦٧٨"))
        XCTAssertEqual(NfcToken.formatSAS("12345678"), "1234 5678")
        XCTAssertEqual(NfcToken.formatSAS("1234 5678"), "1234 5678")
        XCTAssertEqual(NfcToken.formatSAS("kaputt"), "kaputt")
    }

    func testFingerprintIsFirstEightBytes() {
        let key = Data((0..<32).map { UInt8($0) })
        XCTAssertEqual(NfcToken.fingerprint(publicKey: key), "0001020304050607")
        XCTAssertEqual(NfcToken.fingerprint(publicKey: Data([1, 2, 3])), "")
        XCTAssertEqual(NfcToken.fingerprint(publicKey: Data()), "")
    }

    func testReplayCacheRejectsDuplicatesAndExpires() {
        var clock: TimeInterval = 1_000
        let cache = NfcReplayCache(now: { clock })
        let nonce = "000102030405060708090a0b0c0d0e0f"
        XCTAssertTrue(cache.accept(nonceHex: nonce))
        XCTAssertFalse(cache.accept(nonceHex: nonce))
        clock += 299
        XCTAssertFalse(cache.accept(nonceHex: nonce))
        clock += 2
        XCTAssertTrue(cache.accept(nonceHex: nonce))
        XCTAssertTrue(cache.accept(nonceHex: "ffffffffffffffffffffffffffffffff"))
        cache.removeAll()
        XCTAssertTrue(cache.accept(nonceHex: nonce))
    }

    func testReplayCacheIsBounded() {
        var clock: TimeInterval = 0
        let cache = NfcReplayCache(maximumEntries: 2, now: { clock })
        XCTAssertTrue(cache.accept(nonceHex: "a"))
        clock += 1
        XCTAssertTrue(cache.accept(nonceHex: "b"))
        clock += 1
        XCTAssertTrue(cache.accept(nonceHex: "c"))
        // Oldest entry ("a") was evicted; "c" is still remembered.
        XCTAssertFalse(cache.accept(nonceHex: "c"))
        XCTAssertTrue(cache.accept(nonceHex: "a"))
    }

    func testAPDUHelpers() {
        XCTAssertEqual(NfcApdu.aidHex, "F045434F5359534E4643")
        XCTAssertEqual(
            [UInt8](NfcApdu.selectAID),
            [0x00, 0xA4, 0x04, 0x00, 0x0A, 0xF0, 0x45, 0x43, 0x4F, 0x53, 0x59, 0x53, 0x4E, 0x46, 0x43]
        )
        let exchange = NfcApdu.exchangeAPDU(token: pairVector)
        let bytes = [UInt8](exchange)
        XCTAssertEqual(bytes.count, 5 + 109)
        XCTAssertEqual(Array(bytes.prefix(5)), [0x80, 0x10, 0x00, 0x00, 109])
        XCTAssertEqual(String(data: exchange.dropFirst(5), encoding: .utf8), pairVector)
        XCTAssertTrue(NfcApdu.exchangeAPDU(token: "").isEmpty)

        var response = Data(pairVector.utf8)
        response.append(contentsOf: [0x90, 0x00])
        let parsed = NfcApdu.parseResponse(response)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(String(data: parsed?.data ?? Data(), encoding: .utf8), pairVector)
        XCTAssertEqual(parsed?.sw1, 0x90)
        XCTAssertEqual(parsed?.sw2, 0x00)
        XCTAssertEqual(NfcApdu.statusWord(sw1: 0x90, sw2: 0x00), NfcApdu.swSuccess)
        XCTAssertEqual(NfcApdu.statusWord(sw1: 0x69, sw2: 0x85), NfcApdu.swConditionsNotSatisfied)
        XCTAssertEqual(NfcApdu.statusWord(sw1: 0x6A, sw2: 0x82), NfcApdu.swFileOrApplicationNotFound)
        XCTAssertNil(NfcApdu.parseResponse(Data([0x90])))
        XCTAssertNil(NfcApdu.parseResponse(Data()))
        let emptyResponse = NfcApdu.parseResponse(Data([0x69, 0x85]))
        XCTAssertEqual(emptyResponse?.data, Data())
        XCTAssertEqual(emptyResponse?.sw1, 0x69)
    }

    func testAvailabilityDiagnosisNamesConcreteCause() {
        XCTAssertNil(NfcAvailabilityDiagnosis.classify(
            isSimulator: false,
            readingAvailable: true,
            hasEntitlement: true,
            hasUsageDescription: true,
            hasSelectIdentifiers: true
        ))
        XCTAssertEqual(NfcAvailabilityDiagnosis.classify(
            isSimulator: true,
            readingAvailable: false,
            hasEntitlement: true,
            hasUsageDescription: true,
            hasSelectIdentifiers: true
        ), .simulator)
        XCTAssertEqual(NfcAvailabilityDiagnosis.classify(
            isSimulator: false,
            readingAvailable: false,
            hasEntitlement: false,
            hasUsageDescription: true,
            hasSelectIdentifiers: true
        ), .missingEntitlement)
        XCTAssertEqual(NfcAvailabilityDiagnosis.classify(
            isSimulator: false,
            readingAvailable: false,
            hasEntitlement: true,
            hasUsageDescription: false,
            hasSelectIdentifiers: true
        ), .missingNFCReaderUsageDescription)
        XCTAssertEqual(NfcAvailabilityDiagnosis.classify(
            isSimulator: false,
            readingAvailable: false,
            hasEntitlement: true,
            hasUsageDescription: true,
            hasSelectIdentifiers: false
        ), .missingISO7816SelectIdentifiers)
        XCTAssertEqual(NfcAvailabilityDiagnosis.classify(
            isSimulator: false,
            readingAvailable: false,
            hasEntitlement: true,
            hasUsageDescription: true,
            hasSelectIdentifiers: true
        ), .notAvailable)
        XCTAssertTrue(NfcUnavailability.missingEntitlement.message.contains("com.apple.developer.nfc.readersession.formats"))
        XCTAssertTrue(NfcUnavailability.missingEntitlement.message.contains("Entitlement"))
        XCTAssertTrue(NfcUnavailability.missingEntitlement.message.contains("NFC Tag Reading"))
    }

    func testMACMatchesKnownVectorIndependently() {
        let key = SymmetricKey(data: Data("ecosys-nfc/1|mac|12345678|0011223344556677".utf8))
        let message = Data("ecosys-nfc/1|pair|0011223344556677|12345678|000102030405060708090a0b0c0d0e0f".utf8)
        let code = HMAC<SHA256>.authenticationCode(for: message, using: key)
        let hex = code.prefix(16).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, "86292302cb6b1f37ae6515cbcefe96db")
        XCTAssertEqual(
            NfcToken.macHex(
                kind: .pair,
                fingerprint: "0011223344556677",
                sas: "12345678",
                nonceHex: "000102030405060708090a0b0c0d0e0f"
            ),
            hex
        )
    }
}
