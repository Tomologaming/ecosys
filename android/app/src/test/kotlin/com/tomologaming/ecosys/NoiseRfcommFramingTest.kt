package com.tomologaming.ecosys

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class NoiseRfcommFramingTest {
    @Test
    fun `writes two byte big endian length and payload`() {
        val bytes = ByteArrayOutputStream()
        NoiseRfcommHandshake.writeMessage(DataOutputStream(bytes), byteArrayOf(0x11, 0x22, 0x33))

        assertArrayEquals(byteArrayOf(0, 3, 0x11, 0x22, 0x33), bytes.toByteArray())
    }

    @Test
    fun `reads fragmented stream envelope as one complete message`() {
        val encoded = byteArrayOf(0, 4, 1, 2, 3, 4)
        val input = DataInputStream(ByteArrayInputStream(encoded))

        assertArrayEquals(byteArrayOf(1, 2, 3, 4), NoiseRfcommHandshake.readMessage(input))
    }

    @Test
    fun `rejects zero length message`() {
        val result = runCatching {
            NoiseRfcommHandshake.readMessage(DataInputStream(ByteArrayInputStream(byteArrayOf(0, 0))))
        }

        assertTrue(result.isFailure)
    }

    @Test
    fun `rejects empty outbound message`() {
        val result = runCatching {
            NoiseRfcommHandshake.writeMessage(DataOutputStream(ByteArrayOutputStream()), ByteArray(0))
        }

        assertTrue(result.isFailure)
    }

    @Test
    fun `accepts maximum unsigned short length prefix`() {
        val payload = ByteArray(65_535) { 0x5A.toByte() }
        val encoded = ByteArrayOutputStream()
        NoiseRfcommHandshake.writeMessage(DataOutputStream(encoded), payload)
        val decoded = NoiseRfcommHandshake.readMessage(DataInputStream(ByteArrayInputStream(encoded.toByteArray())))

        assertEquals(payload.size, decoded.size)
        assertArrayEquals(payload, decoded)
    }
}
