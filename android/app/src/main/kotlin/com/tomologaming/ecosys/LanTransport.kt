package com.tomologaming.ecosys

import android.os.Build
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.InputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/** Metadata returned by the unauthenticated LAN discovery exchange. */
data class LanDevice(
    val host: String,
    val port: Int,
    val name: String,
    val platform: String
) {
    val id: String get() = "$host:$port"
}

/**
 * WLAN/LAN fast path constants and pure parsers, wire-compatible with the
 * Windows and iOS clients. Discovery only reveals display name, platform and
 * port inside the local network; it never authorizes a transfer. Every real
 * connection runs the unchanged Noise XX handshake and SAS approval.
 */
object LanDiscovery {
    const val PORT = 53318
    private const val SERVICE = "ecosys-lan"
    private const val VERSION = 1
    private const val MAX_PROBE_RESPONSE_BYTES = 16 * 1024
    private const val MAX_CONCURRENT_PROBES = 48
    private const val PROBE_TIMEOUT_MS = 450
    private val REQUEST = "GET /ecosys/info HTTP/1.0\r\nHost: ecosys.local\r\nUser-Agent: Ecosys-LAN/1\r\n\r\n"
        .toByteArray(Charsets.US_ASCII)

    fun sanitizeName(raw: String?): String {
        val cleaned = raw
            ?.filter { !it.isISOControl() }
            ?.trim()
            .orEmpty()
        if (cleaned.isEmpty()) return "Ecosys-Gerät"
        val builder = StringBuilder()
        for (character in cleaned) {
            if (builder.length >= 64) break
            builder.append(character)
        }
        return builder.toString().ifEmpty { "Ecosys-Gerät" }
    }

    fun localDisplayName(): String = sanitizeName(Build.MODEL)

    fun infoBody(port: Int = PORT, name: String = localDisplayName(), platform: String = "android"): ByteArray {
        val objectValue = JSONObject()
        objectValue.put("service", SERVICE)
        objectValue.put("version", VERSION)
        objectValue.put("name", sanitizeName(name))
        objectValue.put("platform", sanitizeName(platform))
        objectValue.put("port", port)
        return objectValue.toString().toByteArray(Charsets.UTF_8)
    }

    fun infoResponse(port: Int = PORT, name: String = localDisplayName()): ByteArray {
        val body = infoBody(port, name)
        val header = "HTTP/1.0 200 OK\r\nContent-Type: application/json; charset=utf-8\r\n" +
            "Content-Length: ${body.size}\r\nConnection: close\r\n\r\n"
        return header.toByteArray(Charsets.US_ASCII) + body
    }

    /**
     * Parses a complete HTTP-style discovery response. Returns null for
     * malformed, truncated, wrong-service or out-of-range answers; such
     * responses are discarded and never reach the device list.
     */
    fun parseInfoResponse(text: String, host: String): LanDevice? {
        val separator = text.indexOf("\r\n\r\n")
        if (separator < 0) return null
        val header = text.substring(0, separator)
        val lines = header.split("\r\n")
        val status = lines.firstOrNull() ?: return null
        if (!status.startsWith("HTTP/1.") || !status.contains(" 200")) return null
        var contentLength: Int? = null
        for (line in lines.drop(1)) {
            val parts = line.split(":", limit = 2)
            if (parts.size != 2) continue
            if (!parts[0].trim().equals("Content-Length", ignoreCase = true)) continue
            contentLength = parts[1].trim().toIntOrNull() ?: return null
        }
        val body = text.substring(separator + 4)
        if (contentLength != null) {
            if (contentLength < 0 || contentLength > MAX_PROBE_RESPONSE_BYTES) return null
            if (body.toByteArray(Charsets.UTF_8).size < contentLength) return null
        }
        if (body.isBlank() || body.length > MAX_PROBE_RESPONSE_BYTES) return null
        val json = try {
            JSONObject(body)
        } catch (_: Exception) {
            return null
        }
        if (json.optString("service") != SERVICE) return null
        if (json.optInt("version", -1) != VERSION) return null
        val port = json.optInt("port", -1)
        if (port !in 1..65535) return null
        val name = sanitizeName(json.optString("name", "Ecosys-Gerät"))
        val platform = sanitizeName(json.optString("platform", "unbekannt"))
        return LanDevice(host = host, port = port, name = name, platform = platform)
    }

