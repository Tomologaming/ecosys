package com.tomologaming.ecosys

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class NfcTokenTest {
    private val pairVector =
        "ecosys-nfc/1|pair|0011223344556677|12345678|000102030405060708090a0b0c0d0e0f|86292302cb6b1f37ae6515cbcefe96db"
    private val sendVector =
        "ecosys-nfc/1|send|8899aabbccddeeff|00000000|f0e0d0c0b0a090807060504030201000|bf12cb0e347d408f0658dfe5d9ffcb7c"

    @Test
    fun pairVectorParsesAndReencodes() {
        val token = NfcToken.parse(pairVector)
        assertNotNull(token)
        assertEquals(NfcTokenKind.PAIR, token!!.kind)
        assertEquals("0011223344556677", token.fingerprint)
        assertEquals("12345678", token.sas)
        assertEquals("000102030405060708090a0b0c0d0e0f", token.nonce)
        assertEquals("86292302cb6b1f37ae6515cbcefe96db", token.mac)
        assertEquals(pairVector, token.encode())
        assertEquals(pairVector, NfcToken.create(NfcTokenKind.PAIR, token.fingerprint, token.sas, token.nonce).encode())
    }

    @Test
    fun sendVectorParsesAndReencodes() {
        val token = NfcToken.parse(sendVector)
        assertNotNull(token)
        assertEquals(NfcTokenKind.SEND, token!!.kind)
        assertEquals("8899aabbccddeeff", token.fingerprint)
        assertEquals(NfcToken.NO_SAS, token.sas)
        assertEquals("f0e0d0c0b0a090807060504030201000", token.nonce)
        assertEquals(sendVector, token.encode())
        assertEquals(sendVector, NfcToken.create(NfcTokenKind.SEND, token.fingerprint, token.sas, token.nonce).encode())
    }

    @Test
    fun rejectsMalformedTokens() {
        assertNull(NfcToken.parse(""))
        assertNull(NfcToken.parse(pairVector + "|extra"))
        assertNull(NfcToken.parse(pairVector.dropLast(1)))
        assertNull(NfcToken.parse(pairVector.replace("ecosys-nfc/1", "ecosys-nfc/2")))
        assertNull(NfcToken.parse(pairVector.replace("|pair|", "|other|")))
        assertNull(NfcToken.parse(pairVector.replace("0011223344556677", "001122334455667G")))
        assertNull(NfcToken.parse(pairVector.replace("0011223344556677", "001122334455667")))
        assertNull(NfcToken.parse(pairVector.replace("0011223344556677", "001122334455667700")))
        assertNull(NfcToken.parse(pairVector.replace("0011223344556677", "00112233445566AA")))
        val hexFpToken = NfcToken.create(NfcTokenKind.PAIR, "00112233445566aa", "12345678", "000102030405060708090a0b0c0d0e0f")
        assertNull(NfcToken.parse(hexFpToken.encode().replace("00112233445566aa", "00112233445566AA")))
        assertNull(NfcToken.parse(pairVector.replace("12345678", "1234567")))
        assertNull(NfcToken.parse(pairVector.replace("12345678", "1234567a")))
        assertNull(NfcToken.parse(pairVector.replace("000102030405060708090a0b0c0d0e0f", "000102030405060708090A0B0C0D0E0F")))
        assertNull(NfcToken.parse(pairVector.replace("86292302cb6b1f37ae6515cbcefe96db", "86292302CB6B1F37AE6515CBCEFE96DB")))
    }

    @Test
    fun rejectsTamperedFields() {
        assertNull(NfcToken.parse(pairVector.replace("|12345678|", "|12345679|")))
        assertNull(NfcToken.parse(pairVector.replace("|0011223344556677|", "|0011223344556678|")))
        assertNull(NfcToken.parse(pairVector.replace("|000102030405060708090a0b0c0d0e0f|", "|000102030405060708090a0b0c0d0e10|")))
        assertNull(NfcToken.parse(pairVector.replace("|pair|", "|send|")))
        assertNull(NfcToken.parse(pairVector.replace("86292302cb6b1f37ae6515cbcefe96db", "86292302cb6b1f37ae6515cbcefe96dc")))
    }

    @Test
    fun validateChecksKindSasAndReplay() {
        val cache = NfcReplayCache()
        val now = 1_000_000L

        val accepted = NfcToken.validate(pairVector, NfcTokenKind.PAIR, "1234 5678", cache, now)
        assertTrue(accepted is NfcValidationResult.Accepted)

        val replay = NfcToken.validate(pairVector, NfcTokenKind.PAIR, "12345678", cache, now + 1000)
        assertTrue(replay is NfcValidationResult.Rejected)

        val wrongKind = NfcToken.validate(pairVector, NfcTokenKind.SEND, null, NfcReplayCache(), now)
        assertTrue(wrongKind is NfcValidationResult.Rejected)

        val wrongSas = NfcToken.validate(pairVector, NfcTokenKind.PAIR, "87654321", cache, now)
        assertTrue(wrongSas is NfcValidationResult.Rejected)

        val noSas = NfcToken.validate(pairVector, NfcTokenKind.PAIR, null, cache, now)
        assertTrue(noSas is NfcValidationResult.Rejected)

        val sendAsPair = NfcToken.validate(sendVector, NfcTokenKind.PAIR, "00000000", cache, now)
        assertTrue(sendAsPair is NfcValidationResult.Rejected)

        val sendAccepted = NfcToken.validate(sendVector, NfcTokenKind.SEND, null, cache, now)
        assertTrue(sendAccepted is NfcValidationResult.Accepted)
    }

    @Test
    fun sasNormalizationAndFormatting() {
        assertEquals("12345678", NfcToken.normalizeSas("12345678"))
        assertEquals("12345678", NfcToken.normalizeSas("1234 5678"))
        assertEquals("12345678", NfcToken.normalizeSas("1234-5678"))
        assertEquals("1234 5678", NfcToken.formatSas("12345678"))
        assertEquals("1234 5678", NfcToken.formatSas("1234 5678"))
        assertNull(NfcToken.normalizeSas("1234567"))
        assertNull(NfcToken.normalizeSas("123456789"))
        assertNull(NfcToken.normalizeSas("1234abcd"))
        assertNull(NfcToken.formatSas("1234 56"))
    }

    @Test
    fun fingerprintUsesFirstEightBytes() {
        val key = ByteArray(32) { index -> (index + 0x0F).toByte() }
        assertEquals("0f10111213141516", NfcToken.fingerprint(key))
        val vectorKey = byteArrayOf(0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77.toByte())
        assertEquals("0011223344556677", NfcToken.fingerprint(vectorKey))
    }

    @Test
    fun nonceIs32LowercaseHexAndUnique() {
        val first = NfcToken.newNonce()
        val second = NfcToken.newNonce()
        assertEquals(32, first.length)
        assertTrue(first.all { it in '0'..'9' || it in 'a'..'f' })
        assertFalse(first == second)
    }

    @Test
    fun replayCacheHonoursWindowAndBound() {
        var now = 10_000L
        val cache = NfcReplayCache(windowMs = 1000L, maxEntries = 3) { now }
        assertTrue(cache.tryAccept("a"))
        assertFalse(cache.tryAccept("a"))
        now += 500
        assertFalse(cache.tryAccept("a"))
        now += 501
        assertTrue(cache.tryAccept("a"))

        val bounded = NfcReplayCache(windowMs = 1000L, maxEntries = 2)
        assertTrue(bounded.tryAccept("one", 100))
        assertTrue(bounded.tryAccept("two", 100))
        assertTrue(bounded.tryAccept("three", 100))
        assertEquals(2, bounded.size())
        // "one" was evicted to keep the table bounded.
        assertTrue(bounded.tryAccept("one", 100))
        bounded.clear()
        assertEquals(0, bounded.size())
    }

    @Test
    fun apduHelpersRoundTrip() {
        assertEquals(10, NfcApdu.AID.size)
        assertEquals("F045434F5359534E4643", NfcApdu.AID.joinToString("") { "%02X".format(it) })
        assertEquals(15, NfcApdu.SELECT_APDU.size)
        assertTrue(NfcApdu.isSelectCommand(NfcApdu.SELECT_APDU))
        assertFalse(NfcApdu.isExchangeCommand(NfcApdu.SELECT_APDU))
        assertArrayEquals(NfcApdu.AID, NfcApdu.commandData(NfcApdu.SELECT_APDU))

        val tokenBytes = pairVector.toByteArray(Charsets.UTF_8)
        val exchange = NfcApdu.buildExchangeApdu(tokenBytes)
        assertEquals(5 + tokenBytes.size, exchange.size)
        assertTrue(NfcApdu.isExchangeCommand(exchange))
        assertFalse(NfcApdu.isSelectCommand(exchange))
        assertArrayEquals(tokenBytes, NfcApdu.commandData(exchange))

        val reply = NfcApdu.dataWithStatusWord(tokenBytes, NfcApdu.SW_OK)
        val parsed = NfcApdu.parseResponse(reply)
        assertNotNull(parsed)
        assertEquals(NfcApdu.SW_OK, parsed!!.statusWord)
        assertArrayEquals(tokenBytes, parsed.data)

        assertNull(NfcApdu.parseResponse(byteArrayOf(0x01)))
        assertNull(NfcApdu.commandData(byteArrayOf(0x80.toByte(), 0x10, 0x00, 0x00, 0x10)))
        assertNull(NfcApdu.commandData(byteArrayOf(0x80.toByte(), 0x10, 0x00, 0x00, 0x00)))

        val error = NfcApdu.parseResponse(NfcApdu.statusWord(NfcApdu.SW_CONDITIONS_NOT_SATISFIED))
        assertEquals(NfcApdu.SW_CONDITIONS_NOT_SATISFIED, error!!.statusWord)
        assertEquals(0, error.data.size)
    }
}
