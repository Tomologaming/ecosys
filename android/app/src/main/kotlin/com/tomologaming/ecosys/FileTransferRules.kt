package com.tomologaming.ecosys

import org.json.JSONObject
import java.io.File
import java.util.Base64
import java.util.Locale

/**
 * Bounded local rules that mirror the ecosys/1 file-transfer protocol.
 * Rust validates every incoming envelope, chunk and digest before these
 * helpers see data; they add strict parsing, display names and safe paths.
 */
object FileTransferRules {
    const val MAX_FILE_BYTES: Long = 100L * 1024L * 1024L
    const val CHUNK_BYTES: Int = 32 * 1024
    const val MAX_CHUNK_BASE64_CHARS: Int = 44 * 1024
    const val MAX_FILE_NAME_BYTES: Int = 255
    const val MAX_IDENTIFIER_BYTES: Int = 128
    const val MAX_FILE_OFFER_JSON_BYTES: Int = 64 * 1024

    data class IncomingFileOffer(
        val transferId: String,
        val fileName: String,
        val size: Long,
        val chunks: Int,
        val sha256: String,
        val signer: String = "",
        val signature: String = ""
    )

    fun chunkCount(size: Long): Int {
        if (size < 0L) return -1
        if (size == 0L) return 0
        if (size > MAX_FILE_BYTES) return -1
        return ((size + CHUNK_BYTES - 1) / CHUNK_BYTES).toInt()
    }

    fun isValidIdentifier(value: String): Boolean {
        if (value.isEmpty() || value.toByteArray(Charsets.UTF_8).size > MAX_IDENTIFIER_BYTES) return false
        return value.all { ch ->
            ch in 'a'..'z' || ch in 'A'..'Z' || ch in '0'..'9' ||
                ch == '_' || ch == '-' || ch == '.' || ch == ':'
        }
    }

    fun isValidSha256(value: String): Boolean =
        value.length == 64 && value.all { it in '0'..'9' || it in 'a'..'f' }

    fun isValidFileName(value: String): Boolean {
        if (value.isEmpty() || value == "." || value == ".." || value.startsWith(".")) return false
        if (value.toByteArray(Charsets.UTF_8).size > MAX_FILE_NAME_BYTES) return false
        if (value.isBlank()) return false
        return value.none { ch ->
            Character.isISOControl(ch) || ch == '/' || ch == '\\' || ch == ':'
        }
    }

    fun isValidOffer(offer: IncomingFileOffer): Boolean =
        isValidIdentifier(offer.transferId) &&
            isValidFileName(offer.fileName) &&
            offer.size in 0L..MAX_FILE_BYTES &&
            offer.chunks == chunkCount(offer.size) &&
            isValidSha256(offer.sha256) &&
            isHexLower(offer.signer, 32) &&
            isHexLower(offer.signature, 64)

    fun isHexLower(value: String, bytes: Int): Boolean =
        value.length == bytes * 2 && value.all { it in '0'..'9' || it in 'a'..'f' }

    /** Reads strictly typed fields from an authenticated file.start payload. */
    fun parseOffer(payload: JSONObject): IncomingFileOffer? {
        val transferId = payload.opt("transferId") as? String ?: return null
        val fileName = payload.opt("fileName") as? String ?: return null
        val sizeNumber = payload.opt("size") as? Number ?: return null
        val chunksNumber = payload.opt("chunks") as? Number ?: return null
        val sha256 = payload.opt("sha256") as? String ?: return null
        val signer = payload.opt("signer") as? String ?: return null
        val signature = payload.opt("signature") as? String ?: return null
        if (sizeNumber !is Int && sizeNumber !is Long) return null
        if (chunksNumber !is Int && chunksNumber !is Long) return null
        val size = sizeNumber.toLong()
        val chunksLong = chunksNumber.toLong()
        if (chunksLong < 0 || chunksLong > Int.MAX_VALUE) return null
        val offer = IncomingFileOffer(transferId, fileName, size, chunksLong.toInt(), sha256, signer, signature)
        return offer.takeIf(::isValidOffer)
    }

