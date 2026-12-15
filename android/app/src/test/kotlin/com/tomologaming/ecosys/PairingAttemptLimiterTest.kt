package com.tomologaming.ecosys

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PairingAttemptLimiterTest {
    @Test
    fun allowsFiveAttemptsThenBlocksUntilWindowExpires() {
        val peer = "test-peer-${System.nanoTime()}"
        val start = 1_000L

        repeat(5) { offset ->
            assertTrue(PairingAttemptLimiter.tryAcquire(peer, start + offset))
        }
        assertFalse(PairingAttemptLimiter.tryAcquire(peer, start + 5))
        assertTrue(PairingAttemptLimiter.tryAcquire(peer, start + 601_000))
    }

    @Test
    fun tracksPeersIndependently() {
        val suffix = System.nanoTime()
        val first = "first-$suffix"
        val second = "second-$suffix"

        repeat(5) { assertTrue(PairingAttemptLimiter.tryAcquire(first, 10_000L + it)) }
        assertFalse(PairingAttemptLimiter.tryAcquire(first, 10_010L))
        assertTrue(PairingAttemptLimiter.tryAcquire(second, 10_010L))
    }
}
