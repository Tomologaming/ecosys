package com.tomologaming.ecosys

import android.Manifest
import android.annotation.SuppressLint
import android.app.AlertDialog
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Build
import android.os.Bundle
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.json.JSONObject

class MainActivity : ComponentActivity() {

    private lateinit var statusText: TextView
    private lateinit var statusDot: View
    private lateinit var deviceCountText: TextView
    private lateinit var devicesContainer: LinearLayout
    private lateinit var connectionTitle: TextView
    private lateinit var connectionDetail: TextView
    private lateinit var activityText: TextView
    private lateinit var deviceIdText: TextView
    private lateinit var noiseCoreDetail: TextView
    private lateinit var scanButton: Button
    private lateinit var sendButton: Button
    private lateinit var disconnectButton: Button
    private lateinit var clipboardDetail: TextView
    private lateinit var clipboardToggle: Button
    private lateinit var clipboardSendButton: Button
    private lateinit var knownPeersDetail: TextView
    private lateinit var knownPeersContainer: LinearLayout

    private lateinit var prefs: SharedPreferences
    private var transport: BluetoothTransport? = null
    private var identity: DeviceIdentity? = null
    private var nativeNoise: NativeNoise? = null
    private var noiseIdentityStore: NoiseIdentityStore? = null
    private var noiseIdentity: NoiseIdentityMaterial? = null
    private val knownPeers = KnownPeers()
        private val knownDevices = LinkedHashMap<String, BluetoothDevice>()
    private val log = ArrayDeque<String>()
    private var receiverRegistered = false
    private var hasScanned = false

    private val permissionsLauncher =
        registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { result ->
            if (result.values.all { it }) {
                startBluetooth()
            } else {
                setStatus("Bluetooth-Berechtigungen fehlen")
            }
        }

