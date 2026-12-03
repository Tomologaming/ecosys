package com.tomologaming.ecosys

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import java.util.UUID
import kotlin.concurrent.thread

/**
 * Classic Bluetooth RFCOMM transport. A connected socket is not trusted until
 * the shared Rust Noise XX handshake and encrypted mutual pairing confirmation
 * complete. Application frames remain disabled in this milestone.
 */
class BluetoothTransport internal constructor(
    private val adapter: BluetoothAdapter,
    private val onState: (String) -> Unit,
    private val onConnected: (Boolean) -> Unit,
    private val noiseCore: NativeNoise?,
    private val noiseIdentity: NoiseIdentityMaterial?,
    private val identityStore: NoiseIdentityStore?,
    private val requestPairingApproval: (String) -> Boolean
) {
    companion object {
        val SERVICE_UUID: UUID = UUID.fromString("6e6f4d4f-0001-4d4f-4d4f-45434f595300")
    }

    @Volatile private var running = false
    private val sessionGate = SecureSessionGate()
    @Volatile private var socket: BluetoothSocket? = null
    @Volatile private var serverSocket: BluetoothServerSocket? = null
    @Volatile private var secureSession: NativeNoise.SecureSession? = null

    @Volatile var peerName: String? = null
        private set

    val isConnected: Boolean
        get() = socket?.isConnected == true

    val securityState: SecureSessionGate.State
        get() = sessionGate.state

    @SuppressLint("MissingPermission")
    fun startServer() {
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
        closeSession()
        runCatching { socket?.close() }
        socket = connected
        peerName = connected.remoteDevice.name ?: "Ecosys-Gerät"
        sessionGate.onTransportConnected()
        onConnected(true)
        onState("Bluetooth verbunden mit $peerName · starte Noise XX …")
        thread(name = "ecosys-noise-xx", isDaemon = true) {
            try {
                val core = checkNotNull(noiseCore) { "Rust Noise core is unavailable." }
                val identity = checkNotNull(noiseIdentity) { "Protected Noise identity is unavailable." }
                val store = checkNotNull(identityStore) { "Noise trust storage is unavailable." }
                val established = NoiseRfcommHandshake.run(
                    socket = connected,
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
                secureSession = established
                onState("Noise XX und verschlüsselte Gerätebestätigung erfolgreich · Nutzdaten bleiben bis zur Frame-Integration gesperrt")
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

    /**
     * Until the authenticated frame reader is implemented, consume and discard
     * post-handshake bytes. No JSON or plaintext application message is parsed.
     */
    private fun readLoop(connected: BluetoothSocket) {
        val scratch = ByteArray(4096)
        var warned = false
        try {
            val input = connected.inputStream
            while (running && connected.isConnected) {
                val count = input.read(scratch)
                if (count < 0) break
                if (count > 0 && !warned) {
                    warned = true
                    onState(SecureSessionGate.BLOCKED_REASON)
                }
            }
        } catch (t: Throwable) {
            if (running) onState("Verbindung beendet: ${t.message ?: t.javaClass.simpleName}")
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

    /** No application frame writer exists yet; never send legacy JSON. */
    fun send(@Suppress("UNUSED_PARAMETER") message: EcosysMessage): Boolean {
        onState(SecureSessionGate.BLOCKED_REASON)
        return false
    }

    private fun closeSession() {
        runCatching { secureSession?.close() }
        secureSession = null
    }

    fun disconnect() {
        sessionGate.onDisconnected()
        closeSession()
        runCatching { socket?.close() }
        socket = null
        peerName = null
        onConnected(false)
        if (running) onState("Verbindung getrennt")
    }

    fun close() {
        running = false
        runCatching { serverSocket?.close() }
        serverSocket = null
        disconnect()
    }
}
