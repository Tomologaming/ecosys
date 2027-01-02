package com.tomologaming.ecosys

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.util.Base64

class FileTransferRulesTest {
    private val digest = "a".repeat(64)

    @Test
    fun chunkCountMatchesProtocolRules() {
        assertEquals(0, FileTransferRules.chunkCount(0))
        assertEquals(1, FileTransferRules.chunkCount(1))
        assertEquals(1, FileTransferRules.chunkCount(32 * 1024L))
        assertEquals(2, FileTransferRules.chunkCount(32 * 1024L + 1))
        assertEquals(3200, FileTransferRules.chunkCount(100L * 1024L * 1024L))
        assertEquals(-1, FileTransferRules.chunkCount(100L * 1024L * 1024L + 1))
        assertEquals(-1, FileTransferRules.chunkCount(-1))
    }

    @Test
    fun identifiersAndDigestsAreStrict() {
        assertTrue(FileTransferRules.isValidIdentifier("transfer-1"))
        assertTrue(FileTransferRules.isValidIdentifier("A_b.c:d"))
        assertFalse(FileTransferRules.isValidIdentifier(""))
        assertFalse(FileTransferRules.isValidIdentifier("has space"))
        assertFalse(FileTransferRules.isValidIdentifier("a".repeat(129)))
        assertFalse(FileTransferRules.isValidIdentifier("ä"))
        assertTrue(FileTransferRules.isValidSha256(digest))
        assertFalse(FileTransferRules.isValidSha256("A".repeat(64)))
        assertFalse(FileTransferRules.isValidSha256("a".repeat(63)))
        assertFalse(FileTransferRules.isValidSha256("g".repeat(64)))
    }

    @Test
    fun fileNamesRejectTraversalAndUnsafeCharacters() {
        assertTrue(FileTransferRules.isValidFileName("photo.jpg"))
        assertTrue(FileTransferRules.isValidFileName("Urlaub 2026 – Foto.png"))
        assertFalse(FileTransferRules.isValidFileName(""))
        assertFalse(FileTransferRules.isValidFileName("   "))
        assertFalse(FileTransferRules.isValidFileName("."))
        assertFalse(FileTransferRules.isValidFileName(".."))
        assertFalse(FileTransferRules.isValidFileName(".hidden"))
        assertFalse(FileTransferRules.isValidFileName("../photo.jpg"))
        assertFalse(FileTransferRules.isValidFileName("dir/photo.jpg"))
        assertFalse(FileTransferRules.isValidFileName("dir\\photo.jpg"))
        assertFalse(FileTransferRules.isValidFileName("C:photo.jpg"))
        assertFalse(FileTransferRules.isValidFileName("bad\u0000name"))
        assertFalse(FileTransferRules.isValidFileName("a".repeat(256)))
    }

    @Test
    fun safeNamesNeverBecomePathsOrEscapeFolders() {
        val offered = FileTransferRules.safeOfferFileName("../böse.txt")
        assertFalse(offered.contains('/'))
        assertFalse(offered.startsWith("."))

        val local = FileTransferRules.safeLocalFileName("..\\..\\evil.bin")
        assertFalse(local.contains('/'))
        assertFalse(local.contains('\\'))
        assertFalse(local.startsWith("."))
        assertTrue(local.endsWith("evil.bin"))

        assertEquals("Datei", FileTransferRules.safeOfferFileName("   "))
        assertEquals("Datei", FileTransferRules.safeOfferFileName(null))
        assertEquals("versteckt", FileTransferRules.safeOfferFileName("  .versteckt  "))

        val longName = "ü".repeat(200) + ".txt"
        assertTrue(FileTransferRules.safeOfferFileName(longName).toByteArray(Charsets.UTF_8).size <= FileTransferRules.MAX_FILE_NAME_BYTES)
        assertTrue(FileTransferRules.safeLocalFileName(longName).toByteArray(Charsets.UTF_8).size <= FileTransferRules.MAX_FILE_NAME_BYTES)
    }

