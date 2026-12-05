package com.tomologaming.ecosys

/**
 * Fail-closed application-data gate for a Bluetooth transport.
 *
 * A transport connection is not an authenticated Ecosys session. The platform
 * adapter may advance this gate only after the Rust Noise XX core has verified
 * the remote static key or the user has approved the required SAS pairing.
 */
class SecureSessionGate {
    enum class State {
        DISCONNECTED,
        TRANSPORT_CONNECTED,
        HANDSHAKING,
        PAIRING_PENDING,
        AUTHORIZATION_GRANTED,
        AUTHENTICATED
    }

    @Volatile
    var state: State = State.DISCONNECTED
        private set

    @Volatile
    private var applicationFramesReady = false

    val canExchangeApplicationData: Boolean
        get() = state == State.AUTHENTICATED && applicationFramesReady

    @Synchronized
    fun onTransportConnected() {
        state = State.TRANSPORT_CONNECTED
    }

    @Synchronized
    fun onDisconnected() {
        applicationFramesReady = false
        state = State.DISCONNECTED
    }

    @Synchronized
    internal fun onNoiseHandshakeStarted() {
        check(state == State.TRANSPORT_CONNECTED) { "Transport is not connected" }
        state = State.HANDSHAKING
    }

    /** Called only after the Noise remote static key matches an existing pin. */
    @Synchronized
    internal fun onKnownPeerKeyMatched() {
        check(state == State.HANDSHAKING) { "Noise handshake is not active" }
        state = State.AUTHORIZATION_GRANTED
    }

    @Synchronized
    internal fun onPairingPending() {
        check(state == State.HANDSHAKING) { "Noise handshake is not complete" }
        state = State.PAIRING_PENDING
    }

    /** Called only after local user approval of the Noise-derived SAS. */
    @Synchronized
    internal fun onPairingApproved() {
        check(state == State.PAIRING_PENDING) { "Pairing is not pending" }
        state = State.AUTHORIZATION_GRANTED
    }

    /** The Rust Noise core may open app data only after handshake and authorization. */
    @Synchronized
    internal fun onAuthenticatedAfterNoiseCore() {
        check(state == State.AUTHORIZATION_GRANTED) {
            "A verified pinned key or explicit pairing approval is required"
        }
        state = State.AUTHENTICATED
        applicationFramesReady = false
    }

    /** Opens the data gate only after both authenticated RFCOMM frame directions are active. */
    @Synchronized
    internal fun onApplicationFramesReady() {
        check(state == State.AUTHENTICATED) { "Noise authentication is not complete" }
        applicationFramesReady = true
    }

    companion object {
        const val BLOCKED_REASON =
            "Sicherer Kanal nicht verfügbar: Noise-XX-Authentifizierung fehlt. Nutzdaten bleiben blockiert."
    }
}