    /**
     * Enumerates the local IPv4 /24 around each preferred interface address
     * (Wi-Fi/Ethernet first). At most 254 hosts per subnet and 508 overall.
     * Loopback, link-local, VPN and cellular interfaces are skipped.
     */
    fun localSubnetHosts(): List<String> {
        val candidates = ArrayList<SubnetCandidate>()
        val interfaces = try {
            NetworkInterface.getNetworkInterfaces()?.toList().orEmpty()
        } catch (_: Exception) {
            emptyList()
        }
        for (networkInterface in interfaces) {
            try {
                if (!networkInterface.isUp || networkInterface.isLoopback) continue
                val name = networkInterface.name.lowercase()
                if (name.startsWith("tun") || name.startsWith("ppp") || name.startsWith("rmnet") ||
                    name.startsWith("ccmni") || name.startsWith("dummy")
                ) continue
                val preferred = name.startsWith("wlan") || name.startsWith("wifi") ||
                    name.startsWith("eth") || name.startsWith("en")
                for (interfaceAddress in networkInterface.interfaceAddresses) {
                    val address = interfaceAddress.address
                    if (address == null || !address.isIPv4AddressCompatible()) continue
                    val bytes = address.address
                    if (bytes.size != 4) continue
                    if (bytes[0] == 127.toByte() || (bytes[0] == 169.toByte() && bytes[1] == 254.toByte())) continue
                    val ip = ((bytes[0].toInt() and 0xFF) shl 24) or
                        ((bytes[1].toInt() and 0xFF) shl 16) or
                        ((bytes[2].toInt() and 0xFF) shl 8) or
                        (bytes[3].toInt() and 0xFF)
                    candidates.add(SubnetCandidate(if (preferred) 0 else 1, ip))
                }
            } catch (_: Exception) {
                // A single unreadable interface must not abort discovery.
            }
        }
        val ordered = candidates.sortedBy { it.priority }
        val preferredCandidates = ordered.filter { it.priority == 0 }
        val chosen = if (preferredCandidates.isNotEmpty()) preferredCandidates else ordered
        val hosts = ArrayList<String>()
        val seen = HashSet<Int>()
        for (candidate in chosen.take(2)) {
            val base = candidate.address and 0xFFFFFF00.toInt()
            if (base == 0) continue
            for (offset in 1..254) {
                val address = base + offset
                if (address == candidate.address) continue
                if (!seen.add(address)) continue
                hosts.add(
                    "${(address ushr 24) and 0xFF}.${(address ushr 16) and 0xFF}." +
                        "${(address ushr 8) and 0xFF}.${address and 0xFF}"
                )
                if (hosts.size >= 508) return hosts
            }
        }
        return hosts
    }

    private data class SubnetCandidate(val priority: Int, val address: Int)

    private fun InetAddress.isIPv4AddressCompatible(): Boolean =
        address.size == 4 && !isLoopbackAddress && !isLinkLocalAddress

    /** Probes the local subnet in the background and posts the result via the callback. */
    fun scan(
        port: Int = PORT,
        timeoutMs: Int = PROBE_TIMEOUT_MS,
        onComplete: (List<LanDevice>) -> Unit
    ) {
        thread(name = "ecosys-lan-discovery", isDaemon = true) {
            val hosts = localSubnetHosts()
            val found = LinkedHashMap<String, LanDevice>()
            if (hosts.isNotEmpty()) {
                val pool = Executors.newFixedThreadPool(MAX_CONCURRENT_PROBES)
                val latch = CountDownLatch(hosts.size)
                for (host in hosts) {
                    pool.execute {
                        try {
                            val device = probe(host, port, timeoutMs)
                            if (device != null) {
                                synchronized(found) { found[device.id] = device }
                            }
                        } catch (_: Exception) {
                            // Unreachable hosts and malformed answers are ignored.
                        } finally {
                            latch.countDown()
                        }
                    }
                }
                try {
                    latch.await(30, TimeUnit.SECONDS)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                } finally {
                    pool.shutdownNow()
                }
            }
            val result = synchronized(found) {
                found.values.sortedBy { it.name.lowercase() }
            }
            onComplete(result)
        }
    }

