package com.tomologaming.ecosys

import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * NFC proximity token shared by Android, iOS and Windows.
 *
 * Wire format (ASCII, exactly 109 characters, see docs/nfc-pairing.md):
 *   ecosys-nfc/1|<kind>|<fp>|<sas>|<nonce>|<mac>
 *
 * This file is pure Kotlin/JVM (no Android imports) so the unit tests can run
 * on the JVM without a device.
 */
enum class NfcTokenKind(val wire: String) {
    PAIR("pair"),
    SEND("send");

    companion object {
        fun fromWire(value: String): NfcTokenKind? = entries.firstOrNull { it.wire == value }
    }
}

data class NfcToken(
    val kind: NfcTokenKind,
    val fingerprint: String,
    val sas: String,
    val nonce: String,
    val mac: String
) {
    fun encode(): String = "$PREFIX|${kind.wire}|$fingerprint|$sas|$nonce|$mac"

    companion object {
        const val PREFIX = "ecosys-nfc/1"
        const val MAC_KEY_PREFIX = "ecosys-nfc/1|mac|"
        const val NO_SAS = "00000000"

        private const val FINGERPRINT_HEX_LENGTH = 16
        private const val SAS_LENGTH = 8
        private const val NONCE_HEX_LENGTH = 32
        private const val MAC_HEX_LENGTH = 32
        private const val MAC_BYTES = 16

        private val TOKEN_REGEX = Regex(
            "^ecosys-nfc/1\\|(pair|send)\\|([0-9a-f]{16})\\|([0-9]{8})\\|([0-9a-f]{32})\\|([0-9a-f]{32})$"
        )

        /** First 8 bytes of the Noise static public key as 16 lowercase hex characters. */
        fun fingerprint(publicKey: ByteArray): String {
            require(publicKey.size >= 8) { "Noise public key is too short." }
            val builder = StringBuilder(FINGERPRINT_HEX_LENGTH)
            for (index in 0 until 8) {
                val value = publicKey[index].toInt() and 0xFF
                builder.append(HEX[value ushr 4]).append(HEX[value and 0x0F])
            }
            return builder.toString()
        }

        /** Accepts "12345678", "1234 5678" and "1234-5678"; returns 8 digits or null. */
        fun normalizeSas(input: String): String? {
            val compact = buildString {
                for (character in input) {
                    when (character) {
                        ' ', '\u00A0', '-', '\t' -> Unit
                        in '0'..'9' -> append(character)
                        else -> return null
                    }
                }
            }
            return if (compact.length == SAS_LENGTH) compact else null
        }

        /** Returns "1234 5678" for display, or null for invalid input. */
        fun formatSas(sas: String): String? {
            val digits = normalizeSas(sas) ?: return null
            return "${digits.substring(0, 4)} ${digits.substring(4)}"
        }

        fun newNonce(random: SecureRandom = SecureRandom()): String {
            val bytes = ByteArray(16)
            random.nextBytes(bytes)
            return bytes.joinToString("") { HEX[(it.toInt() ushr 4) and 0x0F].toString() + HEX[it.toInt() and 0x0F] }
        }

        fun create(
            kind: NfcTokenKind,
            fingerprint: String,
            sas: String,
            nonce: String
        ): NfcToken {
            require(isLowerHex(fingerprint, FINGERPRINT_HEX_LENGTH)) { "Invalid NFC fingerprint." }
            require(sas.length == SAS_LENGTH && sas.all { it in '0'..'9' }) { "Invalid NFC SAS." }
            require(isLowerHex(nonce, NONCE_HEX_LENGTH)) { "Invalid NFC nonce." }
            val mac = macHex(kind.wire, fingerprint, sas, nonce)
            return NfcToken(kind, fingerprint, sas, nonce, mac)
        }

        /**
         * Parses and authenticates a token. Returns null for any malformed or
         * tampered token. Kind/SAS/session checks are done by [validate].
         */
        fun parse(raw: String): NfcToken? {
            if (raw.length != expectedLength()) return null
            val match = TOKEN_REGEX.matchEntire(raw) ?: return null
            val kind = NfcTokenKind.fromWire(match.groupValues[1]) ?: return null
            val fingerprint = match.groupValues[2]
            val sas = match.groupValues[3]
            val nonce = match.groupValues[4]
            val mac = match.groupValues[5]
            val expected = macHex(kind.wire, fingerprint, sas, nonce)
            if (!MessageDigest.isEqual(expected.toByteArray(Charsets.US_ASCII), mac.toByteArray(Charsets.US_ASCII))) {
                return null
            }
            return NfcToken(kind, fingerprint, sas, nonce, mac)
        }

        fun validate(
            raw: String,
            expectedKind: NfcTokenKind,
            expectedSas: String? = null,
            replayCache: NfcReplayCache? = null,
            nowMs: Long = System.currentTimeMillis()
        ): NfcValidationResult {
            val token = parse(raw) ?: return NfcValidationResult.Rejected("NFC-Token ist ungültig.")
            if (token.kind != expectedKind) {
                return NfcValidationResult.Rejected("NFC-Token passt nicht zum aktiven Vorgang.")
            }
            if (expectedKind == NfcTokenKind.PAIR) {
                val expected = expectedSas?.let { normalizeSas(it) }
                    ?: return NfcValidationResult.Rejected("Kein aktiver SAS-Code vorhanden.")
                if (token.sas != expected) {
                    return NfcValidationResult.Rejected("NFC-Sicherheitscode stimmt nicht überein.")
                }
                if (token.sas == NO_SAS) {
                    return NfcValidationResult.Rejected("NFC-Token enthält keinen SAS-Code.")
                }
            } else if (token.sas != NO_SAS) {
                return NfcValidationResult.Rejected("Sende-Token darf keinen SAS-Code enthalten.")
            }
            if (replayCache != null && !replayCache.tryAccept(token.nonce, nowMs)) {
                return NfcValidationResult.Rejected("NFC-Token wurde bereits verwendet.")
            }
            return NfcValidationResult.Accepted(token)
        }

        private fun expectedLength(): Int =
            PREFIX.length + 1 + 4 + 1 + FINGERPRINT_HEX_LENGTH + 1 + SAS_LENGTH + 1 + NONCE_HEX_LENGTH + 1 + MAC_HEX_LENGTH

        private fun isLowerHex(value: String, length: Int): Boolean =
            value.length == length && value.all { it in '0'..'9' || it in 'a'..'f' }

        private fun macHex(kindWire: String, fingerprint: String, sas: String, nonce: String): String {
            val key = "$MAC_KEY_PREFIX$sas|$fingerprint".toByteArray(Charsets.UTF_8)
            val message = "$PREFIX|$kindWire|$fingerprint|$sas|$nonce".toByteArray(Charsets.UTF_8)
            val mac = Mac.getInstance("HmacSHA256")
            mac.init(SecretKeySpec(key, "HmacSHA256"))
            val full = mac.doFinal(message)
            val builder = StringBuilder(MAC_BYTES * 2)
            for (index in 0 until MAC_BYTES) {
                val value = full[index].toInt() and 0xFF
                builder.append(HEX[value ushr 4]).append(HEX[value and 0x0F])
            }
            full.fill(0)
            key.fill(0)
            return builder.toString()
        }

        private const val HEX = "0123456789abcdef"
    }
}