    /**
     * Strict standard padded Base64 for one file.chunk payload. Rejects
     * non-canonical encodings, empty data and oversized chunks.
     */
    fun decodeCanonicalChunkBase64(encoded: String): ByteArray? {
        if (encoded.isEmpty() || encoded.length > MAX_CHUNK_BASE64_CHARS) return null
        if (encoded.length % 4 != 0) return null
        for (index in encoded.indices) {
            val ch = encoded[index]
            val valid = ch in 'A'..'Z' || ch in 'a'..'z' || ch in '0'..'9' || ch == '+' || ch == '/'
            if (!valid) {
                if (ch != '=' || index < encoded.length - 2) return null
            }
        }
        val bytes = try {
            Base64.getDecoder().decode(encoded)
        } catch (_: IllegalArgumentException) {
            return null
        }
        if (bytes.isEmpty() || bytes.size > CHUNK_BYTES) return null
        if (Base64.getEncoder().encodeToString(bytes) != encoded) {
            bytes.fill(0)
            return null
        }
        return bytes
    }

    /** Maps a picked file name to a protocol-safe offer name. */
    fun safeOfferFileName(preferred: String?): String =
        sanitizeFileName(preferred ?: "", trimDots = false)

    /** Maps a peer display name to a safe local file name; never a path. */
    fun safeLocalFileName(peerFileName: String): String =
        sanitizeFileName(peerFileName, trimDots = true)

    private fun sanitizeFileName(raw: String, trimDots: Boolean): String {
        val replaced = StringBuilder(raw.length)
        for (ch in raw) {
            replaced.append(
                if (Character.isISOControl(ch) || ch == '/' || ch == '\\' || ch == ':') '_' else ch
            )
        }
        var name = replaced.toString().trim { it.isWhitespace() || it == '.' }
        while (name.startsWith(".")) name = name.removePrefix(".")
        name = name.trim { it.isWhitespace() || (trimDots && it == '.') }
        if (name.isEmpty() || name == "." || name == "..") name = "Datei"
        name = truncateUtf8(name, MAX_FILE_NAME_BYTES).trim { it.isWhitespace() || (trimDots && it == '.') }
        while (name.startsWith(".")) name = name.removePrefix(".")
        return if (name.isEmpty() || name == "." || name == "..") "Datei" else name
    }

    private fun truncateUtf8(value: String, maxBytes: Int): String {
        if (value.toByteArray(Charsets.UTF_8).size <= maxBytes) return value
        val builder = StringBuilder()
        var used = 0
        var index = 0
        while (index < value.length) {
            val codePoint = value.codePointAt(index)
            val chars = Character.charCount(codePoint)
            val piece = String(Character.toChars(codePoint))
            val bytes = piece.toByteArray(Charsets.UTF_8).size
            if (used + bytes > maxBytes) break
            builder.append(piece)
            used += bytes
            index += chars
        }
        return builder.toString()
    }

    fun formatSize(bytes: Long): String {
        if (bytes < 1024L) return "$bytes Bytes"
        val units = arrayOf("KB", "MB", "GB")
        var value = bytes.toDouble()
        var unit = -1
        do {
            value /= 1024.0
            unit += 1
        } while (value >= 1024.0 && unit < units.size - 1)
        return String.format(Locale.GERMANY, "%.1f %s", value, units[unit])
    }

    /** Returns a non-existing target name inside [directory]; never a path from the peer. */
    fun nonCollidingFile(directory: File, preferredName: String): File {
        val safeName = safeLocalFileName(preferredName)
        val first = File(directory, safeName)
        if (!first.exists()) return first
        val dot = safeName.lastIndexOf('.')
        val ext = if (dot > 0) safeName.substring(dot) else ""
        val base = if (dot > 0) safeName.substring(0, dot) else safeName
        var suffix = 1
        while (true) {
            val tail = " ($suffix)"
            val maxBaseBytes = (MAX_FILE_NAME_BYTES - tail.toByteArray(Charsets.UTF_8).size - ext.toByteArray(Charsets.UTF_8).size)
                .coerceAtLeast(1)
            val candidateName = truncateUtf8(base, maxBaseBytes) + tail + ext
            val candidate = File(directory, candidateName)
            if (!candidate.exists()) return candidate
            suffix += 1
        }
    }
}