    private fun probe(host: String, port: Int, timeoutMs: Int): LanDevice? {
        val address = InetAddress.getByName(host)
        if (!address.isIPv4AddressCompatible()) return null
        Socket().use { socket ->
            socket.connect(InetSocketAddress(address, port), timeoutMs)
            socket.soTimeout = timeoutMs
            socket.getOutputStream().apply {
                write(REQUEST)
                flush()
            }
            val input = socket.getInputStream()
            val buffer = ByteArrayOutputStream()
            val chunk = ByteArray(2048)
            var total = 0
            while (total < MAX_PROBE_RESPONSE_BYTES) {
                val read = try {
                    input.read(chunk)
                } catch (_: SocketTimeoutException) {
                    -1
                }
                if (read <= 0) break
                buffer.write(chunk, 0, read)
                total += read
                val text = buffer.toByteArray().toString(Charsets.UTF_8)
                parseInfoResponse(text, host)?.let { return it }
                if (text.contains("\r\n\r\n")) {
                    val separator = text.indexOf("\r\n\r\n")
                    val header = text.substring(0, separator)
                    val length = header.split("\r\n")
                        .firstOrNull { it.startsWith("Content-Length:", ignoreCase = true) }
                        ?.substringAfter(":")
                        ?.trim()
                        ?.toIntOrNull()
                    if (length != null && text.substring(separator + 4).toByteArray(Charsets.UTF_8).size >= length) {
                        return null
                    }
                }
            }
            return null
        }
    }
}

/**
 * Local network transport (TCP port 53318). The listener answers unauthenticated
 * discovery probes and hands every other connection to the unchanged Noise XX /
 * SAS flow. After the handshake, application frames use the same 2-byte
 * big-endian length envelope as the RFCOMM path and are authenticated by the
 * shared Rust Noise session. There is no plaintext fallback.
 */