    private val enableBluetoothLauncher =
        registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            startBluetooth()
        }

    private val discoveryReceiver = object : BroadcastReceiver() {
        @SuppressLint("MissingPermission")
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                BluetoothDevice.ACTION_FOUND -> {
                    val device = intent.getParcelableExtraCompat<BluetoothDevice>(BluetoothDevice.EXTRA_DEVICE)
                        ?: return
                    val address = device.address ?: return
                    if (knownDevices.containsKey(address)) return
                    knownDevices[address] = device
                    rebuildDeviceList()
                    deviceCountText.text = "${knownDevices.size} Gerät${if (knownDevices.size == 1) "" else "e"} gefunden"
                }

                BluetoothAdapter.ACTION_DISCOVERY_STARTED -> {
                    hasScanned = true
                    scanButton.isEnabled = false
                    scanButton.text = "Suche …"
                    setStatus("Suche nach Geräten in der Nähe …")
                }

                BluetoothAdapter.ACTION_DISCOVERY_FINISHED -> {
                    scanButton.isEnabled = true
                    scanButton.text = "Suchen"
                    setStatus(
                        if (knownDevices.isEmpty()) "Keine Geräte gefunden"
                        else "${knownDevices.size} Gerät${if (knownDevices.size == 1) "" else "e"} gefunden"
                    )
                }

                BluetoothAdapter.ACTION_STATE_CHANGED -> {
                    if (intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1) == BluetoothAdapter.STATE_ON) {
                        startBluetooth()
                    } else {
                        setStatus("Bluetooth ist ausgeschaltet")
                    }
                }
            }
        }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        knownPeers.load(prefs.getString(PEERS_KEY, null))
        buildUi()

        identity = runCatching { DeviceIdentity() }.getOrNull()
        deviceIdText.text = identity?.deviceId?.let(::shortId) ?: "nicht verfügbar"

        nativeNoise = runCatching { NativeNoise() }.getOrNull()
        noiseIdentityStore = NoiseIdentityStore(this)
        noiseIdentity = runCatching {
            nativeNoise?.let { noiseIdentityStore?.loadOrCreate(it) }
        }.getOrNull()
        noiseCoreDetail.text = when {
            nativeNoise == null -> "Rust-Shared-Library nicht geladen · sicherer Kanal bleibt gesperrt"
            noiseIdentity == null -> "Noise-Identität konnte nicht sicher geladen oder gespeichert werden · keine automatische Neuerstellung"
            else -> "Noise XX bereit · Schlüssel im Android Keystore geschützt · RFCOMM-Pairing verfügbar; Nutzdaten bleiben gesperrt"
        }

        updateClipboardUi()

        registerDiscoveryReceiver()
        addLog("Ecosys gestartet")

        if (hasRequiredPermissions()) {
            startBluetooth()
        } else {
            permissionsLauncher.launch(requiredPermissions())
        }
    }

    // ---------------------------------------------------------------- UI

    private fun buildUi() {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(color(R.color.ecosys_page))
        }

        root.addView(buildHero())

        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(18.dp, 18.dp, 18.dp, 28.dp)
        }
        root.addView(content)

        content.addView(sectionLabel("DIESES GERÄT"), topMargin(0))
        content.addView(buildIdentityCard(), topMargin(8))
        content.addView(buildNoiseCoreCard(), topMargin(10))

        content.addView(buildNearbyHeader(), topMargin(22))
        content.addView(buildDeviceCard(), topMargin(8))

        val discoverable = actionButton("Dieses Gerät sichtbar machen", primary = false)
        discoverable.setOnClickListener { requestDiscoverable() }
        content.addView(discoverable, topMargin(10))

        content.addView(buildHintCard(), topMargin(18))

        content.addView(sectionLabel("VERBINDUNG"), topMargin(22))
        content.addView(buildConnectionCard(), topMargin(8))

        content.addView(sectionLabel("ZWISCHENABLAGE"), topMargin(22))
        content.addView(buildClipboardCard(), topMargin(8))

        content.addView(sectionLabel("BEKANNTE GERÄTE"), topMargin(22))
        content.addView(buildKnownPeersCard(), topMargin(8))

        content.addView(sectionLabel("AKTIVITÄT"), topMargin(22))
        content.addView(buildActivityCard(), topMargin(8))

        content.addView(
            label(
                "Direkt zwischen deinen Geräten · keine Cloud · keine Server",
                11f,
                color(R.color.ecosys_faint)
            ).apply {
                gravity = Gravity.CENTER
                setPadding(0, 22.dp, 0, 0)
            },
            topMargin(0)
        )

        val scroll = ScrollView(this).apply {
            isFillViewport = true
            setBackgroundColor(color(R.color.ecosys_page))
            addView(root)
        }
        setContentView(scroll)
    }

    private fun buildHero(): View {
        val hero = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(22.dp, 26.dp, 22.dp, 22.dp)
            background = GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                intArrayOf(color(R.color.ecosys_navy), color(R.color.ecosys_teal))
            ).apply {
                val radius = 28.dp.toFloat()
                cornerRadii = floatArrayOf(0f, 0f, 0f, 0f, radius, radius, radius, radius)
            }
        }

        val brand = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        brand.addView(ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            scaleType = ImageView.ScaleType.FIT_CENTER
        }, LinearLayout.LayoutParams(56.dp, 56.dp))

        val brandText = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(14.dp, 0, 0, 0)
        }
        brandText.addView(label("Ecosys", 28f, Color.WHITE, medium = true))
        brandText.addView(
            label("PRIVAT. DIREKT. DEINS.", 9f, 0xFF9ED6C3.toInt(), medium = true).apply {
                letterSpacing = 0.16f
                setPadding(0, 2.dp, 0, 0)
            }
        )
        brand.addView(brandText)
        hero.addView(brand)

        hero.addView(
            label("Geräte verbinden sich direkt – ohne Cloud, ohne Konto.", 13f, 0xFFCFE0E4.toInt())
                .apply { setPadding(0, 14.dp, 0, 0) }
        )

        val statusRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, 16.dp, 0, 0)
        }
        statusDot = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(0xFF8496A0.toInt())
            }
        }
        statusRow.addView(statusDot, LinearLayout.LayoutParams(9.dp, 9.dp))
        statusText = label("Bluetooth wird geprüft …", 13f, 0xFFE8F1F3.toInt())
        statusRow.addView(statusText, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = 10.dp
        })
        hero.addView(statusRow)

        return hero
    }

    private fun buildIdentityCard(): View {
        val card = cardContainer()
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        row.addView(ImageView(this).apply {
            setImageResource(R.mipmap.ic_launcher)
            scaleType = ImageView.ScaleType.FIT_CENTER
        }, LinearLayout.LayoutParams(42.dp, 42.dp))

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(14.dp, 0, 8.dp, 0)
        }
        texts.addView(label(Build.MODEL, 16f, color(R.color.ecosys_ink), medium = true))
        texts.addView(label("Android · Ecosys Bluetooth", 12f, color(R.color.ecosys_muted)))
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val idColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.END
        }
        idColumn.addView(
            label("GERÄTE-ID · LEGACY", 9f, color(R.color.ecosys_faint), medium = true)
                .apply { letterSpacing = 0.08f }
        )
        deviceIdText = label("…", 10f, color(R.color.ecosys_muted)).apply {
            typeface = Typeface.MONOSPACE
        }
        idColumn.addView(deviceIdText)
        row.addView(idColumn)

        card.addView(row)
        return card
    }

    private fun buildNoiseCoreCard(): View {
        val card = cardContainer()
        card.addView(label("RUST NOISE XX · ANDROID", 10f, color(R.color.ecosys_faint), medium = true))
        noiseCoreDetail = label(
            "Native Sicherheitskern wird initialisiert …",
            12f,
            color(R.color.ecosys_muted)
        ).apply { setPadding(0, 6.dp, 0, 0) }
        card.addView(noiseCoreDetail)
        return card
    }

    private fun buildNearbyHeader(): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        texts.addView(sectionLabel("ECOSYS-GERÄTE IN DER NÄHE"))
        deviceCountText = label("Noch nicht gesucht", 12f, color(R.color.ecosys_muted))
            .apply { setPadding(0, 2.dp, 0, 0) }
        texts.addView(deviceCountText)
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        scanButton = actionButton("Suchen", primary = true)
        scanButton.setOnClickListener { startDiscovery() }
        row.addView(scanButton)
        return row
    }

    private fun buildDeviceCard(): View {
        val card = cardContainer()
        devicesContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        card.addView(devicesContainer)
        rebuildDeviceList()
        return card
    }

    private fun buildHintCard(): View {
        val card = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(16.dp, 14.dp, 16.dp, 14.dp)
            background = surface(color(R.color.ecosys_mint), 14, color(R.color.ecosys_mint_line))
        }
        card.addView(label("Beide Geräte brauchen Bluetooth", 13f, 0xFF204E3E.toInt(), medium = true))
        card.addView(
            label(
                "Beim ersten Verbinden kann eine Kopplung bestätigt werden müssen.",
                12f,
                0xFF486C5C.toInt()
            ).apply { setPadding(0, 4.dp, 0, 0) }
        )
        return card
    }

    private fun buildConnectionCard(): View {
        val card = cardContainer()

        connectionTitle = label("Kein Gerät verbunden", 15f, color(R.color.ecosys_ink), medium = true)
        connectionDetail = label(
            "Wähle oben ein Gerät aus, um eine Verbindung aufzubauen.",
            12f,
            color(R.color.ecosys_muted)
        ).apply { setPadding(0, 4.dp, 0, 0) }

        card.addView(connectionTitle)
        card.addView(connectionDetail)

        val buttons = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        sendButton = actionButton("Text senden", primary = true).apply {
            isEnabled = false
            alpha = 0.45f
        }
        sendButton.setOnClickListener { promptTextMessage() }
        buttons.addView(sendButton, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        disconnectButton = actionButton("Trennen", primary = false)
        disconnectButton.setOnClickListener { disconnect() }
        buttons.addView(disconnectButton, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply { leftMargin = 8.dp })

        card.addView(buttons, topMargin(14))
        updateConnectionButtons(false)
        return card
    }

    private fun buildClipboardCard(): View {
        val card = cardContainer()

        card.addView(label("Text zwischen den Geräten teilen", 15f, color(R.color.ecosys_ink), medium = true))
        clipboardDetail = label(
            "Verbinde zuerst ein Gerät.",
            12f,
            color(R.color.ecosys_muted)
        ).apply { setPadding(0, 4.dp, 0, 0) }
        card.addView(clipboardDetail)

        val buttons = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        clipboardToggle = actionButton("Teilen aktivieren", primary = false)
        clipboardToggle.setOnClickListener { toggleClipboardSharing() }
        buttons.addView(clipboardToggle, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        clipboardSendButton = actionButton("Jetzt senden", primary = true)
        clipboardSendButton.setOnClickListener { shareLocalClipboard(force = true) }
        buttons.addView(clipboardSendButton, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply { leftMargin = 8.dp })

        card.addView(buttons, topMargin(14))
        return card
    }

    private fun buildKnownPeersCard(): View {
        val card = cardContainer()

        card.addView(label("Frühere Verbindungen", 15f, color(R.color.ecosys_ink), medium = true))
        knownPeersDetail = label("", 12f, color(R.color.ecosys_muted))
            .apply { setPadding(0, 4.dp, 0, 0) }
        card.addView(knownPeersDetail)

        knownPeersContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        card.addView(knownPeersContainer, topMargin(6))

        val forget = actionButton("Verlauf leeren", primary = false)
        forget.setOnClickListener { forgetPeerHistory() }
        card.addView(forget, topMargin(12))

        renderKnownPeers()
        return card
    }

    private fun buildActivityCard(): View {
        val card = cardContainer()
        activityText = label("Noch keine Aktivität.", 10f, color(R.color.ecosys_muted)).apply {
            typeface = Typeface.MONOSPACE
            setLineSpacing(3.dp.toFloat(), 1f)
        }
        card.addView(activityText)
        return card
    }

    // ------------------------------------------------------------ helpers

    private fun cardContainer(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(16.dp, 16.dp, 16.dp, 16.dp)
        background = surface(color(R.color.ecosys_card), 18, color(R.color.ecosys_line))
    }

    private fun label(text: String, size: Float, textColor: Int, medium: Boolean = false): TextView =
        TextView(this).apply {
            this.text = text
            textSize = size
            setTextColor(textColor)
            typeface = if (medium) Typeface.create("sans-serif-medium", Typeface.NORMAL)
            else Typeface.create("sans-serif", Typeface.NORMAL)
        }

    private fun sectionLabel(text: String): TextView =
        label(text, 10.5f, color(R.color.ecosys_muted), medium = true).apply {
            letterSpacing = 0.12f
        }

    private fun actionButton(text: String, primary: Boolean): Button = Button(this).apply {
        this.text = text
        isAllCaps = false
        textSize = 13f
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        minHeight = 0
        minimumHeight = 0
        minWidth = 0
        minimumWidth = 0
        stateListAnimator = null
        setPadding(18.dp, 11.dp, 18.dp, 11.dp)
        if (primary) {
            setTextColor(Color.WHITE)
            background = rippleSurface(color(R.color.ecosys_green), 12, null, 0x40FFFFFF)
        } else {
            setTextColor(color(R.color.ecosys_blue))
            background = rippleSurface(color(R.color.ecosys_card), 12, color(R.color.ecosys_line))
        }
    }

    private fun rebuildDeviceList() {
        devicesContainer.removeAllViews()

        if (knownDevices.isEmpty()) {
            devicesContainer.addView(
                label(
                    if (hasScanned) "Keine Geräte gefunden"
                    else "Noch nicht gesucht – tippe auf „Suchen“.",
                    13f,
                    color(R.color.ecosys_muted)
                ).apply { setPadding(2.dp, 6.dp, 2.dp, 6.dp) }
            )
            return
        }

        var first = true
        for (device in knownDevices.values) {
            if (!first) {
                devicesContainer.addView(View(this).apply { setBackgroundColor(color(R.color.ecosys_line)) },
                    LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1.dp).apply {
                        topMargin = 10.dp
                        bottomMargin = 10.dp
                    })
            }
            first = false
            devicesContainer.addView(deviceRow(device))
        }
    }

    @SuppressLint("MissingPermission")
    private fun deviceRow(device: BluetoothDevice): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val texts = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        texts.addView(
            label(device.name ?: "Unbekanntes Gerät", 14f, color(R.color.ecosys_ink), medium = true)
        )
        texts.addView(label("Bluetooth Classic · RFCOMM", 11f, color(R.color.ecosys_muted)))
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val connect = actionButton("Verbinden", primary = false)
        connect.setOnClickListener {
            transport?.connect(device)
            setStatus("Verbinde mit ${device.name ?: "Gerät"} …")
        }
        row.addView(connect)
        return row
    }

    // --------------------------------------------------------- behaviour

    @SuppressLint("MissingPermission")
    private fun startBluetooth() {
        val adapter = getSystemService(BluetoothManager::class.java)?.adapter
        if (adapter == null) {
            setStatus("Bluetooth wird nicht unterstützt")
            return
        }
        if (!adapter.isEnabled) {
            setStatus("Bluetooth ist ausgeschaltet")
            return
        }
        if (transport == null) {
            transport = BluetoothTransport(
                adapter = adapter,
                onState = { state ->
                    runOnUiThread {
                        setStatus(state)
                        addLog(state)
                        updateSecureSendButton()
                        if (state.startsWith("Noise XX und verschlüsselte Gerätebestätigung erfolgreich")) {
                            connectionDetail.text = "Geräte authentifiziert · verschlüsselte Textnachrichten bereit."
                        }
                    }
                },
                onConnected = { connected ->
                    runOnUiThread {
                        updateConnectionButtons(connected)
                        val now = transport?.peerName
                        connectionTitle.text = if (connected && now != null) now else "Kein Gerät verbunden"
                        connectionDetail.text = if (connected)
                            "Bluetooth verbunden · Noise-XX-Handshake und SAS-Prüfung laufen."
                        else "Wähle oben ein Gerät aus, um eine Verbindung aufzubauen."
                        setStatus(if (connected) "Verbunden · prüfe sichere Identität …" else "Bereit für Geräte in der Nähe")
                        renderKnownPeers()
                        updateClipboardUi()
                    }
                },
                noiseCore = nativeNoise,
                noiseIdentity = noiseIdentity,
                identityStore = noiseIdentityStore,
                requestPairingApproval = ::requestNoisePairingApproval,
                onMessageReceived = ::handleSecureMessage
            ).also { it.startServer() }
        } else {
            setStatus("Bereit für Geräte in der Nähe")
        }
    }

    /**
     * The SAS is derived by the Rust Noise XX core. Both devices must display
     * the same value and receive explicit local approval for a first pairing.
     */
    private fun requestNoisePairingApproval(sas: String): Boolean {
        val completed = CountDownLatch(1)
        var approved = false
        runOnUiThread {
            if (isFinishing || isDestroyed) {
                completed.countDown()
            } else {
                AlertDialog.Builder(this)
                    .setTitle("Sicheres Gerät koppeln?")
                    .setMessage("Vergleiche diesen Sicherheitscode mit dem anderen Gerät. Nur fortfahren, wenn beide Codes identisch sind.\n\n$sas")
                    .setPositiveButton("Code stimmt überein") { _, _ ->
                        approved = true
                        completed.countDown()
                    }
                    .setNegativeButton("Ablehnen") { _, _ -> completed.countDown() }
                    .setOnCancelListener { completed.countDown() }
                    .show()
            }
        }
        return completed.await(120, TimeUnit.SECONDS) && approved
    }

    @SuppressLint("MissingPermission")
    private fun startDiscovery() {
        val adapter = getSystemService(BluetoothManager::class.java)?.adapter ?: return
        if (!hasRequiredPermissions()) {
            permissionsLauncher.launch(requiredPermissions())
            return
        }
        if (!adapter.isEnabled) {
            enableBluetoothLauncher.launch(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
            return
        }

        knownDevices.clear()
        hasScanned = true
        rebuildDeviceList()
        deviceCountText.text = "Suche läuft …"
        if (adapter.isDiscovering) adapter.cancelDiscovery()
        val started = adapter.startDiscovery()
        if (!started) setStatus("Suche konnte nicht gestartet werden")
    }

    @SuppressLint("MissingPermission")
    private fun requestDiscoverable() {
        if (!hasRequiredPermissions()) {
            permissionsLauncher.launch(requiredPermissions())
            return
        }
        startActivity(Intent(BluetoothAdapter.ACTION_REQUEST_DISCOVERABLE).apply {
            putExtra(BluetoothAdapter.EXTRA_DISCOVERABLE_DURATION, 300)
        })
    }

    /** Called synchronously after Rust authenticated, schema-validated and peer-bound the payload. */
    private fun handleSecureMessage(bytes: ByteArray) {
        val envelope = try {
            JSONObject(String(bytes, Charsets.UTF_8))
        } catch (_: Exception) {
            return
        }
        val kind = envelope.optString("type")
        val payload = envelope.optJSONObject("payload") ?: return
        val action: () -> Unit = when (kind) {
            "hello" -> {
                val deviceName = payload.optString("deviceName", "Ecosys-Gerät")
                val platform = payload.optString("platform", "unbekannte Plattform")
                ({
                    connectionDetail.text = "$deviceName ($platform) · Noise-authentifizierter Peer"
                    setStatus("$deviceName ist sicher verbunden")
                    addLog("Sicheres Hello von $deviceName ($platform)")
                })
            }
            "text" -> {
                val message = payload.optString("text")
                val receivedId = envelope.optString("messageId")
                sendDeliveryReceipt(receivedId)
                ({ addLog("Sichere Nachricht: $message") })
            }
            "receipt" -> {
                val receivedId = payload.optString("receivedMessageId")
                ({ addLog("Zustellung bestätigt: $receivedId") })
            }
            "ping" -> ({ addLog("Authentifizierter Ping empfangen") })
            "pong" -> ({ addLog("Authentifizierter Pong empfangen") })
            else -> return
        }
        runOnUiThread { action() }
    }

    private fun promptTextMessage() {
        if (transport?.canSendSecurePayload != true) {
            setStatus(SecureSessionGate.BLOCKED_REASON)
            return
        }
        val editor = EditText(this).apply {
            hint = "Nachricht eingeben"
            minLines = 2
            maxLines = 6
            setPadding(16.dp, 12.dp, 16.dp, 12.dp)
        }
        AlertDialog.Builder(this)
            .setTitle("Sichere Textnachricht")
            .setView(editor)
            .setNegativeButton("Abbrechen", null)
            .setPositiveButton("Verschlüsselt senden") { _, _ -> sendTextMessage(editor.text.toString()) }
            .show()
    }

    private fun sendTextMessage(text: String) {
        val body = text.trim()
        if (body.isEmpty()) return
        val core = nativeNoise ?: return
        val identity = noiseIdentity ?: return
        val messageId = UUID.randomUUID().toString().replace("-", "")
        var envelope: ByteArray? = null
        try {
            envelope = core.encodeTextMessage(identity.publicKey, messageId, System.currentTimeMillis(), body)
            if (transport?.sendSecurePayload(envelope, messageId) == true) {
                addLog("Sichere Nachricht gesendet · warte auf Zustellbestätigung")
                setStatus("Textnachricht verschlüsselt gesendet")
            }
        } catch (error: Throwable) {
            setStatus("Sicherer Versand fehlgeschlagen: " + (error.message ?: error.javaClass.simpleName))
        } finally {
            envelope?.fill(0)
        }
    }

    private fun sendDeliveryReceipt(receivedId: String) {
        val core = nativeNoise ?: return
        val identity = noiseIdentity ?: return
        if (receivedId.isBlank() || transport?.canSendSecurePayload != true) return
        var envelope: ByteArray? = null
        try {
            val receiptId = UUID.randomUUID().toString().replace("-", "")
            envelope = core.encodeDeliveryReceipt(identity.publicKey, receiptId, System.currentTimeMillis(), receivedId)
            if (transport?.sendSecurePayload(envelope) != true) runOnUiThread { addLog("Zustellbestätigung konnte nicht gesendet werden") }
        } catch (error: Throwable) {
            runOnUiThread { addLog("Zustellbestätigung fehlgeschlagen: " + (error.message ?: error.javaClass.simpleName)) }
        } finally {
            envelope?.fill(0)
        }
    }

    private fun disconnect() {
         transport?.disconnect()
        updateConnectionButtons(false)
        renderKnownPeers()
        updateClipboardUi()
    }

    // ---------------------------------------------------------- clipboard

    /**
     * User-content sharing remains unavailable until both endpoints use the
     * authenticated Rust Noise XX session. These handlers are intentionally
     * inert so older UI routes cannot re-enable the plaintext path.
     */
    private fun shareLocalClipboard(force: Boolean = false) {
        if (force) {
            setStatus(SecureSessionGate.BLOCKED_REASON)
            addLog("Zwischenablage bleibt gesperrt: kein authentifizierter Noise-XX-Kanal")
        }
    }

    @Suppress("UNUSED_PARAMETER")
    private fun toggleClipboardSharing() {
        setStatus(SecureSessionGate.BLOCKED_REASON)
        addLog("Zwischenablage kann erst nach sicherer Kopplung aktiviert werden")
    }

    @Suppress("UNUSED_PARAMETER")
    private fun updateClipboardUi() {
        if (!::clipboardDetail.isInitialized) return
        val connected = transport?.isConnected == true

        clipboardToggle.text = "Sicheres Teilen (in Vorbereitung)"
        clipboardToggle.isEnabled = false
        clipboardToggle.alpha = 0.45f
        clipboardSendButton.isEnabled = false
        clipboardSendButton.alpha = 0.45f

        clipboardDetail.text = if (!connected) {
            "Verbinde zuerst ein Gerät."
        } else {
            SecureSessionGate.BLOCKED_REASON
        }
    }

    private fun updateConnectionButtons(connected: Boolean) {
        updateSecureSendButton()
        disconnectButton.isEnabled = connected
        disconnectButton.alpha = if (connected) 1f else 0.45f
        updateClipboardUi()
        statusDot.background = GradientDrawable().apply {
            shape = GradientDrawable.OVAL
            setColor(if (connected) color(R.color.ecosys_green) else 0xFF8496A0.toInt())
        }
    }

    private fun setStatus(text: String) {
        if (::statusText.isInitialized) statusText.text = text
        if (::sendButton.isInitialized) updateSecureSendButton()
    }

    private fun updateSecureSendButton() {
        val ready = transport?.canSendSecurePayload == true
        sendButton.isEnabled = ready
        sendButton.alpha = if (ready) 1f else 0.45f
    }

    private fun addLog(message: String) {
        val stamp = SimpleDateFormat("HH:mm:ss", Locale.GERMANY).format(Date())
        log.addFirst("$stamp  $message")
        while (log.size > 7) log.removeLast()
        if (::activityText.isInitialized) activityText.text = log.joinToString("\n")
    }

    // ------------------------------------------------------ known peers

    private fun renderKnownPeers() {
        if (!::knownPeersContainer.isInitialized) return

        val peers = knownPeers.list()
        val trusted = peers.count { it.trusted }
        val plural = if (peers.size == 1) "" else "e"
        knownPeersDetail.text = when {
            peers.isEmpty() ->
                "Noch keine Geräte bekannt. Ein Eintrag entsteht erst nach sicherer Kopplung."
            trusted == 0 -> "${peers.size} Gerät$plural im Verlauf · nicht kryptografisch bestätigt."
            else -> "${peers.size} Gerät$plural im Verlauf · $trusted nur lokal bestätigt."
        }

        knownPeersContainer.removeAllViews()
        var first = true
        for (peer in peers) {
            if (!first) {
                knownPeersContainer.addView(
                    View(this).apply { setBackgroundColor(color(R.color.ecosys_line)) },
                    LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1.dp).apply {
                        topMargin = 10.dp
                        bottomMargin = 10.dp
                    }
                )
            }
            first = false
            knownPeersContainer.addView(knownPeerRow(peer))
        }
    }

    private fun knownPeerRow(peer: KnownPeer): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        val texts = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        texts.addView(label(peer.name, 14f, color(R.color.ecosys_ink), medium = true))
        val platform = when (peer.platform) {
            "android" -> "Android"
            "windows" -> "Windows"
            "ios" -> "iOS"
            "macos" -> "macOS"
            else -> "Unbekannt"
        }
        val seen = KnownPeers.describeLastSeen(System.currentTimeMillis(), peer.lastSeen)
        val parts = mutableListOf(platform, "zuletzt $seen")
        if (peer.trusted) parts.add("lokal freigegeben, nicht kryptografisch")
        texts.addView(label(parts.joinToString(" · "), 11f, color(R.color.ecosys_muted)))
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val toggle = actionButton(if (peer.trusted) "Freigabe entziehen" else "Lokal freigeben", primary = false)
        toggle.setOnClickListener { setPeerTrusted(peer, !peer.trusted) }
        row.addView(toggle)
        return row
    }

    private fun setPeerTrusted(peer: KnownPeer, trusted: Boolean) {
        if (!knownPeers.setTrusted(peer.id, trusted)) return
        savePeers()
        addLog(if (trusted) "${peer.name} lokal freigegeben (keine kryptografische Bestätigung)" else "Lokale Freigabe für ${peer.name} entzogen")
        setStatus(if (trusted) "${peer.name} lokal freigegeben" else "Lokale Freigabe für ${peer.name} entzogen")
         renderKnownPeers()
        updateClipboardUi()
    }

    private fun forgetPeerHistory() {
        val removed = knownPeers.forgetUntrusted()
        if (removed == 0) {
            setStatus("Verlauf enthält nur lokal freigegebene Geräte")
            addLog("Verlauf: nichts zu leeren")
            return
        }
        savePeers()
        renderKnownPeers()
        val plural = if (removed == 1) "" else "e"
        setStatus("$removed Gerät$plural vergessen")
        addLog("Verlauf geleert · $removed Gerät$plural")
    }

    private fun savePeers() {
        prefs.edit().putString(PEERS_KEY, knownPeers.snapshot()).apply()
    }

    // -------------------------------------------------------- permissions

    private fun requiredPermissions(): Array<String> =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            arrayOf(
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.BLUETOOTH_CONNECT,
                Manifest.permission.BLUETOOTH_ADVERTISE
            )
        } else {
            arrayOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }

    private fun hasRequiredPermissions(): Boolean =
        requiredPermissions().all {
            ContextCompat.checkSelfPermission(this, it) == PackageManager.PERMISSION_GRANTED
        }

    // ------------------------------------------------------------ dizayn

    private fun registerDiscoveryReceiver() {
        if (receiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(BluetoothDevice.ACTION_FOUND)
            addAction(BluetoothAdapter.ACTION_DISCOVERY_STARTED)
            addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED)
            addAction(BluetoothAdapter.ACTION_STATE_CHANGED)
        }
        ContextCompat.registerReceiver(this, discoveryReceiver, filter, ContextCompat.RECEIVER_NOT_EXPORTED)
        receiverRegistered = true
    }

    override fun onDestroy() {
         if (receiverRegistered) {
            runCatching { unregisterReceiver(discoveryReceiver) }
            receiverRegistered = false
        }
        transport?.close()
        transport = null
        noiseIdentity?.close()
        noiseIdentity = null
        super.onDestroy()
    }

    private fun surface(fill: Int, radius: Int, stroke: Int? = null): GradientDrawable =
        GradientDrawable().apply {
            setColor(fill)
            cornerRadius = radius.dp.toFloat()
            if (stroke != null) setStroke(1.dp, stroke)
        }

    private fun rippleSurface(fill: Int, radius: Int, stroke: Int?, ripple: Int = 0x242F6FB0): Drawable =
        RippleDrawable(ColorStateList.valueOf(ripple), surface(fill, radius, stroke), null)

    private fun color(id: Int): Int = ContextCompat.getColor(this, id)

    private fun shortId(id: String): String =
        if (id.length > 14) "${id.take(10)}…${id.takeLast(4)}" else id

    private fun topMargin(top: Int) = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.WRAP_CONTENT
    ).apply { topMargin = top.dp }

    private val Int.dp: Int
        get() = (this * resources.displayMetrics.density).toInt()

    private companion object {
        const val PREFS = "ecosys"
        const val PEERS_KEY = "knownPeers"
    }
}

private inline fun <reified T : android.os.Parcelable> Intent.getParcelableExtraCompat(name: String): T? =
    if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(name, T::class.java)
    else @Suppress("DEPRECATION") getParcelableExtra(name)
