package com.tomologaming.ecosys

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SecureSessionGateTest {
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
    fun `known peer requires completed handshake and matching pinned key`() {
        val gate = SecureSessionGate()
        gate.onTransportConnected()
        gate.onNoiseHandshakeStarted()

        assertFalse(gate.canExchangeApplicationData)
        gate.onKnownPeerKeyMatched()
        assertEquals(SecureSessionGate.State.AUTHORIZATION_GRANTED, gate.state)
        assertFalse(gate.canExchangeApplicationData)

        gate.onAuthenticatedAfterNoiseCore()
        assertEquals(SecureSessionGate.State.AUTHENTICATED, gate.state)
        assertTrue(gate.canExchangeApplicationData)
    }

    @Test
    fun `new peer requires explicit pairing approval before authentication`() {
        val gate = SecureSessionGate()
        gate.onTransportConnected()
        gate.onNoiseHandshakeStarted()
        gate.onPairingPending()

        val rejected = runCatching { gate.onAuthenticatedAfterNoiseCore() }
        assertTrue(rejected.isFailure)
        assertEquals(SecureSessionGate.State.PAIRING_PENDING, gate.state)
        assertFalse(gate.canExchangeApplicationData)

        gate.onPairingApproved()
        assertEquals(SecureSessionGate.State.AUTHORIZATION_GRANTED, gate.state)
        assertFalse(gate.canExchangeApplicationData)

        gate.onAuthenticatedAfterNoiseCore()
        assertTrue(gate.canExchangeApplicationData)
    }

    @Test
    fun `pairing cannot start before a completed handshake stage`() {
        val gate = SecureSessionGate()
        gate.onTransportConnected()

        val rejected = runCatching { gate.onPairingPending() }
        assertTrue(rejected.isFailure)
        assertFalse(gate.canExchangeApplicationData)
    }

    @Test
    fun `disconnect closes an authenticated session state`() {
        val gate = SecureSessionGate()
        gate.onTransportConnected()
        gate.onNoiseHandshakeStarted()
        gate.onKnownPeerKeyMatched()
        gate.onAuthenticatedAfterNoiseCore()
        assertTrue(gate.canExchangeApplicationData)

        gate.onDisconnected()

        assertEquals(SecureSessionGate.State.DISCONNECTED, gate.state)
        assertFalse(gate.canExchangeApplicationData)
    }
}