sealed class NfcValidationResult {
    data class Accepted(val token: NfcToken) : NfcValidationResult()
    data class Rejected(val reason: String) : NfcValidationResult()
}

/**
 * Bounded replay cache: a peer nonce is accepted once inside the window.
 * Entries older than [windowMs] are pruned; the table never exceeds [maxEntries].
 */
class NfcReplayCache(
    private val windowMs: Long = 5 * 60 * 1000L,
    private val maxEntries: Int = 256,
    private val clock: () -> Long = { System.currentTimeMillis() }
) {
    private val entries = LinkedHashMap<String, Long>()

    @Synchronized
    fun tryAccept(nonce: String, nowMs: Long = clock()): Boolean {
        pruneLocked(nowMs)
        if (entries.containsKey(nonce)) return false
        while (entries.size >= maxEntries) {
            val oldest = entries.entries.iterator()
            if (!oldest.hasNext()) break
            oldest.next()
            oldest.remove()
        }
        entries[nonce] = nowMs
        return true
    }

    @Synchronized
    fun clear() {
        entries.clear()
    }

    @Synchronized
    fun size(): Int = entries.size

    private fun pruneLocked(nowMs: Long) {
        val iterator = entries.entries.iterator()
        while (iterator.hasNext()) {
            val entry = iterator.next()
            if (nowMs - entry.value > windowMs || entry.value > nowMs) {
                iterator.remove()
            }
        }
    }
}

/** ISO-DEP / Host Card Emulation APDU helpers shared by reader and HCE service. */
object NfcApdu {
    val AID: ByteArray = hex("F045434F5359534E4643")
    val SELECT_APDU: ByteArray = byteArrayOf(0x00, 0xA4.toByte(), 0x04, 0x00, AID.size.toByte()) + AID

    const val INS_EXCHANGE: Int = 0x10
    const val SW_OK: Int = 0x9000
    const val SW_NOT_FOUND: Int = 0x6A82
    const val SW_CONDITIONS_NOT_SATISFIED: Int = 0x6985
    const val SW_WRONG_DATA: Int = 0x6A80

    data class Response(val data: ByteArray, val statusWord: Int)

    fun buildExchangeApdu(token: ByteArray): ByteArray {
        require(token.isNotEmpty() && token.size <= 255) { "NFC token length is invalid." }
        return byteArrayOf(0x80.toByte(), INS_EXCHANGE.toByte(), 0x00, 0x00, token.size.toByte()) + token
    }

    fun parseResponse(response: ByteArray): Response? {
        if (response.size < 2) return null
        val sw = ((response[response.size - 2].toInt() and 0xFF) shl 8) or
            (response[response.size - 1].toInt() and 0xFF)
        return Response(response.copyOfRange(0, response.size - 2), sw)
    }

    fun statusWord(sw: Int): ByteArray =
        byteArrayOf(((sw ushr 8) and 0xFF).toByte(), (sw and 0xFF).toByte())

    fun dataWithStatusWord(data: ByteArray, sw: Int = SW_OK): ByteArray = data + statusWord(sw)

    fun isSelectCommand(command: ByteArray): Boolean =
        command.size >= 4 && (command[0].toInt() and 0xFF) == 0x00 && (command[1].toInt() and 0xFF) == 0xA4

    fun isExchangeCommand(command: ByteArray): Boolean =
        command.size >= 5 &&
            (command[0].toInt() and 0xFF) == 0x80 &&
            (command[1].toInt() and 0xFF) == INS_EXCHANGE

    /** Extracts the data field of a short APDU where byte 4 is Lc. */
    fun commandData(command: ByteArray): ByteArray? {
        if (command.size < 5) return null
        val length = command[4].toInt() and 0xFF
        if (length == 0 || command.size < 5 + length) return null
        return command.copyOfRange(5, 5 + length)
    }

    private fun hex(value: String): ByteArray {
        require(value.length % 2 == 0) { "Invalid hex string." }
        return ByteArray(value.length / 2) { index ->
            value.substring(index * 2, index * 2 + 2).toInt(16).toByte()
        }
    }
}
