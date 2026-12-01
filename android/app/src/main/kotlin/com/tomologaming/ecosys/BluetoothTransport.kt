package com.tomologaming.ecosys

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import java.util.UUID
import kotlin.concurrent.thread

/**
 * Classic Bluetooth (RFCOMM) transport. This layer currently handles discovery
 * and socket lifecycle only. Legacy JSON application messages are deliberately
 * discarded until the Rust Noise XX session is integrated end to end.
 */
class BluetoothTransport(
    private val adapter: BluetoothAdapter,
    private val onState: (String) -> Unit,
    private val onConnected: (Boolean) -> Unit
) {
    companion object {
        val SERVICE_UUID: UUID = UUID.fromString("6e6f4d4f-0001-4d4f-4d4f-45434f595300")
        private const val MAX_LEGACY_LINE_BYTES = 64 * 1024
    }

    @Volatile private var running = false
    private val sessionGate = SecureSessionGate()
    @Volatile private var socket: BluetoothSocket? = null
    @Volatile private var serverSocket: BluetoothServerSocket? = null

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
                    attach(accepted)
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
                attach(client)
            } catch (t: Throwable) {
                sessionGate.onDisconnected()
                onState("Verbindung fehlgeschlagen: ${t.message ?: t.javaClass.simpleName}")
                onConnected(false)
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun attach(connected: BluetoothSocket) {
        runCatching { socket?.close() }
        socket = connected
        peerName = connected.remoteDevice.name ?: "Ecosys-Gerät"
        sessionGate.onTransportConnected()
        onConnected(true)
        onState("Bluetooth verbunden mit $peerName. ${SecureSessionGate.BLOCKED_REASON}")
        thread(name = "ecosys-bt-reader", isDaemon = true) { readLoop(connected) }
    }

    /**
     * Consume and discard legacy newline-delimited payloads. We deliberately do
     * not decode JSON or forward callbacks before the Rust Noise XX session is
     * integrated. The line counter is bounded so an untrusted peer cannot make
     * this reader accumulate an arbitrarily large string.
     */
    private fun readLoop(connected: BluetoothSocket) {
        var lineBytes = 0
        var warned = false
        val scratch = ByteArray(4096)
        try {
            val input = connected.inputStream
            while (running && connected.isConnected) {
                val count = input.read(scratch)
                if (count < 0) break
                for (index in 0 until count) {
                    val value = scratch[index].toInt() and 0xFF
                    if (value == '\n'.code) {
                        if (lineBytes > 0 && !warned) {
                            warned = true
                            onState(SecureSessionGate.BLOCKED_REASON)
                        }
                        lineBytes = 0
                    } else if (value != '\r'.code && value != 0) {
                        lineBytes = (lineBytes + 1).coerceAtMost(MAX_LEGACY_LINE_BYTES)
                    }
                }
            }
        } catch (t: Throwable) {
            if (running) onState("Verbindung beendet: ${t.message ?: t.javaClass.simpleName}")
        } finally {
            if (socket === connected) {
                socket = null
                peerName = null
                sessionGate.onDisconnected()
                onConnected(false)
            }
        }
    }

    /**
     * Legacy JSON is never sent. This method intentionally has no plaintext
     * fallback, even when a transport socket is connected.
     */
    fun send(@Suppress("UNUSED_PARAMETER") message: EcosysMessage): Boolean {
        onState(SecureSessionGate.BLOCKED_REASON)
        return false
    }

    fun disconnect() {
        sessionGate.onDisconnected()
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
