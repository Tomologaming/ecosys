package com.tomologaming.ecosys

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import java.io.DataInputStream
import java.io.DataOutputStream
import java.util.UUID
import kotlin.concurrent.thread

/**
 * Classic Bluetooth RFCOMM transport. A connected socket is not trusted until
 * the shared Rust Noise XX handshake and encrypted mutual pairing confirmation
 * complete. Application payloads are exposed only after Rust frame authentication.
 */
class BluetoothTransport internal constructor(
    private val adapter: BluetoothAdapter,
    private val onState: (String) -> Unit,
    private val onConnected: (Boolean) -> Unit,
    private val noiseCore: NativeNoise?,
    private val noiseIdentity: NoiseIdentityMaterial?,
    private val identityStore: NoiseIdentityStore?,
    private val requestPairingApproval: (String) -> Boolean,
    private val onMessageReceived: (ByteArray) -> Unit = {},
    private val onPeerAuthenticated: (String) -> Unit = {}
) : EcosysTransport {
    companion object {
        val SERVICE_UUID: UUID = UUID.fromString("6e6f4d4f-0001-4d4f-4d4f-45434f595300")
    }

    @Volatile private var running = false
    private val sessionGate = SecureSessionGate()
    @Volatile private var socket: BluetoothSocket? = null
    @Volatile private var serverSocket: BluetoothServerSocket? = null
    @Volatile private var secureSession: NativeNoise.SecureSession? = null
    private val writeLock = Any()

    override val path: TransportPath = TransportPath.BLUETOOTH

    @Volatile override var peerName: String? = null
        private set

    /** Noise-bound `noise-...` ID of the authenticated peer; cleared when the session ends. */
    @Volatile override var authenticatedPeerDeviceId: String? = null
        private set

    /** Confirmed Noise static public key of the authenticated peer; cleared on disconnect. */
    @Volatile override var authenticatedPeerStaticKey: ByteArray? = null
        private set

    @Volatile private var peerRfcommAddress: String? = null

    override val lastUsedAddress: String?
        get() = peerRfcommAddress?.let { "rfcomm:$it" }

    override val isConnected: Boolean
        get() = socket?.isConnected == true

    override val securityState: SecureSessionGate.State
        get() = sessionGate.state

    override val canSendSecurePayload: Boolean
        get() = sessionGate.canExchangeApplicationData && secureSession != null && isConnected

    @SuppressLint("MissingPermission")
    override fun startServer() {
        if (running) return
        running = true
        thread(name = "ecosys-bt-server", isDaemon = true) {
            while (running) {
                var server: BluetoothServerSocket? = null
                try {
                    server = adapter.listenUsingRfcommWithServiceRecord("Ecosys", SERVICE_UUID)
                    serverSocket = server
                    if (!isConnected) onState("Warte auf Ecosys-Verbindung …")
                    val accepted = server.accept()
                    attach(accepted, initiator = false)
                } catch (t: Throwable) {
                    if (running) {
                        onState("Bluetooth-Server: ${t.message ?: t.javaClass.simpleName}")
                        runCatching { Thread.sleep(1200) }
                    }
                } finally {
                    runCatching { server?.close() }
                    serverSocket = null
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun connect(device: BluetoothDevice) {
        thread(name = "ecosys-bt-client", isDaemon = true) {
            try {
                adapter.cancelDiscovery()
                onState("Verbinde mit ${device.name ?: "Gerät"} …")
                val client = device.createRfcommSocketToServiceRecord(SERVICE_UUID)
                client.connect()
                attach(client, initiator = true)
            } catch (t: Throwable) {
                sessionGate.onDisconnected()
                onState("Verbindung fehlgeschlagen: ${t.message ?: t.javaClass.simpleName}")
                onConnected(false)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun attach(connected: BluetoothSocket, initiator: Boolean) {
        val peerAddress = connected.remoteDevice.address
        if (!PairingAttemptLimiter.tryAcquire(peerAddress)) {
            runCatching { connected.close() }
            onState("Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten.")
            onConnected(false)
            return
        }
        closeSession()
        runCatching { socket?.close() }
        socket = connected
        peerRfcommAddress = connected.remoteDevice.address
        peerName = connected.remoteDevice.name ?: "Ecosys-Gerät"
        sessionGate.onTransportConnected()
        onConnected(true)
        onState("Bluetooth verbunden mit $peerName · starte Noise XX …")
        thread(name = "ecosys-noise-xx", isDaemon = true) {
            try {
                val core = checkNotNull(noiseCore) { "Rust Noise core is unavailable." }
                val identity = checkNotNull(noiseIdentity) { "Protected Noise identity is unavailable." }
                val store = checkNotNull(identityStore) { "Noise trust storage is unavailable." }
                val established = NoiseRfcommHandshake.runStream(
                    rawInput = connected.inputStream,
                    rawOutput = connected.outputStream,
                    closeTransport = { runCatching { connected.close() } },
                    initiator = initiator,
                    core = core,
                    identity = identity,
                    identityStore = store,
                    gate = sessionGate,
                    requestApproval = requestPairingApproval
                )
                if (socket !== connected || !connected.isConnected) {
                    established.close()
                    return@thread
                }
                val peerId = core.deviceIdFromStaticKey(established.remoteStaticKey())
                    ?: throw IllegalStateException("Authenticated peer device ID is unavailable.")
                secureSession = established
                authenticatedPeerDeviceId = peerId
                authenticatedPeerStaticKey = established.remoteStaticKey().copyOf()
                sessionGate.onApplicationFramesReady()
                // Runs only after the frame gate is open, so an allowlisted peer can announce
                // clipboard.state immediately through the authenticated send path.
                onPeerAuthenticated(peerId)
                onState("Noise XX authentifiziert · verschlüsselte RFCOMM-Frames bereit")
                readLoop(connected)
            } catch (t: Throwable) {
                if (socket === connected) {
                    onState("Sicheres Pairing fehlgeschlagen: ${t.message ?: t.javaClass.simpleName}")
                    runCatching { connected.close() }
                    socket = null
                    peerName = null
                    closeSession()
                    sessionGate.onDisconnected()
                    onConnected(false)
                }
            }
        }
    }

    /** Reads bounded RFCOMM envelopes and dispatches plaintext only after Rust frame authentication. */
    private fun readLoop(connected: BluetoothSocket) {
        try {
            val input = DataInputStream(connected.inputStream)
            while (running && connected.isConnected) {
                val length = input.readUnsignedShort()
                require(length in 1..65_535) { "RFCOMM frame length is invalid." }
                val encoded = ByteArray(length)
                input.readFully(encoded)
                try {
                    val session = checkNotNull(secureSession) { "Authenticated Noise session is unavailable." }
                    val plaintext = session.decryptFrame(encoded)
                    try {
                        check(session.validateMessage(plaintext)) {
                            "Authenticated ecosys/1 message is invalid or its sender does not match the Noise peer."
                        }
                        // Only schema-valid messages bound to the authenticated Noise peer reach the app.
                        onMessageReceived(plaintext)
                    } finally {
                        plaintext.fill(0)
                    }
                } finally {
                    encoded.fill(0)
                }
            }
        } catch (t: Throwable) {
            if (running) onState("Sicherer RFCOMM-Empfang beendet: ${t.message ?: t.javaClass.simpleName}")
        } finally {
            if (socket === connected) {
                socket = null
                peerName = null
                closeSession()
                sessionGate.onDisconnected()
                onConnected(false)
            }
        }
    }

    /** Legacy message objects are deliberately rejected until the validated app protocol is connected. */
    fun send(@Suppress("UNUSED_PARAMETER") message: EcosysMessage): Boolean {
        onState(SecureSessionGate.BLOCKED_REASON)
        return false
    }

    /** Sends one opaque protocol payload through the authorized Rust Noise frame API. */
    override fun sendSecurePayload(payload: ByteArray, outgoingTextId: String?): Boolean {
        if (!sessionGate.canExchangeApplicationData) {
            onState(SecureSessionGate.BLOCKED_REASON)
            return false
        }
        val session = secureSession ?: return false
        // Encrypt, register and write under one lock so Noise nonce order matches wire order.
        synchronized(writeLock) {
            if (!sessionGate.canExchangeApplicationData) {
                onState(SecureSessionGate.BLOCKED_REASON)
                return false
            }
            val encrypted = try {
                session.encryptFrame(payload)
            } catch (error: Throwable) {
                onState("Sichere Verschlüsselung fehlgeschlagen: ${error.message ?: error.javaClass.simpleName}")
                disconnect()
                return false
            }
            try {
                val current = socket ?: throw IllegalStateException("RFCOMM socket is closed.")
                // Register before the peer can reply; a failed write closes the session and clears the ledger.
                if (outgoingTextId != null) session.recordOutgoingText(outgoingTextId)
                NoiseRfcommHandshake.writeMessage(DataOutputStream(current.outputStream), encrypted)
                return true
            } catch (error: Throwable) {
                onState("Sicherer RFCOMM-Versand fehlgeschlagen: ${error.message ?: error.javaClass.simpleName}")
                disconnect()
                return false
            } finally {
                encrypted.fill(0)
            }
        }
    }

    private fun closeSession() {
        authenticatedPeerDeviceId = null
        authenticatedPeerStaticKey = null
        peerRfcommAddress = null
        runCatching { secureSession?.close() }
        secureSession = null
    }

    override fun disconnect() {
        sessionGate.onDisconnected()
        closeSession()
        runCatching { socket?.close() }
        socket = null
        peerName = null
        onConnected(false)
        if (running) onState("Verbindung getrennt")
    }

    override fun close() {
        running = false
        runCatching { serverSocket?.close() }
        serverSocket = null
        disconnect()
    }
}
