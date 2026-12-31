package com.tomologaming.ecosys

/** The two explicit transport paths a user can search and send over. */
enum class TransportPath(val label: String) {
    BLUETOOTH("Bluetooth"),
    NETWORK("Netzwerk")
}

/**
 * Common surface of the authenticated transports (Bluetooth RFCOMM and local
 * network TCP). Both share the same Rust Noise XX handshake, SAS approval and
 * encrypted frame path; callers use this interface to read session state and
 * send application payloads over the selected path only.
 */
interface EcosysTransport {
    val path: TransportPath
    val peerName: String?
    val authenticatedPeerDeviceId: String?
    val isConnected: Boolean
    val securityState: SecureSessionGate.State
    val canSendSecurePayload: Boolean
    fun startServer()
    fun sendSecurePayload(payload: ByteArray, outgoingTextId: String? = null): Boolean
    fun disconnect()
    fun close()
}