internal class LanTransport(
    private val onState: (String) -> Unit,
    private val onConnected: (Boolean) -> Unit,
    private val noiseCore: NativeNoise?,
    private val noiseIdentity: NoiseIdentityMaterial?,
    private val identityStore: NoiseIdentityStore?,
    private val requestPairingApproval: (String) -> Boolean,
    private val onMessageReceived: (ByteArray) -> Unit = {},
    private val onPeerAuthenticated: (String) -> Unit = {}
) : EcosysTransport {
    override val path: TransportPath = TransportPath.NETWORK

    @Volatile private var running = false
    private val sessionGate = SecureSessionGate()
    @Volatile private var socket: Socket? = null
    @Volatile private var serverSocket: ServerSocket? = null
    @Volatile private var secureSession: NativeNoise.SecureSession? = null
    private val writeLock = Any()

    @Volatile override var peerName: String? = null
        private set

    /** Noise-bound `noise-...` ID of the authenticated peer; cleared when the session ends. */
    @Volatile override var authenticatedPeerDeviceId: String? = null
        private set

    /** Confirmed Noise static public key of the authenticated peer; cleared on disconnect. */
    @Volatile override var authenticatedPeerStaticKey: ByteArray? = null
        private set

    @Volatile private var peerLanAddress: String? = null

    override val lastUsedAddress: String?
        get() = peerLanAddress

    override val isConnected: Boolean
        get() = socket?.let { it.isConnected && !it.isClosed } == true

    override val securityState: SecureSessionGate.State
        get() = sessionGate.state

    override val canSendSecurePayload: Boolean
        get() = sessionGate.canExchangeApplicationData && secureSession != null && isConnected

    override fun startServer() {
        if (running) return
        running = true
        thread(name = "ecosys-lan-server", isDaemon = true) {
            while (running) {
                var server: ServerSocket? = null
                try {
                    server = ServerSocket().apply {
                        reuseAddress = true
                        bind(InetSocketAddress(LanDiscovery.PORT))
                    }
                    serverSocket = server
                    if (!isConnected) onState("Warte auf Ecosys-Verbindung im Netzwerk …")
                    val accepted = server.accept()
                    if (isConnected) {
                        runCatching { accepted.close() }
                        continue
                    }
                    thread(name = "ecosys-lan-accept", isDaemon = true) {
                        classifyAndAttach(accepted)
                    }
                } catch (t: Throwable) {
                    if (running) {
                        onState("Netzwerk-Server: ${t.message ?: t.javaClass.simpleName}")
                        runCatching { Thread.sleep(1200) }
                    }
                } finally {
                    runCatching { server?.close() }
                    serverSocket = null
                }
            }
        }
    }

    /**
     * Distinguishes the HTTP-style discovery probe (first byte 'G') from a
     * Noise handshake (first byte 0x00). Probes only receive the public info
     * document; every other connection starts the authenticated Noise flow.
     */
    private fun classifyAndAttach(accepted: Socket) {
        var buffered: BufferedInputStream? = null
        try {
            accepted.soTimeout = 1500
            val input = BufferedInputStream(accepted.getInputStream())
            buffered = input
            input.mark(2048)
            val first = input.read()
            if (first < 0) {
                runCatching { accepted.close() }
                return
            }
            if (first == 'G'.code) {
                val request = ByteArrayOutputStream()
                request.write(first)
                val chunk = ByteArray(256)
                while (request.size() < 1024) {
                    if (request.toByteArray().toString(Charsets.US_ASCII).contains("\r\n\r\n")) break
                    val read = input.read(chunk)
                    if (read <= 0) break
                    request.write(chunk, 0, read)
                }
                val response = LanDiscovery.infoResponse()
                runCatching {
                    accepted.getOutputStream().apply {
                        write(response)
                        flush()
                    }
                }
                runCatching { accepted.close() }
                return
            }
            input.reset()
            accepted.soTimeout = 0
            attach(accepted, initiator = false, displayName = null, bufferedInput = input)
        } catch (t: Throwable) {
            runCatching { accepted.close() }
            if (buffered == null) onState("Netzwerk-Verbindung fehlgeschlagen: ${t.message ?: t.javaClass.simpleName}")
        }
    }

    fun connect(device: LanDevice) {
        thread(name = "ecosys-lan-client", isDaemon = true) {
            try {
                onState("Verbinde per Netzwerk mit ${device.name} …")
                val client = Socket()
                client.tcpNoDelay = true
                client.connect(InetSocketAddress(device.host, device.port), 8000)
                attach(client, initiator = true, displayName = device.name, bufferedInput = null)
            } catch (t: Throwable) {
                sessionGate.onDisconnected()
                onState("Netzwerk-Verbindung fehlgeschlagen: ${t.message ?: t.javaClass.simpleName}")
                onConnected(false)
            }
        }
    }

    private fun attach(
        connected: Socket,
        initiator: Boolean,
        displayName: String?,
        bufferedInput: BufferedInputStream?
    ) {
        val host = connected.inetAddress?.hostAddress ?: connected.remoteSocketAddress.toString()
        val peerKey = "lan:$host:${connected.port}"
        if (!PairingAttemptLimiter.tryAcquire(peerKey)) {
            runCatching { connected.close() }
            onState("Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten.")
            onConnected(false)
            return
        }
        closeSession()
        runCatching { socket?.close() }
        socket = connected
        val peerPort = if (initiator) connected.port else LanDiscovery.PORT
        peerLanAddress = "lan:$host:$peerPort"
        peerName = displayName ?: "Ecosys-Gerät"
        val input: InputStream = bufferedInput ?: BufferedInputStream(connected.getInputStream())
        val output = connected.getOutputStream()
        sessionGate.onTransportConnected()
        onConnected(true)
        onState("Netzwerk verbunden mit $peerName · starte Noise XX …")
        thread(name = "ecosys-lan-noise-xx", isDaemon = true) {
            try {
                val core = checkNotNull(noiseCore) { "Rust Noise core is unavailable." }
                val identity = checkNotNull(noiseIdentity) { "Protected Noise identity is unavailable." }
                val store = checkNotNull(identityStore) { "Noise trust storage is unavailable." }
                val established = NoiseRfcommHandshake.runStream(
                    rawInput = input,
                    rawOutput = output,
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
                onPeerAuthenticated(peerId)
                onState("Noise XX authentifiziert · verschlüsselte Netzwerk-Frames bereit")
                readLoop(connected, input)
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

    /** Reads bounded LAN frames and dispatches plaintext only after Rust frame authentication. */
    private fun readLoop(connected: Socket, input: InputStream) {
        try {
            val dataInput = DataInputStream(input)
            while (running && connected.isConnected && !connected.isClosed) {
                val length = dataInput.readUnsignedShort()
                require(length in 1..65_535) { "Netzwerk frame length is invalid." }
                val encoded = ByteArray(length)
                dataInput.readFully(encoded)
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
            if (running) onState("Sicherer Netzwerk-Empfang beendet: ${t.message ?: t.javaClass.simpleName}")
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
                val current = socket ?: throw IllegalStateException("Netzwerk-Socket ist geschlossen.")
                if (outgoingTextId != null) session.recordOutgoingText(outgoingTextId)
                NoiseRfcommHandshake.writeMessage(DataOutputStream(current.getOutputStream()), encrypted)
                return true
            } catch (error: Throwable) {
                onState("Sicherer Netzwerk-Versand fehlgeschlagen: ${error.message ?: error.javaClass.simpleName}")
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
        peerLanAddress = null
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
