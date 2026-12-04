package com.tomologaming.ecosys

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SecureSessionGateTest {
    private fun authenticatedGate(): SecureSessionGate {
        val gate = SecureSessionGate()
        gate.onTransportConnected()
        gate.onNoiseHandshakeStarted()
        gate.onKnownPeerKeyMatched()
        gate.onAuthenticatedAfterNoiseCore()
        return gate
    }

    @Test
    fun `transport connection never authorizes application data`() {
        val gate = SecureSessionGate()
        assertFalse(gate.canExchangeApplicationData)
        assertEquals(SecureSessionGate.State.DISCONNECTED, gate.state)
        gate.onTransportConnected()
        assertEquals(SecureSessionGate.State.TRANSPORT_CONNECTED, gate.state)
        assertFalse(gate.canExchangeApplicationData)
    }

    @Test
    fun `Noise authentication alone does not open application data`() {
        val gate = authenticatedGate()
        assertEquals(SecureSessionGate.State.AUTHENTICATED, gate.state)
        assertFalse(gate.canExchangeApplicationData)

        gate.onApplicationFramesReady()
        assertTrue(gate.canExchangeApplicationData)

        gate.onDisconnected()
        assertFalse(gate.canExchangeApplicationData)
    }

    @Test
    fun `new peer requires explicit pairing approval and frame readiness`() {
        val gate = SecureSessionGate()
        gate.onTransportConnected()
        gate.onNoiseHandshakeStarted()
        gate.onPairingPending()
        assertTrue(runCatching { gate.onAuthenticatedAfterNoiseCore() }.isFailure)
        assertEquals(SecureSessionGate.State.PAIRING_PENDING, gate.state)
        assertFalse(gate.canExchangeApplicationData)

        gate.onPairingApproved()
        gate.onAuthenticatedAfterNoiseCore()
        assertFalse(gate.canExchangeApplicationData)
        gate.onApplicationFramesReady()
        assertTrue(gate.canExchangeApplicationData)
    }

    @Test
    fun `pairing cannot start before a completed handshake stage`() {
        val gate = SecureSessionGate()
        gate.onTransportConnected()
        assertTrue(runCatching { gate.onPairingPending() }.isFailure)
        assertFalse(gate.canExchangeApplicationData)
    }

    @Test
    fun `disconnect closes an authenticated frame channel`() {
        val gate = authenticatedGate()
        gate.onApplicationFramesReady()
        assertTrue(gate.canExchangeApplicationData)
        gate.onDisconnected()
        assertEquals(SecureSessionGate.State.DISCONNECTED, gate.state)
        assertFalse(gate.canExchangeApplicationData)
    }
}