    @Test
    fun parseOfferAcceptsOnlyBoundedConsistentPayloads() {
        fun payload(): JSONObject = JSONObject()
            .put("transferId", "t-1")
            .put("fileName", "photo.jpg")
            .put("size", 40_000L)
            .put("chunks", 2)
            .put("sha256", digest)
            .put("signer", "a".repeat(64))
            .put("signature", "b".repeat(128))

        val offer = FileTransferRules.parseOffer(payload())
        assertNotNull(offer)
        assertEquals("t-1", offer!!.transferId)
        assertEquals(40_000L, offer.size)
        assertEquals(2, offer.chunks)
        assertEquals("a".repeat(64), offer.signer)
        assertNull(FileTransferRules.parseOffer(payload().put("signature", "")))
        assertNull(FileTransferRules.parseOffer(payload().remove("signer")))

        assertNull(FileTransferRules.parseOffer(payload().put("fileName", "../photo.jpg")))
        assertNull(FileTransferRules.parseOffer(payload().put("chunks", 1)))
        assertNull(FileTransferRules.parseOffer(payload().put("size", -1L)))
        assertNull(FileTransferRules.parseOffer(payload().put("size", 100L * 1024L * 1024L + 1)))
        assertNull(FileTransferRules.parseOffer(payload().put("sha256", "A".repeat(64))))
        assertNull(FileTransferRules.parseOffer(payload().put("transferId", "bad id")))
        assertNull(FileTransferRules.parseOffer(payload().put("size", "40000")))
        assertNull(FileTransferRules.parseOffer(payload().put("fileName", JSONObject.NULL)))
    }

    @Test
    fun canonicalChunkBase64RoundTripsAndRejectsMalformedInput() {
        val chunk = ByteArray(32 * 1024) { index -> (index % 251).toByte() }
        val encoded = Base64.getEncoder().encodeToString(chunk)
        val decoded = FileTransferRules.decodeCanonicalChunkBase64(encoded)
        assertNotNull(decoded)
        assertTrue(chunk.contentEquals(decoded!!))

        assertNull(FileTransferRules.decodeCanonicalChunkBase64(""))
        assertNull(FileTransferRules.decodeCanonicalChunkBase64("AB=="))
        assertNull(FileTransferRules.decodeCanonicalChunkBase64("AQI"))
        assertNull(FileTransferRules.decodeCanonicalChunkBase64("A=AA"))
        assertNull(FileTransferRules.decodeCanonicalChunkBase64("not base64!"))
        assertNull(FileTransferRules.decodeCanonicalChunkBase64("A".repeat(44 * 1024 + 4)))
        val oversized = Base64.getEncoder().encodeToString(ByteArray(32 * 1024 + 1))
        assertNull(FileTransferRules.decodeCanonicalChunkBase64(oversized))
    }

    @Test
    fun formatSizeUsesGermanDecimalFormat() {
        assertEquals("0 Bytes", FileTransferRules.formatSize(0))
        assertEquals("1023 Bytes", FileTransferRules.formatSize(1023))
        assertEquals("1,0 KB", FileTransferRules.formatSize(1024))
        assertEquals("1,5 KB", FileTransferRules.formatSize(1536))
        assertEquals("100,0 MB", FileTransferRules.formatSize(100L * 1024L * 1024L))
    }

    @Test
    fun nonCollidingFileAppendsSuffixAndKeepsNameBounded() {
        val directory = Files.createTempDirectory("ecosys-file-rules").toFile()
        try {
            val first = FileTransferRules.nonCollidingFile(directory, "photo.jpg")
            assertEquals("photo.jpg", first.name)
            assertTrue(first.createNewFile())
            val second = FileTransferRules.nonCollidingFile(directory, "photo.jpg")
            assertEquals("photo (1).jpg", second.name)
            assertTrue(second.createNewFile())
            val third = FileTransferRules.nonCollidingFile(directory, "photo.jpg")
            assertEquals("photo (2).jpg", third.name)

            val noExt = FileTransferRules.nonCollidingFile(directory, "notes")
            assertTrue(noExt.createNewFile())
            assertEquals("notes (1)", FileTransferRules.nonCollidingFile(directory, "notes").name)

            val longBase = "x".repeat(255) + ".txt"
            val colliding = FileTransferRules.nonCollidingFile(directory, longBase)
            assertTrue(colliding.createNewFile())
            val next = FileTransferRules.nonCollidingFile(directory, longBase)
            assertTrue(next.name.toByteArray(Charsets.UTF_8).size <= FileTransferRules.MAX_FILE_NAME_BYTES)
            assertFalse(next.exists())
        } finally {
            directory.deleteRecursively()
        }
    }
}
