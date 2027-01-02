package com.tomologaming.ecosys

import android.Manifest
import android.animation.ValueAnimator
import android.annotation.SuppressLint
import android.app.AlertDialog
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.graphics.Outline
import android.graphics.PorterDuff
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.Editable
import android.text.TextUtils
import android.text.TextWatcher
import android.util.TypedValue
import android.view.ContextThemeWrapper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.ViewOutlineProvider
import android.view.WindowManager
import android.widget.Button
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ProgressBar
import android.widget.ScrollView
import android.widget.TextView
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.UUID
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import org.json.JSONObject

class MainActivity : ComponentActivity() {

    private lateinit var statusText: TextView
    private lateinit var statusDot: View
    private lateinit var scanProgress: ProgressBar
    private lateinit var overviewConnectionValue: TextView
    private lateinit var overviewDevicesValue: TextView
    private lateinit var overviewSecurityValue: TextView
    private lateinit var deviceCountText: TextView
    private lateinit var devicesContainer: LinearLayout
    private lateinit var connectionDot: View
    private lateinit var connectionTitle: TextView
    private lateinit var connectionDetail: TextView
    private lateinit var securityStateIcon: ImageView
    private lateinit var secureStateText: TextView
    private lateinit var activityText: TextView
    private lateinit var deviceIdText: TextView
    private lateinit var noiseCoreDetail: TextView
    private lateinit var btScanButton: Button
    private lateinit var lanScanButton: Button
    private lateinit var deviceBar: LinearLayout
    private lateinit var deviceBarTitle: TextView
    private lateinit var deviceBarDetail: TextView
    private lateinit var areaContainer: FrameLayout
    private lateinit var searchLauncher: Button
    private lateinit var searchContainer: LinearLayout
    private val areaTabs = LinkedHashMap<String, Button>()
    private var currentArea = AREA_DEVICES
    private var currentPeerPlatform: String? = null
    private var pendingDeviceName: String? = null
    private lateinit var sendButton: Button
    private lateinit var disconnectButton: Button
    private lateinit var clipboardDetail: TextView
    private lateinit var clipboardToggle: Button
    private lateinit var clipboardSendButton: Button
    private lateinit var knownPeersDetail: TextView
    private lateinit var knownPeersContainer: LinearLayout
    private lateinit var fileDetail: TextView
    private lateinit var fileProgress: ProgressBar
    private lateinit var fileSendButton: Button
    private var fileTransferManager: FileTransferManager? = null
    private var fileOfferDialog: AlertDialog? = null
    private var latestIncomingFile = FileTransferManager.IncomingState()
    private var latestOutgoingFile = FileTransferManager.OutgoingState()
    private var clipboardCoordinator: ClipboardCoordinator? = null
    private var clipboardManager: ClipboardManager? = null
    private var clipboardListener: ClipboardManager.OnPrimaryClipChangedListener? = null
    private var clipboardPoll: Runnable? = null
    private val clipboardHandler = Handler(Looper.getMainLooper())
    private var clipboardListenerRegistered = false
    private var activityResumed = false
    private val clipboardSessionGeneration = AtomicLong(0)
    private var pendingRemoteClipboard: String? = null
    private var pendingRemoteClipboardPeer: String? = null
    private var pendingRemoteClipboardGeneration = -1L

    // NFC (pairing / SAS replacement and "Mit NFC senden" trigger).
    private var nfcCoordinator: NfcPairingCoordinator? = null
    private lateinit var nfcStatusText: TextView
    private var nfcToggleButton: Button? = null
    private var nfcSendButton: Button? = null
    private var pendingNfcSendUri: Uri? = null
    private var activeNfcSendUri: Uri? = null
    private var pairingDialogApprover: (() -> Unit)? = null
    private var pairingDialogStatus: ((String) -> Unit)? = null
    private var pairingDialogNfcReset: (() -> Unit)? = null

    private lateinit var prefs: SharedPreferences
    private var activeTransport: EcosysTransport? = null
    private var btTransport: BluetoothTransport? = null
    private var lanTransport: LanTransport? = null
    private val knownLanDevices = LinkedHashMap<String, LanDevice>()
    private var hasScannedBt = false
    private var hasScannedLan = false
    private var btScanning = false
    private var lanScanning = false
    private var pendingSendPath: TransportPath? = null
    private var pendingSendText: String? = null
    private var pendingSendUri: Uri? = null
    private var identity: DeviceIdentity? = null
    private var nativeNoise: NativeNoise? = null
    private var noiseIdentityStore: NoiseIdentityStore? = null
    private var noiseIdentity: NoiseIdentityMaterial? = null
    private val knownPeers = KnownPeers()
    /// Confirmed devices with public key and last address, persisted by the Rust core.
    private var confirmedDevices: KnownDeviceStore? = null
    private lateinit var confirmedDevicesDetail: TextView
    private lateinit var confirmedDevicesContainer: LinearLayout
    private val knownDevices = LinkedHashMap<String, BluetoothDevice>()
    private val log = ArrayDeque<String>()
    private var receiverRegistered = false
    private var bluetoothReady = false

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

    private val openFileLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
            if (uri != null) {
                promptSendPath { path -> startSendOverPath(path, uri = uri) }
            }
        }

    private val nfcSendLauncher =
        registerForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
            if (uri != null) armNfcSend(uri)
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
                    updateDeviceCount()
                }

                BluetoothAdapter.ACTION_DISCOVERY_STARTED -> {
                    hasScannedBt = true
                    btScanning = true
                    updateScanButtons()
                    updateDeviceCount()
                    scanProgress.visibility = View.VISIBLE
                    setStatus("Suche nach Geräten über Bluetooth …")
                }

                BluetoothAdapter.ACTION_DISCOVERY_FINISHED -> {
                    btScanning = false
                    updateScanButtons()
                    rebuildDeviceList()
                    updateDeviceCount()
                    scanProgress.visibility = View.GONE
                    setStatus(
                        if (knownDevices.isEmpty()) "Keine Geräte über Bluetooth gefunden"
                        else "${knownDevices.size} Gerät${if (knownDevices.size == 1) "" else "e"} über Bluetooth gefunden"
                    )
                }

                BluetoothAdapter.ACTION_STATE_CHANGED -> {
                    if (intent.getIntExtra(BluetoothAdapter.EXTRA_STATE, -1) == BluetoothAdapter.STATE_ON) {
                        startBluetooth()
                    } else {
                        bluetoothReady = false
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
        confirmedDevices = runCatching {
            KnownDeviceStore(File(filesDir, "known-devices.json").absolutePath)
        }.getOrNull()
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
            else -> "Noise XX bereit · Schlüssel im Android Keystore geschützt · Bluetooth- und Netzwerk-Pairing verfügbar"
        }

        fileTransferManager = FileTransferManager(
            context = applicationContext,
            nativeNoise = nativeNoise,
            identityProvider = { noiseIdentity },
            sendPayload = { payload -> activeTransport?.sendSecurePayload(payload) == true },
            listener = object : FileTransferManager.Listener {
                override fun onStateChanged(
                    incoming: FileTransferManager.IncomingState,
                    outgoing: FileTransferManager.OutgoingState
                ) {
                    latestIncomingFile = incoming
                    latestOutgoingFile = outgoing
                    renderFileState()
                }

                override fun onIncomingFileOffer(offer: FileTransferRules.IncomingFileOffer) {
                    showFileOfferDialog(offer)
                }

                override fun onNotice(message: String) {
                    addLog(message)
                    setStatus(message)
                }
            }
        )
        nfcCoordinator = NfcPairingCoordinator(
            activity = this,
            localFingerprint = { noiseIdentity?.publicKey?.let(NfcToken::fingerprint) },
            listener = object : NfcPairingCoordinator.Listener {
                override fun onNfcStatus(message: String) {
                    runOnUiThread {
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        if (::nfcStatusText.isInitialized) nfcStatusText.text = message
                        pairingDialogStatus?.invoke(message)
                        updateFileUi()
                    }
                }

                override fun onNfcPairingConfirmed(peer: NfcToken) {
                    runOnUiThread {
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        pairingDialogApprover?.invoke()
                    }
                }

                override fun onNfcSendAcknowledged(peer: NfcToken) {
                    runOnUiThread {
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        startNfcSendAfterTap()
                    }
                }

                override fun onNfcSendRequest(peer: NfcToken) {
                    runOnUiThread {
                        if (isFinishing || isDestroyed) return@runOnUiThread
                        showNfcSendRequestNotice(peer)
                    }
                }
            }
        )

        clipboardManager = getSystemService(ClipboardManager::class.java)
        val allowedClipboardPeers = prefs.getStringSet(CLIPBOARD_PEERS_KEY, emptySet())?.toSet() ?: emptySet()
        clipboardCoordinator = ClipboardCoordinator(
            allowedPeers = allowedClipboardPeers,
            canSend = { activeTransport?.canSendSecurePayload == true },
            sendState = ::sendClipboardState,
            sendSet = ::sendClipboardSet,
            applyRemote = ::queueRemoteClipboard,
            persistAllowed = { peers ->
                // Only Noise-bound device IDs are stored; clipboard text and hashes never reach prefs.
                prefs.edit().putStringSet(CLIPBOARD_PEERS_KEY, peers.toSet()).apply()
            },
            onChanged = { runOnUiThread { updateClipboardUi() } }
        )
        renderFileState()
        updateOverview()
        updateClipboardUi()
        updateNfcUi()

        registerDiscoveryReceiver()
        addLog("Ecosys gestartet")
        handleNfcSendIntent(intent)

        startLanTransport()
        if (hasRequiredPermissions()) {
            startBluetooth()
        } else {
            permissionsLauncher.launch(requiredPermissions())
        }
        updateScanButtons()
        updateDeviceCount()
    }

    // ---------------------------------------------------------------- UI

    private fun buildUi() {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(android.graphics.Color.TRANSPARENT)
        }
        val screenWidthDp = resources.configuration.screenWidthDp
        val side = if (screenWidthDp >= 720) maxOf(18, (screenWidthDp - 680) / 2) else 18
        val horizontalPadding = side.dp

        // Fixed chrome: compact brand header, device bar and area tabs stay
        // visible above every scrollable area.
        root.addView(buildCompactHeader(horizontalPadding))
        root.addView(buildDeviceBar(horizontalPadding), topMargin(4))
        root.addView(buildAreaTabs(horizontalPadding), topMargin(8))

        areaContainer = FrameLayout(this).apply {
            layoutParams = LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
        }
        val devicesArea = buildDevicesArea(horizontalPadding)
        devicesArea.tag = AREA_DEVICES
        val filesArea = buildFilesArea(horizontalPadding)
        filesArea.tag = AREA_FILES
        val clipboardArea = buildClipboardArea(horizontalPadding)
        clipboardArea.tag = AREA_CLIPBOARD
        areaContainer.addView(devicesArea)
        areaContainer.addView(filesArea)
        areaContainer.addView(clipboardArea)
        root.addView(areaContainer)

        setContentView(root)
        showArea(AREA_DEVICES)
        updateDeviceBar()
    }

    private fun areaScroll(
        horizontalPadding: Int,
        includeHero: Boolean,
        buildContent: (LinearLayout) -> Unit
    ): ScrollView {
        val content = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        if (includeHero) content.addView(buildHero())
        val inner = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(horizontalPadding, 18.dp, horizontalPadding, 28.dp)
        }
        buildContent(inner)
        content.addView(inner)
        return ScrollView(this).apply {
            isFillViewport = true
            setBackgroundColor(android.graphics.Color.TRANSPARENT)
            clipToPadding = false
            addView(content)
        }
    }

    private fun buildDevicesArea(horizontalPadding: Int): ScrollView =
        areaScroll(horizontalPadding, includeHero = true) { inner ->
            inner.addView(sectionLabel("ÜBERBLICK"), topMargin(0))
            inner.addView(buildOverviewRow(), topMargin(10))

            inner.addView(sectionLabel("DIESES GERÄT"), topMargin(26))
            inner.addView(buildIdentityCard(), topMargin(8))

            // The full search (separate Bluetooth and Netzwerk buttons) stays
            // hidden until the user needs a new device.
            searchLauncher = actionButton(
                getString(R.string.device_search_open),
                primary = true,
                iconRes = R.drawable.ic_search
            ).apply {
                contentDescription = getString(R.string.cd_scan_devices)
                setOnClickListener { openDeviceSearch() }
            }
            inner.addView(searchLauncher, topMargin(26))

            searchContainer = LinearLayout(this@MainActivity).apply {
                orientation = LinearLayout.VERTICAL
                visibility = View.GONE
            }
            searchContainer.addView(buildNearbyHeader(), topMargin(10))
            searchContainer.addView(buildDeviceCard(), topMargin(8))

            val discoverable = actionButton("Gerät sichtbar machen", primary = false, iconRes = R.drawable.ic_bluetooth)
            discoverable.contentDescription = getString(R.string.cd_make_discoverable)
            discoverable.setOnClickListener { requestDiscoverable() }
            searchContainer.addView(discoverable, topMargin(10))
            inner.addView(searchContainer)

            inner.addView(buildHintCard(), topMargin(16))

            inner.addView(sectionLabel("VERBINDUNG"), topMargin(26))
            inner.addView(buildConnectionCard(), topMargin(8))

            inner.addView(sectionLabel("NFC"), topMargin(26))
            inner.addView(buildNfcCard(), topMargin(8))

            inner.addView(sectionLabel("BEKANNTE GERÄTE"), topMargin(26))
            inner.addView(buildKnownPeersCard(), topMargin(8))

            inner.addView(sectionLabel("AKTIVITÄT"), topMargin(26))
            inner.addView(buildActivityCard(), topMargin(8))

            inner.addView(
                label(
                    "Direkt zwischen deinen Geräten · keine Cloud · keine Server",
                    R.dimen.text_caption,
                    color(R.color.ecosys_faint)
                ).apply {
                    gravity = Gravity.CENTER
                    setPadding(0, 22.dp, 0, 0)
                },
                topMargin(0)
            )
        }

    private fun buildFilesArea(horizontalPadding: Int): ScrollView =
        areaScroll(horizontalPadding, includeHero = false) { inner ->
            inner.addView(sectionLabel("DATEIEN SENDEN"), topMargin(0))
            inner.addView(buildFileCard(), topMargin(8))
            inner.addView(
                label(
                    "Das Zielgerät wählst du oben in der Geräteleiste. Die Suche öffnet sich nur, wenn du ein neues Gerät brauchst.",
                    R.dimen.text_caption,
                    color(R.color.ecosys_faint)
                ).apply {
                    setPadding(4.dp, 14.dp, 4.dp, 0)
                    setLineSpacing(2.dp.toFloat(), 1f)
                }
            )
        }

    private fun buildClipboardArea(horizontalPadding: Int): ScrollView =
        areaScroll(horizontalPadding, includeHero = false) { inner ->
            inner.addView(sectionLabel("ZWISCHENABLAGE"), topMargin(0))
            inner.addView(buildClipboardCard(), topMargin(8))
        }

    private fun buildCompactHeader(padding: Int): View {
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(padding, 12.dp, padding, 4.dp)
        }
        header.addView(appMark(26), LinearLayout.LayoutParams(26.dp, 26.dp))
        header.addView(
            label("Ecosys", R.dimen.text_title, color(R.color.ecosys_ink), medium = true).apply {
                setPadding(10.dp, 0, 0, 0)
            }
        )
        return header
    }

    private fun buildDeviceBar(padding: Int): View {
        val wrapper = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(padding, 4.dp, padding, 0)
        }
        deviceBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(14.dp, 10.dp, 14.dp, 10.dp)
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_glass_card)
            isClickable = true
            isFocusable = true
            foreground = ContextCompat.getDrawable(this@MainActivity, R.drawable.focus_ring)
            setOnClickListener { showDeviceSwitcher() }
        }
        deviceBar.addView(
            iconView(R.drawable.ic_devices, 20, color(R.color.ecosys_accent)),
            LinearLayout.LayoutParams(22.dp, 22.dp)
        )
        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(10.dp, 0, 8.dp, 0)
        }
        deviceBarTitle = label(
            getString(R.string.device_bar_no_device),
            R.dimen.text_body,
            color(R.color.ecosys_ink),
            medium = true
        ).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        deviceBarDetail = label(
            getString(R.string.device_bar_no_device_hint),
            R.dimen.text_caption,
            color(R.color.ecosys_muted)
        ).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            setPadding(0, 2.dp, 0, 0)
        }
        texts.addView(deviceBarTitle)
        texts.addView(deviceBarDetail)
        deviceBar.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        deviceBar.addView(
            label(getString(R.string.device_bar_switch), R.dimen.text_caption, color(R.color.ecosys_accent), medium = true)
        )
        wrapper.addView(deviceBar)
        return wrapper
    }

    private fun buildAreaTabs(padding: Int): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(padding, 8.dp, padding, 0)
        }
        val tabs = listOf(
            AREA_DEVICES to R.string.area_devices,
            AREA_FILES to R.string.area_files,
            AREA_CLIPBOARD to R.string.area_clipboard
        )
        for ((index, entry) in tabs.withIndex()) {
            val (id, titleRes) = entry
            val button = actionButton(getString(titleRes), primary = id == currentArea)
            button.setPadding(4.dp, 8.dp, 4.dp, 8.dp)
            button.setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_small))
            button.maxLines = 1
            button.setOnClickListener { showArea(id) }
            areaTabs[id] = button
            row.addView(button, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
                if (index > 0) leftMargin = 6.dp
            })
        }
        return row
    }

    private fun styleAreaTab(button: Button, title: String, selected: Boolean) {
        button.isSelected = selected
        button.setTextColor(color(if (selected) R.color.ecosys_on_accent else R.color.ecosys_ink))
        button.background = ContextCompat.getDrawable(
            this@MainActivity,
            if (selected) R.drawable.bg_button_primary else R.drawable.bg_button_secondary
        )
        button.contentDescription = getString(
            if (selected) R.string.cd_area_selected else R.string.cd_area,
            title
        )
    }

    private fun showArea(area: String) {
        currentArea = area
        if (::areaContainer.isInitialized) {
            for (index in 0 until areaContainer.childCount) {
                val child = areaContainer.getChildAt(index)
                child.visibility = if (child.tag == area) View.VISIBLE else View.GONE
            }
        }
        for ((id, button) in areaTabs) {
            val title = when (id) {
                AREA_FILES -> getString(R.string.area_files)
                AREA_CLIPBOARD -> getString(R.string.area_clipboard)
                else -> getString(R.string.area_devices)
            }
            styleAreaTab(button, title, id == area)
        }
    }

    private fun openDeviceSearch() {
        showArea(AREA_DEVICES)
        if (::searchContainer.isInitialized) {
            searchContainer.visibility = View.VISIBLE
            if (::searchLauncher.isInitialized) searchLauncher.visibility = View.GONE
        }
    }

    private fun platformLabel(raw: String?): String = when (raw?.trim()?.lowercase(Locale.ROOT)) {
        "android" -> "Android"
        "ios", "iphone", "ipad" -> "iOS"
        "windows" -> "Windows"
        "macos", "mac" -> "macOS"
        "linux" -> "Linux"
        "web", "browser" -> "Browser"
        else -> getString(R.string.platform_unknown)
    }

    private fun platformFor(name: String?): String {
        currentPeerPlatform?.takeIf { it.isNotBlank() }?.let { return platformLabel(it) }
        if (name != null) {
            val lower = name.lowercase(Locale.ROOT)
            knownPeers.list().firstOrNull { it.name.lowercase(Locale.ROOT) == lower }?.let {
                return platformLabel(it.platform)
            }
        }
        return getString(R.string.platform_unknown)
    }

    private fun updateDeviceBar() {
        if (!::deviceBarTitle.isInitialized || !::deviceBarDetail.isInitialized || !::deviceBar.isInitialized) return
        val transport = activeTransport
        val connected = transport?.isConnected == true
        if (connected) {
            val name = transport?.peerName ?: pendingDeviceName ?: getString(R.string.device_fallback_name)
            val platform = platformFor(transport?.peerName ?: name)
            val path = transport?.path?.label
            val state = if (transport?.canSendSecurePayload == true)
                getString(R.string.device_bar_state_secure)
            else getString(R.string.device_bar_state_handshake)
            deviceBarTitle.text = name
            deviceBarDetail.text = listOfNotNull(platform, path, state).joinToString(" · ")
            deviceBar.contentDescription = getString(
                R.string.cd_device_bar_connected,
                deviceBarTitle.text.toString(),
                deviceBarDetail.text.toString()
            )
        } else {
            deviceBarTitle.text = getString(R.string.device_bar_no_device)
            deviceBarDetail.text = getString(R.string.device_bar_no_device_hint)
            deviceBar.contentDescription = getString(R.string.cd_device_bar_empty)
        }
    }

    private fun showDeviceSwitcher() {
        if (isFinishing || isDestroyed) return
        val entries = ArrayList<Pair<String, () -> Unit>>()
        val transport = activeTransport
        val connected = transport?.isConnected == true
        val connectedName = transport?.peerName
        val listed = HashSet<String>()
        if (connected) {
            val name = connectedName ?: getString(R.string.device_fallback_name)
            val platform = platformFor(connectedName)
            val path = transport?.path?.label
            val state = if (transport?.canSendSecurePayload == true)
                getString(R.string.device_bar_state_secure)
            else getString(R.string.device_bar_state_handshake)
            val detail = listOfNotNull(platform, path, state).joinToString(" · ")
            entries.add("$name\n$detail" to {})
            if (connectedName != null) listed.add(connectedName.lowercase(Locale.ROOT))
        }
        for (device in confirmedDevices?.list().orEmpty()) {
            if (!listed.add(device.name.lowercase(Locale.ROOT))) continue
            val parts = mutableListOf(
                platformLabel(device.platform),
                getString(R.string.device_bar_state_known)
            )
            if (!device.lastAddress.isNullOrBlank()) parts.add(device.lastAddress)
            entries.add("${device.name}\n${parts.joinToString(" · ")}" to { connectToConfirmedDevice(device) })
        }
        for (peer in knownPeers.list()) {
            if (!listed.add(peer.name.lowercase(Locale.ROOT))) continue
            val detail = "${platformLabel(peer.platform)} · ${getString(R.string.device_bar_state_known)}"
            entries.add("${peer.name}\n$detail" to { selectKnownPeer(peer) })
        }
        for (device in knownDevices.values) {
            val name = device.name ?: getString(R.string.device_fallback_name)
            if (!listed.add(name.lowercase(Locale.ROOT))) continue
            val detail = "Bluetooth · ${getString(R.string.device_bar_state_discovered)}"
            entries.add("$name\n$detail" to { switchTarget(TransportPath.BLUETOOTH, btDevice = device) })
        }
        for (device in knownLanDevices.values) {
            if (!listed.add(device.name.lowercase(Locale.ROOT))) continue
            val detail = "${getString(R.string.device_bar_route_network)} · ${platformLabel(device.platform)} · ${getString(R.string.device_bar_state_discovered)}"
            entries.add("${device.name}\n$detail" to { switchTarget(TransportPath.NETWORK, lanDevice = device) })
        }
        entries.add(getString(R.string.device_bar_new_search) to { openDeviceSearch() })
        val labels = entries.map { it.first }.toTypedArray()
        AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
            .setTitle(getString(R.string.device_switcher_title))
            .setItems(labels) { _, which -> entries.getOrNull(which)?.second?.invoke() }
            .setNegativeButton("Abbrechen", null)
            .show()
    }

    @SuppressLint("MissingPermission")
    private fun selectKnownPeer(peer: KnownPeer) {
        val btDevice = knownDevices.values.firstOrNull { it.name.equals(peer.name, ignoreCase = true) }
        if (btDevice != null) {
            switchTarget(TransportPath.BLUETOOTH, btDevice = btDevice)
            return
        }
        val lanDevice = knownLanDevices.values.firstOrNull { it.name.equals(peer.name, ignoreCase = true) }
        if (lanDevice != null) {
            switchTarget(TransportPath.NETWORK, lanDevice = lanDevice)
            return
        }
        setStatus(getString(R.string.device_not_nearby))
        openDeviceSearch()
    }

    @SuppressLint("MissingPermission")
    private fun switchTarget(path: TransportPath, btDevice: BluetoothDevice? = null, lanDevice: LanDevice? = null) {
        clearPendingSend()
        val target: EcosysTransport = when (path) {
            TransportPath.BLUETOOTH -> btTransport ?: run {
                setStatus("Bluetooth ist nicht verfügbar")
                return
            }
            TransportPath.NETWORK -> lanTransport ?: run {
                setStatus("Netzwerk ist nicht verfügbar")
                return
            }
        }
        val other: EcosysTransport? = if (target === btTransport) lanTransport else btTransport
        if (other?.isConnected == true) other.disconnect()
        activeTransport = target
        currentPeerPlatform = null
        if (target.isConnected) {
            // Same path, different target: close the current session first.
            target.disconnect()
            activeTransport = target
            updateConnectionButtons(false)
        }
        pendingDeviceName = btDevice?.name ?: lanDevice?.name
        when (path) {
            TransportPath.BLUETOOTH -> {
                val device = btDevice ?: return
                (target as? BluetoothTransport)?.connect(device)
                setStatus("Verbinde über Bluetooth mit ${device.name ?: "Gerät"} …")
            }
            TransportPath.NETWORK -> {
                val device = lanDevice ?: return
                (target as? LanTransport)?.connect(device)
            }
        }
        updateDeviceBar()
    }

    private fun buildHero(): View {
        val hero = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(22.dp, 30.dp, 22.dp, 24.dp)
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_hero)
        }

        val brand = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        brand.addView(appMark(52), LinearLayout.LayoutParams(52.dp, 52.dp))

        val brandText = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(14.dp, 0, 0, 0)
        }
        brandText.addView(label("Ecosys", R.dimen.text_display, color(R.color.ecosys_ink), medium = true))
        brandText.addView(
            label(getString(R.string.app_tagline), R.dimen.text_caption, color(R.color.ecosys_accent), medium = true).apply {
                letterSpacing = 0.16f
                setPadding(0, 3.dp, 0, 0)
            }
        )
        brand.addView(brandText)
        hero.addView(brand)

        hero.addView(ImageView(this).apply {
            setImageResource(R.drawable.ic_devices_sync)
            scaleType = ImageView.ScaleType.FIT_CENTER
            contentDescription = getString(R.string.devices_illustration_description)
            setPadding(0, 14.dp, 0, 4.dp)
        }, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            resources.getDimensionPixelSize(R.dimen.illustration_height) + 18.dp
        ))

        hero.addView(label(getString(R.string.app_subtitle), R.dimen.text_small, color(R.color.ecosys_muted)))

        val statusPill = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(14.dp, 10.dp, 14.dp, 10.dp)
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_status_pill)
        }
        statusDot = View(this).apply {
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.dot_idle)
        }
        statusPill.addView(statusDot, LinearLayout.LayoutParams(9.dp, 9.dp))
        statusText = label("Bluetooth wird geprüft …", R.dimen.text_small, color(R.color.ecosys_ink)).apply {
            contentDescription = getString(R.string.cd_status)
        }
        statusPill.addView(statusText, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = 10.dp
        })
        scanProgress = ProgressBar(this, null, android.R.attr.progressBarStyleSmall).apply {
            indeterminateTintList = android.content.res.ColorStateList.valueOf(color(R.color.ecosys_accent))
            visibility = View.GONE
            contentDescription = getString(R.string.cd_scan_progress)
        }
        statusPill.addView(scanProgress, LinearLayout.LayoutParams(18.dp, 18.dp).apply { leftMargin = 8.dp })
        hero.addView(statusPill, topMargin(16))

        return hero
    }

    private fun buildOverviewRow(): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
        }

        val connection = overviewTile(R.drawable.ic_link, "Verbindung")
        overviewConnectionValue = connection.second
        row.addView(connection.first, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val devices = overviewTile(R.drawable.ic_devices, "Geräte")
        overviewDevicesValue = devices.second
        row.addView(devices.first, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = 8.dp
        })

        val security = overviewTile(R.drawable.ic_shield, "Sicherer Kanal")
        overviewSecurityValue = security.second
        row.addView(security.first, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = 8.dp
        })

        return row
    }

    private fun overviewTile(iconRes: Int, caption: String): Pair<View, TextView> {
        val tile = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 12.dp, 12.dp, 12.dp)
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_glass_panel)
        }
        tile.addView(iconView(iconRes, 18, color(R.color.ecosys_accent)))
        tile.addView(
            label(caption, R.dimen.text_caption, color(R.color.ecosys_faint)).apply {
                setPadding(0, 8.dp, 0, 0)
            }
        )
        val value = label("–", R.dimen.text_body, color(R.color.ecosys_ink), medium = true).apply {
            setPadding(0, 3.dp, 0, 0)
        }
        tile.addView(value)
        return tile to value
    }

    private fun buildIdentityCard(): View {
        val card = cardContainer()
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        row.addView(iconTile(R.drawable.ic_phone, 42, color(R.color.ecosys_accent), 20))

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 8.dp, 0)
        }
        texts.addView(label(Build.MODEL, R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
        texts.addView(
            label("Android · Ecosys Bluetooth & Netzwerk", R.dimen.text_caption, color(R.color.ecosys_muted))
                .apply { setPadding(0, 2.dp, 0, 0) }
        )
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val idColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.END
        }
        idColumn.addView(
            label("GERÄTE-ID", R.dimen.text_caption, color(R.color.ecosys_faint), medium = true)
                .apply { letterSpacing = 0.08f }
        )
        deviceIdText = label("…", R.dimen.text_caption, color(R.color.ecosys_muted), mono = true).apply {
            setPadding(0, 2.dp, 0, 0)
        }
        idColumn.addView(deviceIdText)
        row.addView(idColumn)

        card.addView(row)

        card.addView(divider(), topMargin(14))

        val securityRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        securityRow.addView(iconTile(R.drawable.ic_shield, 34, color(R.color.ecosys_accent), 17))

        val securityTexts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        securityTexts.addView(
            label("SICHERHEIT · NOISE XX", R.dimen.text_caption, color(R.color.ecosys_faint), medium = true)
                .apply { letterSpacing = 0.08f }
        )
        noiseCoreDetail = label(
            "Native Sicherheitskern wird initialisiert …",
            R.dimen.text_caption,
            color(R.color.ecosys_muted)
        ).apply {
            setPadding(0, 2.dp, 0, 0)
            setLineSpacing(2.dp.toFloat(), 1f)
        }
        securityTexts.addView(noiseCoreDetail)
        securityRow.addView(securityTexts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(securityRow, topMargin(12))
        return card
    }

    private fun buildNearbyHeader(): View {
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        texts.addView(sectionLabel("GERÄTE IN DER NÄHE"))
        deviceCountText = label("Noch nicht gesucht", R.dimen.text_caption, color(R.color.ecosys_muted))
            .apply { setPadding(0, 3.dp, 0, 0) }
        texts.addView(deviceCountText)
        container.addView(texts)

        val buttons = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        btScanButton = actionButton("Bluetooth", primary = true, iconRes = R.drawable.ic_bluetooth).apply {
            contentDescription = "Nach Ecosys-Geräten per Bluetooth suchen"
            setOnClickListener { startDiscovery() }
        }
        buttons.addView(btScanButton, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        lanScanButton = actionButton("Netzwerk", primary = true, iconRes = R.drawable.ic_link).apply {
            contentDescription = "Nach Ecosys-Geräten im selben Netzwerk suchen"
            setOnClickListener { startLanDiscovery() }
        }
        buttons.addView(lanScanButton, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = 8.dp
        })
        container.addView(buttons, topMargin(10))
        return container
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
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(14.dp, 12.dp, 14.dp, 12.dp)
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_glass_accent)
        }
        card.addView(iconTile(R.drawable.ic_info, 34, color(R.color.ecosys_accent), 17))

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        texts.addView(label("Beide Geräte brauchen Bluetooth oder dasselbe WLAN", R.dimen.text_small, color(R.color.ecosys_ink), medium = true))
        texts.addView(
            label(
                "Beim ersten Verbinden zeigen beide Geräte einen Sicherheitscode. Bestätige ihn nur, wenn beide Codes gleich sind.",
                R.dimen.text_caption,
                color(R.color.ecosys_muted)
            ).apply {
                setPadding(0, 3.dp, 0, 0)
                setLineSpacing(2.dp.toFloat(), 1f)
            }
        )
        card.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        return card
    }

    private fun buildConnectionCard(): View {
        val card = cardContainer()

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        connectionDot = View(this).apply {
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.dot_idle)
        }
        header.addView(connectionDot, LinearLayout.LayoutParams(9.dp, 9.dp))
        connectionTitle = label("Kein Gerät verbunden", R.dimen.text_title, color(R.color.ecosys_ink), medium = true)
        header.addView(connectionTitle, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = 10.dp
        })
        card.addView(header)

        connectionDetail = label(
            "Wähle oben ein Gerät aus, um eine Verbindung aufzubauen.",
            R.dimen.text_small,
            color(R.color.ecosys_muted)
        ).apply { setPadding(0, 4.dp, 0, 0) }
        card.addView(connectionDetail)

        val securityRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(12.dp, 10.dp, 12.dp, 10.dp)
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_glass_panel)
        }
        securityStateIcon = iconView(R.drawable.ic_shield, 18, color(R.color.ecosys_accent))
        securityStateIcon.contentDescription = getString(R.string.cd_security_state)
        securityRow.addView(securityStateIcon)
        secureStateText = label(
            "Sicherer Kanal · Status wird geprüft",
            R.dimen.text_caption,
            color(R.color.ecosys_muted)
        )
        securityRow.addView(secureStateText, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f).apply {
            leftMargin = 8.dp
        })
        card.addView(securityRow, topMargin(12))

        val buttons = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        sendButton = actionButton("Text senden", primary = true, iconRes = R.drawable.ic_lock).apply {
            contentDescription = getString(R.string.cd_send_text)
            isEnabled = false
            alpha = 0.45f
        }
        sendButton.setOnClickListener { promptTextMessage() }
        buttons.addView(sendButton, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        disconnectButton = actionButton("Trennen", primary = false).apply {
            contentDescription = getString(R.string.cd_disconnect)
        }
        disconnectButton.setOnClickListener { disconnect() }
        buttons.addView(disconnectButton, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply { leftMargin = 8.dp })

        card.addView(buttons, topMargin(14))
        updateConnectionButtons(false)
        return card
    }

    private fun buildNfcCard(): View {
        val card = cardContainer()
        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(iconTile(R.drawable.ic_link, 36, color(R.color.ecosys_accent), 18))
        val headerTexts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        headerTexts.addView(label("NFC zum Bestätigen und Starten", R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
        headerTexts.addView(
            label(
                "NFC bestätigt den Sicherheitscode oder startet das Senden. Die Datei läuft danach über Bluetooth.",
                R.dimen.text_caption,
                color(R.color.ecosys_muted)
            ).apply {
                setPadding(0, 3.dp, 0, 0)
                setLineSpacing(2.dp.toFloat(), 1f)
            }
        )
        header.addView(headerTexts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(header)

        nfcStatusText = label(
            "NFC ist aus. Aktiviere den Modus, um Geräte aneinanderzuhalten.",
            R.dimen.text_small,
            color(R.color.ecosys_muted)
        ).apply {
            setPadding(0, 12.dp, 0, 0)
            setLineSpacing(2.dp.toFloat(), 1f)
        }
        card.addView(nfcStatusText)

        nfcToggleButton = actionButton("NFC-Pairing-Modus einschalten", primary = false, iconRes = R.drawable.ic_link).apply {
            setOnClickListener { toggleNfcPairingMode() }
        }
        card.addView(nfcToggleButton, topMargin(12))

        card.addView(
            label(
                "Android kann NFC lesen und bereitstellen. iOS und Windows können nur lesen; dort braucht NFC ein Android-Gerät als Gegenstelle. NFC allein überträgt keine Dateien.",
                R.dimen.text_caption,
                color(R.color.ecosys_muted)
            ).apply {
                setPadding(0, 8.dp, 0, 0)
                setLineSpacing(2.dp.toFloat(), 1f)
            }
        )
        return card
    }

    // ------------------------------------------------------------------ NFC

    private fun updateNfcUi() {
        if (!::nfcStatusText.isInitialized) return
        val coordinator = nfcCoordinator
        val toggle = nfcToggleButton ?: return
        if (coordinator == null || !coordinator.hasHardware) {
            toggle.isEnabled = false
            toggle.alpha = 0.45f
            toggle.text = "NFC nicht verfügbar"
            nfcStatusText.text = "Dieses Gerät hat kein NFC."
            updateFileUi()
            return
        }
        toggle.isEnabled = true
        toggle.alpha = 1f
        val on = coordinator.isPairingModeActive
        toggle.text = if (on) "NFC-Pairing-Modus ausschalten" else "NFC-Pairing-Modus einschalten"
        if (on) {
            nfcStatusText.text = "NFC-Pairing-Modus aktiv – halte die Geräte aneinander."
        } else if (nfcStatusText.text?.startsWith("NFC-Pairing-Modus aktiv") == true) {
            nfcStatusText.text = "NFC ist aus. Aktiviere den Modus, um Geräte aneinanderzuhalten."
        }
        updateFileUi()
    }

    private fun toggleNfcPairingMode() {
        val coordinator = nfcCoordinator ?: return
        if (coordinator.isPairingModeActive) {
            coordinator.setPairingMode(false)
        } else if (!coordinator.setPairingMode(true)) {
            updateNfcUi()
            return
        }
        updateNfcUi()
    }

    private fun armNfcSend(uri: Uri) {
        if (activeTransport?.canSendSecurePayload != true) {
            pendingNfcSendUri = uri
            setStatus("NFC-Senden braucht eine sichere Verbindung – erst Gerät verbinden")
            updateFileUi()
            return
        }
        val coordinator = nfcCoordinator
        if (coordinator == null || !coordinator.hasHardware) {
            setStatus("Dieses Gerät hat kein NFC")
            return
        }
        if (coordinator.isSendArmed) {
            pendingNfcSendUri = uri
            activeNfcSendUri = uri
            return
        }
        if (!coordinator.armSend()) {
            updateFileUi()
            return
        }
        activeNfcSendUri = uri
        pendingNfcSendUri = null
        updateFileUi()
    }

    private fun startNfcSendAfterTap() {
        val uri = activeNfcSendUri
        activeNfcSendUri = null
        if (uri == null) {
            setStatus("NFC bestätigt, aber es ist keine Datei ausgewählt.")
            updateFileUi()
            return
        }
        if (activeTransport?.canSendSecurePayload != true) {
            setStatus("NFC bestätigt, aber die sichere Verbindung ist nicht mehr aktiv.")
            updateFileUi()
            return
        }
        fileTransferManager?.startSend(uri)
        updateFileUi()
    }

    private fun showNfcSendRequestNotice(peer: NfcToken) {
        if (isFinishing || isDestroyed) return
        val dialog = AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
            .setTitle("NFC-Sendeanfrage empfangen")
            .setMessage(
                "Ein Gerät (${peer.fingerprint.take(8)}…) möchte per NFC senden. " +
                    "Bleib in Ecosys und warte auf das Dateiangebot über die sichere Verbindung. " +
                    "Nichts wird automatisch angenommen."
            )
            .setPositiveButton("OK", null)
            .create()
        dialog.show()
    }

    private fun handleNfcSendIntent(intent: Intent?) {
        if (intent?.action != ACTION_NFC_SEND) return
        val raw = intent.getStringExtra(EXTRA_NFC_SEND_URI) ?: return
        val uri = runCatching { Uri.parse(raw) }.getOrNull() ?: return
        intent.action = null
        pendingNfcSendUri = uri
        if (activeTransport?.canSendSecurePayload == true) {
            armNfcSend(uri)
        } else {
            setStatus("NFC-Senden braucht eine sichere Verbindung – erst Gerät verbinden")
            updateFileUi()
        }
    }

    private fun buildFileCard(): View {
        val card = cardContainer()

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(iconTile(R.drawable.ic_sync, 36, color(R.color.ecosys_accent), 18))
        val headerTexts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        headerTexts.addView(label("Dateien sicher senden", R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
        fileDetail = label(
            "Wähle beim Senden ausdrücklich Bluetooth oder Netzwerk.",
            R.dimen.text_caption,
            color(R.color.ecosys_muted)
        ).apply {
            setPadding(0, 3.dp, 0, 0)
            setLineSpacing(2.dp.toFloat(), 1f)
        }
        headerTexts.addView(fileDetail)
        header.addView(headerTexts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(header)

        fileProgress = ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal).apply {
            max = 1000
            visibility = View.GONE
        }
        card.addView(fileProgress, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            6.dp
        ).apply { topMargin = 12.dp })

        fileSendButton = actionButton("Datei senden", primary = true, iconRes = R.drawable.ic_sync).apply {
            isEnabled = false
            alpha = 0.45f
            setOnClickListener {
                if (activeTransport?.canSendSecurePayload != true) {
                    setStatus("Wähle beim Senden Bluetooth oder Netzwerk – Datei wird danach ausgewählt")
                }
                openFileLauncher.launch(arrayOf("*/*"))
            }
        }
        card.addView(fileSendButton, topMargin(14))

        val nfcButton = actionButton("Mit NFC senden", primary = false, iconRes = R.drawable.ic_link).apply {
            isEnabled = false
            alpha = 0.45f
            setOnClickListener {
                when {
                    activeTransport?.canSendSecurePayload != true ->
                        setStatus("NFC-Senden braucht eine sichere Verbindung – erst Gerät verbinden")
                    nfcCoordinator?.hasHardware != true ->
                        setStatus("Dieses Gerät hat kein NFC")
                    else -> nfcSendLauncher.launch(arrayOf("*/*"))
                }
            }
        }
        nfcSendButton = nfcButton
        card.addView(nfcButton, topMargin(10))

        card.addView(
            label(
                "Dateien werden erst nach ausdrücklicher Annahme verschlüsselt übertragen, in 32-KiB-Segmenten geprüft und per SHA-256 verifiziert. Der Sendeweg (Bluetooth oder Netzwerk) wird immer ausdrücklich gewählt. Protokoll v1 hat keine Zustellbestätigung.",
                R.dimen.text_caption,
                color(R.color.ecosys_muted)
            ).apply {
                setPadding(0, 8.dp, 0, 0)
                setLineSpacing(2.dp.toFloat(), 1f)
            }
        )
        return card
    }

    private fun renderFileState() {
        if (!::fileDetail.isInitialized) return
        val lines = ArrayList<String>()
        val outgoing = latestOutgoingFile
        if (outgoing.stage != FileTransferManager.Stage.IDLE) {
            val name = outgoing.fileName.takeIf { it.isNotBlank() }?.let { "$it: " } ?: ""
            lines.add("Senden: $name${outgoing.statusText}")
        }
        val incoming = latestIncomingFile
        if (incoming.stage != FileTransferManager.Stage.IDLE) {
            val offer = incoming.offer
            val progress = if (incoming.stage == FileTransferManager.Stage.RECEIVING && offer != null) {
                " (${FileTransferRules.formatSize(incoming.receivedBytes)} / ${FileTransferRules.formatSize(offer.size)})"
            } else ""
            lines.add("Empfang: ${incoming.statusText}$progress")
            if (incoming.stage == FileTransferManager.Stage.COMPLETED && incoming.savedPath != null) {
                lines.add("Gespeichert: ${incoming.savedPath}")
            }
        }
        fileDetail.text = if (lines.isEmpty()) "Wähle beim Senden ausdrücklich Bluetooth oder Netzwerk." else lines.joinToString("\n")
        if (incoming.stage != FileTransferManager.Stage.OFFER_PENDING) {
            fileOfferDialog?.dismiss()
            fileOfferDialog = null
        }
        updateFileUi()
    }

    private fun updateFileUi() {
        if (!::fileSendButton.isInitialized || !::fileProgress.isInitialized) return
        val outgoing = latestOutgoingFile
        val incoming = latestIncomingFile
        val ready = activeTransport?.canSendSecurePayload == true
        val busy = incoming.stage == FileTransferManager.Stage.RECEIVING ||
            incoming.stage == FileTransferManager.Stage.OFFER_PENDING ||
            outgoing.stage == FileTransferManager.Stage.PREPARING ||
            outgoing.stage == FileTransferManager.Stage.WAITING_FOR_ACCEPT ||
            outgoing.stage == FileTransferManager.Stage.SENDING
        // Sending may start from discovered devices: the send dialog asks for the
        // explicit path (Bluetooth/Netzwerk) and then for a found device.
        val canSend = !busy
        fileSendButton.isEnabled = canSend
        fileSendButton.alpha = if (canSend) 1f else 0.45f
        fileSendButton.text = when (outgoing.stage) {
            FileTransferManager.Stage.PREPARING -> "Datei wird vorbereitet …"
            FileTransferManager.Stage.WAITING_FOR_ACCEPT -> "Warte auf Annahme …"
            FileTransferManager.Stage.SENDING -> "Datei wird gesendet …"
            else -> "Datei senden"
        }
        nfcSendButton?.let { button ->
            val nfcReady = ready && !busy && nfcCoordinator?.hasHardware == true
            button.isEnabled = nfcReady
            button.alpha = if (nfcReady) 1f else 0.45f
            button.text = if (nfcCoordinator?.isSendArmed == true)
                "NFC-Senden aktiv – Gerät antippen"
            else "Mit NFC senden"
        }
        val incomingOffer = incoming.offer
        val fraction: Double? = when {
            outgoing.stage == FileTransferManager.Stage.SENDING && outgoing.size > 0L ->
                outgoing.sentBytes.toDouble() / outgoing.size.toDouble()
            incoming.stage == FileTransferManager.Stage.RECEIVING && incomingOffer != null && incomingOffer.size > 0L ->
                incoming.receivedBytes.toDouble() / incomingOffer.size.toDouble()
            else -> null
        }
        if (fraction != null) {
            fileProgress.visibility = View.VISIBLE
            fileProgress.progress = (fraction.coerceIn(0.0, 1.0) * 1000).toInt()
        } else {
            fileProgress.visibility = View.GONE
        }
    }

    private fun showFileOfferDialog(offer: FileTransferRules.IncomingFileOffer) {
        if (isFinishing || isDestroyed) return
        fileOfferDialog?.dismiss()
        val dialogContext = ContextThemeWrapper(this, R.style.EcosysDialogTheme)
        val peer = activeTransport?.peerName ?: "Die Gegenstelle"
        val message = "$peer möchte ${offer.fileName} (${FileTransferRules.formatSize(offer.size)}) senden.\n\n" +
            "Erst nach deiner Annahme werden Daten übertragen und in einem geschützten Bereich zwischengespeichert. Es gibt keine Zustellbestätigung."
        val dialog = AlertDialog.Builder(dialogContext)
            .setTitle("Dateiangebot empfangen")
            .setMessage(message)
            .setPositiveButton("Annehmen") { _, _ -> fileTransferManager?.acceptIncoming(offer.transferId) }
            .setNegativeButton("Ablehnen") { _, _ -> fileTransferManager?.rejectIncoming(offer.transferId) }
            .setOnCancelListener { fileTransferManager?.rejectIncoming(offer.transferId) }
            .create()
        dialog.setOnShowListener {
            dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.setTextColor(color(R.color.ecosys_accent))
            dialog.getButton(AlertDialog.BUTTON_NEGATIVE)?.setTextColor(color(R.color.ecosys_muted))
        }
        fileOfferDialog = dialog
        dialog.show()
    }

    private fun buildClipboardCard(): View {
        val card = cardContainer()

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(iconTile(R.drawable.ic_clipboard, 36, color(R.color.ecosys_accent), 18))
        val headerTexts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        headerTexts.addView(label("Text zwischen den Geräten teilen", R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
        clipboardDetail = label(
            "Verbinde zuerst ein Gerät.",
            R.dimen.text_caption,
            color(R.color.ecosys_muted)
        ).apply {
            setPadding(0, 3.dp, 0, 0)
            setLineSpacing(2.dp.toFloat(), 1f)
        }
        headerTexts.addView(clipboardDetail)
        header.addView(headerTexts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(header)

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

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        header.addView(iconTile(R.drawable.ic_history, 36, color(R.color.ecosys_accent), 18))
        val headerTexts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        headerTexts.addView(label(getString(R.string.known_devices_title), R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
        confirmedDevicesDetail = label("", R.dimen.text_caption, color(R.color.ecosys_muted)).apply {
            setPadding(0, 3.dp, 0, 0)
            setLineSpacing(2.dp.toFloat(), 1f)
        }
        headerTexts.addView(confirmedDevicesDetail)
        header.addView(headerTexts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        card.addView(header)

        confirmedDevicesContainer = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        card.addView(confirmedDevicesContainer, topMargin(6))

        card.addView(divider(), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1.dp).apply {
            topMargin = 12.dp
            bottomMargin = 12.dp
        })

        val legacyHeader = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        legacyHeader.addView(label("Frühere Verbindungen", R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
        knownPeersDetail = label("", R.dimen.text_caption, color(R.color.ecosys_muted)).apply {
            setPadding(0, 3.dp, 0, 0)
            setLineSpacing(2.dp.toFloat(), 1f)
        }
        legacyHeader.addView(knownPeersDetail)
        card.addView(legacyHeader)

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
        activityText = label("Noch keine Aktivität.", R.dimen.text_caption, color(R.color.ecosys_muted), mono = true).apply {
            setLineSpacing(4.dp.toFloat(), 1f)
        }
        card.addView(activityText)
        return card
    }

    // ------------------------------------------------------------ helpers

    private fun cardContainer(): LinearLayout = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(
            resources.getDimensionPixelSize(R.dimen.card_padding),
            resources.getDimensionPixelSize(R.dimen.card_padding),
            resources.getDimensionPixelSize(R.dimen.card_padding),
            resources.getDimensionPixelSize(R.dimen.card_padding)
        )
        background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_glass_card)
    }

    private fun label(
        text: String,
        textSizeRes: Int,
        textColor: Int,
        medium: Boolean = false,
        mono: Boolean = false
    ): TextView = TextView(this).apply {
        this.text = text
        setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(textSizeRes))
        setTextColor(textColor)
        includeFontPadding = false
        typeface = when {
            mono -> Typeface.create(Typeface.MONOSPACE, Typeface.NORMAL)
            medium -> Typeface.create("sans-serif-medium", Typeface.NORMAL)
            else -> Typeface.create("sans-serif", Typeface.NORMAL)
        }
    }

    private fun sectionLabel(text: String): TextView =
        label(text, R.dimen.text_section, color(R.color.ecosys_muted), medium = true).apply {
            letterSpacing = 0.12f
        }

    private fun appMark(sizeDp: Int): ImageView = ImageView(this).apply {
        setImageResource(R.mipmap.ic_launcher)
        scaleType = ImageView.ScaleType.FIT_CENTER
        contentDescription = getString(R.string.brand_mark_description)
        clipToOutline = true
        outlineProvider = object : ViewOutlineProvider() {
            override fun getOutline(view: View, outline: Outline) {
                val radius = resources.getDimension(R.dimen.radius_md)
                outline.setRoundRect(0, 0, view.width, view.height, radius)
            }
        }
    }

    private fun iconView(iconRes: Int, sizeDp: Int, tint: Int): ImageView = ImageView(this).apply {
        setImageResource(iconRes)
        scaleType = ImageView.ScaleType.FIT_CENTER
        setColorFilter(tint, PorterDuff.Mode.SRC_IN)
        importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
    }

    private fun iconTile(iconRes: Int, sizeDp: Int, tint: Int, iconSizeDp: Int): FrameLayout =
        FrameLayout(this).apply {
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_icon_tile)
            addView(
                iconView(iconRes, iconSizeDp, tint),
                FrameLayout.LayoutParams(iconSizeDp.dp, iconSizeDp.dp, Gravity.CENTER)
            )
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        }.also { tile ->
            tile.layoutParams = LinearLayout.LayoutParams(sizeDp.dp, sizeDp.dp)
        }

    private fun divider(): View = View(this).apply {
        setBackgroundColor(color(R.color.ecosys_divider))
        layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1.dp)
    }

    private fun actionButton(text: String, primary: Boolean, iconRes: Int? = null): Button = Button(this).apply {
        this.text = text
        isAllCaps = false
        includeFontPadding = false
        setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_body))
        typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
        val touch = resources.getDimensionPixelSize(R.dimen.touch_target)
        minHeight = touch
        minimumHeight = touch
        minWidth = 0
        minimumWidth = 0
        stateListAnimator = null
        backgroundTintList = null
        setPadding(16.dp, 10.dp, 16.dp, 10.dp)
        gravity = Gravity.CENTER
        setTextColor(color(if (primary) R.color.ecosys_on_accent else R.color.ecosys_ink))
        background = ContextCompat.getDrawable(
            this@MainActivity,
            if (primary) R.drawable.bg_button_primary else R.drawable.bg_button_secondary
        )
        foreground = ContextCompat.getDrawable(this@MainActivity, R.drawable.focus_ring)
        isFocusable = true
        if (iconRes != null) {
            val tint = color(if (primary) R.color.ecosys_on_accent else R.color.ecosys_accent)
            val icon = ContextCompat.getDrawable(this@MainActivity, iconRes)?.mutate()
            icon?.setTint(tint)
            setCompoundDrawablesWithIntrinsicBounds(icon, null, null, null)
            compoundDrawablePadding = 8.dp
        }
    }

    private fun compactButton(text: String, primary: Boolean): Button = actionButton(text, primary).apply {
        setPadding(12.dp, 8.dp, 12.dp, 8.dp)
        setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_small))
    }

    private fun rebuildDeviceList() {
        devicesContainer.removeAllViews()

        if (!hasScannedBt && !hasScannedLan && knownDevices.isEmpty() && knownLanDevices.isEmpty()) {
            val empty = LinearLayout(this).apply {
                orientation = LinearLayout.VERTICAL
                gravity = Gravity.CENTER_HORIZONTAL
                setPadding(12.dp, 14.dp, 12.dp, 14.dp)
            }
            empty.addView(iconView(R.drawable.ic_devices, 26, color(R.color.ecosys_faint)))
            empty.addView(
                label(
                    "Noch nicht gesucht – tippe auf „Bluetooth“ oder „Netzwerk“.",
                    R.dimen.text_small,
                    color(R.color.ecosys_muted)
                ).apply {
                    gravity = Gravity.CENTER
                    setPadding(0, 8.dp, 0, 0)
                }
            )
            devicesContainer.addView(empty)
            return
        }

        fun addSectionHeader(title: String, topGap: Int) {
            if (topGap > 0) {
                devicesContainer.addView(divider(), LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    1.dp
                ).apply { topMargin = topGap.dp })
            }
            devicesContainer.addView(sectionLabel(title).apply {
                setPadding(0, 12.dp, 0, 4.dp)
            })
        }

        fun addEmptyNote(text: String) {
            devicesContainer.addView(
                label(text, R.dimen.text_small, color(R.color.ecosys_muted)).apply {
                    setPadding(0, 6.dp, 0, 8.dp)
                }
            )
        }

        if (hasScannedBt || knownDevices.isNotEmpty()) {
            addSectionHeader("BLUETOOTH", 0)
            if (knownDevices.isEmpty()) {
                addEmptyNote("Keine Geräte über Bluetooth gefunden")
            } else {
                var first = true
                for (device in knownDevices.values) {
                    if (!first) {
                        devicesContainer.addView(divider(), LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            1.dp
                        ).apply {
                            topMargin = 10.dp
                            bottomMargin = 10.dp
                        })
                    }
                    first = false
                    devicesContainer.addView(deviceRow(device))
                }
            }
        }

        if (hasScannedLan || knownLanDevices.isNotEmpty()) {
            addSectionHeader("NETZWERK", 8)
            if (knownLanDevices.isEmpty()) {
                addEmptyNote("Keine Geräte im Netzwerk gefunden")
            } else {
                var first = true
                for (device in knownLanDevices.values) {
                    if (!first) {
                        devicesContainer.addView(divider(), LinearLayout.LayoutParams(
                            ViewGroup.LayoutParams.MATCH_PARENT,
                            1.dp
                        ).apply {
                            topMargin = 10.dp
                            bottomMargin = 10.dp
                        })
                    }
                    first = false
                    devicesContainer.addView(lanDeviceRow(device))
                }
            }
        }
    }

    @SuppressLint("MissingPermission")
    private fun deviceRow(device: BluetoothDevice): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        row.addView(iconTile(R.drawable.ic_phone, 38, color(R.color.ecosys_accent), 19))

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 8.dp, 0)
        }
        texts.addView(
            label(device.name ?: "Unbekanntes Gerät", R.dimen.text_body, color(R.color.ecosys_ink), medium = true)
        )
        texts.addView(
            label("Bluetooth Classic · RFCOMM", R.dimen.text_caption, color(R.color.ecosys_muted))
                .apply { setPadding(0, 2.dp, 0, 0) }
        )
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val connect = compactButton("Verbinden", primary = true).apply {
            contentDescription = "${getString(R.string.cd_connect_device)}: ${device.name ?: "Unbekanntes Gerät"}"
        }
        connect.setOnClickListener {
            clearPendingSend()
            connectTransport(TransportPath.BLUETOOTH, btDevice = device)
        }
        row.addView(connect)
        return row
    }

    private fun lanDeviceRow(device: LanDevice): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }

        row.addView(iconTile(R.drawable.ic_link, 38, color(R.color.ecosys_accent), 19))

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 8.dp, 0)
        }
        texts.addView(
            label(device.name, R.dimen.text_body, color(R.color.ecosys_ink), medium = true)
        )
        texts.addView(
            label("Netzwerk · gleiches WLAN · ${device.platform}", R.dimen.text_caption, color(R.color.ecosys_muted))
                .apply { setPadding(0, 2.dp, 0, 0) }
        )
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))

        val connect = compactButton("Verbinden", primary = true).apply {
            contentDescription = "${getString(R.string.cd_connect_device)}: ${device.name}"
        }
        connect.setOnClickListener {
            clearPendingSend()
            connectTransport(TransportPath.NETWORK, lanDevice = device)
        }
        row.addView(connect)
        return row
    }

    // --------------------------------------------------------- behaviour

    @SuppressLint("MissingPermission")
    private fun startBluetooth() {
        val adapter = getSystemService(BluetoothManager::class.java)?.adapter
        if (adapter == null) {
            bluetoothReady = false
            setStatus("Bluetooth wird nicht unterstützt")
            updateOverview()
            return
        }
        if (!adapter.isEnabled) {
            bluetoothReady = false
            setStatus("Bluetooth ist ausgeschaltet")
            updateOverview()
            return
        }
        bluetoothReady = true
        if (btTransport == null) {
            val created = BluetoothTransport(
                adapter = adapter,
                onState = { state ->
                    runOnUiThread {
                        val current = btTransport
                        if (activeTransport === current || activeTransport == null) {
                            handleTransportState(current, state)
                        }
                    }
                },
                onConnected = { connected ->
                    // Invalidate queued clipboard values and end the old peer session before
                    // the UI thread catches up. The new Noise handshake callback can then
                    // authenticate its peer without racing a delayed UI reset.
                    clipboardSessionGeneration.incrementAndGet()
                    clipboardCoordinator?.onSessionEnded()
                    val current = btTransport
                    if (activeTransport === current) {
                        handleTransportConnected(current, connected)
                    }
                },
                noiseCore = nativeNoise,
                noiseIdentity = noiseIdentity,
                identityStore = noiseIdentityStore,
                requestPairingApproval = ::requestNoisePairingApproval,
                onMessageReceived = ::handleSecureMessage,
                onPeerAuthenticated = { peerId -> clipboardCoordinator?.onPeerAuthenticated(peerId) }
            )
            btTransport = created
            if (activeTransport == null) activeTransport = created
            created.startServer()
            updateOverview()
        } else {
            setStatus("Bereit für Geräte in der Nähe")
        }
    }

    private fun startLanTransport() {
        if (lanTransport != null) return
        val created = LanTransport(
            onState = { state ->
                runOnUiThread {
                    val current = lanTransport
                    if (activeTransport === current || activeTransport == null) {
                        handleTransportState(current, state)
                    }
                }
            },
            onConnected = { connected ->
                clipboardSessionGeneration.incrementAndGet()
                clipboardCoordinator?.onSessionEnded()
                val current = lanTransport
                if (activeTransport === current) {
                    handleTransportConnected(current, connected)
                }
            },
            noiseCore = nativeNoise,
            noiseIdentity = noiseIdentity,
            identityStore = noiseIdentityStore,
            requestPairingApproval = ::requestNoisePairingApproval,
            onMessageReceived = ::handleSecureMessage,
            onPeerAuthenticated = { peerId -> clipboardCoordinator?.onPeerAuthenticated(peerId) }
        )
        lanTransport = created
        if (activeTransport == null) activeTransport = created
        created.startServer()
        updateOverview()
    }

    private fun handleTransportState(source: EcosysTransport?, state: String) {
        setStatus(state)
        addLog(state)
        updateSecureSendButton()
        updateDeviceBar()
        val authenticated = state.startsWith("Noise XX authentifiziert") ||
            state.startsWith("Noise XX und verschlüsselte Gerätebestätigung erfolgreich")
        if (authenticated) {
            connectionDetail.text = "Geräte authentifiziert · verschlüsselte Nachrichten bereit."
            recordAuthenticatedKnownDevice(source)
            val path = source?.path
            if (path != null && pendingSendPath == path) flushPendingSend(path)
            val pendingShare = pendingNfcSendUri
            if (pendingShare != null) {
                pendingNfcSendUri = null
                armNfcSend(pendingShare)
            }
        }
    }

    private fun handleTransportConnected(source: EcosysTransport?, connected: Boolean) {
        val pathLabel = source?.path?.label ?: "Bluetooth"
        runOnUiThread {
            if (activeTransport !== source) return@runOnUiThread
            fileTransferManager?.onSessionEnded()
            clearPendingRemoteClipboard()
            updateConnectionButtons(connected)
            val now = source?.peerName
            connectionTitle.text = if (connected && now != null) now else "Kein Gerät verbunden"
            connectionDetail.text = if (connected)
                "$pathLabel verbunden · Noise-XX-Handshake und SAS-Prüfung laufen."
            else "Wähle oben ein Gerät aus, um eine Verbindung aufzubauen."
            if (!connected) {
                currentPeerPlatform = null
                pendingDeviceName = null
                if (pendingSendPath != null) clearPendingSend()
            }
            updateDeviceBar()
            setStatus(if (connected) "Verbunden über $pathLabel · prüfe sichere Identität …" else "Bereit für Geräte in der Nähe")
            renderKnownPeers()
            updateClipboardUi()
        }
    }

    @SuppressLint("MissingPermission")
    private fun connectTransport(
        path: TransportPath,
        btDevice: BluetoothDevice? = null,
        lanDevice: LanDevice? = null
    ) {
        val target: EcosysTransport = when (path) {
            TransportPath.BLUETOOTH -> btTransport ?: run {
                setStatus("Bluetooth ist nicht verfügbar")
                clearPendingSend()
                return
            }
            TransportPath.NETWORK -> lanTransport ?: run {
                setStatus("Netzwerk ist nicht verfügbar")
                clearPendingSend()
                return
            }
        }
        val other: EcosysTransport? = if (target === btTransport) lanTransport else btTransport
        activeTransport = target
        if (other?.isConnected == true) other.disconnect()
        if (target.canSendSecurePayload) {
            if (pendingSendPath == path) flushPendingSend(path)
            return
        }
        if (target.isConnected) return
        when (path) {
            TransportPath.BLUETOOTH -> {
                val device = btDevice ?: run {
                    setStatus("Kein Bluetooth-Gerät ausgewählt")
                    return
                }
                val transport = btTransport ?: return
                currentPeerPlatform = null
                pendingDeviceName = device.name
                updateDeviceBar()
                transport.connect(device)
                setStatus("Verbinde über Bluetooth mit ${device.name ?: "Gerät"} …")
            }
            TransportPath.NETWORK -> {
                val device = lanDevice ?: run {
                    setStatus("Kein Netzwerk-Gerät ausgewählt")
                    return
                }
                currentPeerPlatform = null
                pendingDeviceName = device.name
                updateDeviceBar()
                lanTransport?.connect(device)
            }
        }
    }

    private fun promptSendPath(onChosen: (TransportPath) -> Unit) {
        if (isFinishing || isDestroyed) return
        val labels = arrayOf(TransportPath.BLUETOOTH.label, TransportPath.NETWORK.label)
        AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
            .setTitle("Senden über")
            .setItems(labels) { _, which ->
                onChosen(if (which == 0) TransportPath.BLUETOOTH else TransportPath.NETWORK)
            }
            .setNegativeButton("Abbrechen", null)
            .show()
    }

    private fun startSendOverPath(path: TransportPath, uri: Uri? = null, text: String? = null) {
        clearPendingSend()
        pendingSendPath = path
        pendingSendText = text
        pendingSendUri = uri
        val current = activeTransport
        if (current?.path == path && current.canSendSecurePayload) {
            flushPendingSend(path)
            return
        }
        if (current?.path == path && current.isConnected) {
            setStatus("Warte auf die sichere Verbindung über ${path.label} …")
            return
        }
        showDevicePickerForSend(path)
    }

    private fun showDevicePickerForSend(path: TransportPath) {
        if (isFinishing || isDestroyed) return
        if (path == TransportPath.BLUETOOTH) {
            val devices = knownDevices.values.toList()
            if (devices.isEmpty()) {
                clearPendingSend()
                setStatus("Keine Geräte über Bluetooth gefunden – starte zuerst die Bluetooth-Suche")
                return
            }
            val labels = devices.map { it.name ?: "Unbekanntes Gerät" }.toTypedArray()
            AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
                .setTitle("Gerät auswählen · Bluetooth")
                .setItems(labels) { _, which ->
                    connectTransport(TransportPath.BLUETOOTH, btDevice = devices[which])
                }
                .setNegativeButton("Abbrechen") { _, _ -> clearPendingSend() }
                .setOnCancelListener { clearPendingSend() }
                .show()
        } else {
            val devices = knownLanDevices.values.toList()
            if (devices.isEmpty()) {
                clearPendingSend()
                setStatus("Keine Geräte im Netzwerk gefunden – starte zuerst die Netzwerk-Suche")
                return
            }
            val labels = devices.map { it.name }.toTypedArray()
            AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
                .setTitle("Gerät auswählen · Netzwerk")
                .setItems(labels) { _, which ->
                    connectTransport(TransportPath.NETWORK, lanDevice = devices[which])
                }
                .setNegativeButton("Abbrechen") { _, _ -> clearPendingSend() }
                .setOnCancelListener { clearPendingSend() }
                .show()
        }
    }

    private fun flushPendingSend(path: TransportPath) {
        if (pendingSendPath != path) return
        val text = pendingSendText
        val uri = pendingSendUri
        clearPendingSend()
        when {
            text != null -> sendTextMessage(text)
            uri != null -> {
                setStatus("Sichere Verbindung über ${path.label} · Datei wird gesendet")
                fileTransferManager?.startSend(uri)
            }
        }
        updateFileUi()
    }

    private fun clearPendingSend() {
        pendingSendPath = null
        pendingSendText = null
        pendingSendUri = null
    }

    /**
     * The SAS is derived by the Rust Noise XX core. Both devices must display
     * the same value and receive explicit local approval for a first pairing.
     */
    private fun requestNoisePairingApproval(sas: String): Boolean {
        val completed = CountDownLatch(1)
        val approved = AtomicBoolean(false)
        runOnUiThread {
            if (isFinishing || isDestroyed) {
                completed.countDown()
            } else {
                val dialogContext = ContextThemeWrapper(this, R.style.EcosysDialogTheme)
                val content = LinearLayout(this).apply {
                    orientation = LinearLayout.VERTICAL
                    setPadding(24.dp, 8.dp, 24.dp, 8.dp)
                }
                content.addView(
                    label(
                        "Vergleiche diesen Sicherheitscode mit dem anderen Gerät. Beide Geräte müssen denselben Code anzeigen und ihn bestätigen. Erst dann wird die Verbindung hergestellt.",
                        R.dimen.text_small,
                        color(R.color.ecosys_muted)
                    ).apply { setLineSpacing(3.dp.toFloat(), 1f) }
                )
                val code = label(sas, R.dimen.text_display, color(R.color.ecosys_accent), medium = true, mono = true).apply {
                    setTextSize(TypedValue.COMPLEX_UNIT_SP, 26f)
                    letterSpacing = 0.14f
                    gravity = Gravity.CENTER
                    setPadding(16.dp, 14.dp, 16.dp, 14.dp)
                    background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_glass_accent)
                }
                content.addView(code, topMargin(16))

                val coordinator = nfcCoordinator
                val nfcAvailable = coordinator?.hasHardware == true
                val nfcStatus = label(
                    if (nfcAvailable) "Optional: Geräte aneinanderhalten, um den Code per NFC zu bestätigen."
                    else "NFC ist auf diesem Gerät nicht verfügbar. Der Code muss manuell bestätigt werden.",
                    R.dimen.text_small,
                    color(R.color.ecosys_muted)
                ).apply {
                    setPadding(0, 14.dp, 0, 0)
                    setLineSpacing(3.dp.toFloat(), 1f)
                }
                content.addView(nfcStatus)
                val nfcButton = actionButton("Mit NFC authentifizieren", primary = false, iconRes = R.drawable.ic_link).apply {
                    isEnabled = nfcAvailable
                    alpha = if (nfcAvailable) 1f else 0.45f
                }
                content.addView(nfcButton, topMargin(8))

                val dialogRef = arrayOfNulls<AlertDialog>(1)
                val finishDialog: (Boolean) -> Unit = { value ->
                    approved.set(value)
                    completed.countDown()
                    dialogRef[0]?.let { open -> if (open.isShowing) open.dismiss() }
                }
                nfcButton.setOnClickListener {
                    if (coordinator?.armPairing(sas) == true) {
                        nfcButton.isEnabled = false
                        nfcStatus.text = "NFC aktiv – halte die Geräte aneinander."
                    } else {
                        nfcStatus.text = "NFC konnte nicht aktiviert werden. Prüfe, ob NFC eingeschaltet ist."
                    }
                }

                val dialog = AlertDialog.Builder(dialogContext)
                    .setTitle("Sicheres Gerät koppeln?")
                    .setView(content)
                    .setPositiveButton("Code stimmt überein") { _, _ ->
                        approved.set(true)
                        completed.countDown()
                    }
                    .setNegativeButton("Ablehnen") { _, _ -> completed.countDown() }
                    .setOnCancelListener { completed.countDown() }
                    .create()
                dialogRef[0] = dialog
                dialog.setOnShowListener {
                    dialog.getButton(AlertDialog.BUTTON_POSITIVE)?.setTextColor(color(R.color.ecosys_accent))
                    dialog.getButton(AlertDialog.BUTTON_NEGATIVE)?.setTextColor(color(R.color.ecosys_muted))
                }
                dialog.setOnDismissListener {
                    pairingDialogApprover = null
                    pairingDialogStatus = null
                    pairingDialogNfcReset = null
                    coordinator?.disarmPairing()
                }
                pairingDialogApprover = { finishDialog(true) }
                pairingDialogStatus = { message -> if (dialog.isShowing) nfcStatus.text = message }
                pairingDialogNfcReset = {
                    nfcButton.isEnabled = nfcAvailable
                    nfcStatus.text = if (nfcAvailable)
                        "NFC angehalten – zum Fortsetzen „Mit NFC authentifizieren“ antippen."
                    else "NFC ist auf diesem Gerät nicht verfügbar. Der Code muss manuell bestätigt werden."
                }
                dialog.show()
                if (coordinator != null && coordinator.isPairingModeActive) {
                    if (coordinator.armPairing(sas)) {
                        nfcButton.isEnabled = false
                        nfcStatus.text = "NFC aktiv – halte die Geräte aneinander."
                    }
                }
            }
        }
        return completed.await(120, TimeUnit.SECONDS) && approved.get()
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
        hasScannedBt = true
        btScanning = true
        rebuildDeviceList()
        updateScanButtons()
        updateDeviceCount()
        if (adapter.isDiscovering) adapter.cancelDiscovery()
        val started = adapter.startDiscovery()
        if (!started) {
            btScanning = false
            updateScanButtons()
            updateDeviceCount()
            scanProgress.visibility = View.GONE
            setStatus("Bluetooth-Suche konnte nicht gestartet werden")
        }
    }

    private fun startLanDiscovery() {
        if (lanScanning) return
        lanScanning = true
        hasScannedLan = true
        knownLanDevices.clear()
        updateScanButtons()
        updateDeviceCount()
        rebuildDeviceList()
        setStatus("Suche nach Geräten im Netzwerk …")
        LanDiscovery.scan { devices ->
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                lanScanning = false
                knownLanDevices.clear()
                for (device in devices) knownLanDevices[device.id] = device
                updateScanButtons()
                rebuildDeviceList()
                updateDeviceCount()
                setStatus(
                    if (knownLanDevices.isEmpty()) "Keine Geräte im Netzwerk gefunden"
                    else "${knownLanDevices.size} Gerät${if (knownLanDevices.size == 1) "" else "e"} im Netzwerk gefunden"
                )
                addLog("Netzwerk-Suche: ${knownLanDevices.size} Gerät(e)")
                updateOverview()
            }
        }
    }

    private fun updateScanButtons() {
        if (!::btScanButton.isInitialized || !::lanScanButton.isInitialized) return
        btScanButton.isEnabled = !btScanning
        btScanButton.alpha = if (btScanning) 0.55f else 1f
        btScanButton.text = if (btScanning) "Suche …" else "Bluetooth"
        lanScanButton.isEnabled = !lanScanning
        lanScanButton.alpha = if (lanScanning) 0.55f else 1f
        lanScanButton.text = if (lanScanning) "Suche …" else "Netzwerk"
    }

    private fun updateDeviceCount() {
        if (!::deviceCountText.isInitialized) return
        deviceCountText.text = when {
            btScanning -> "Bluetooth-Suche läuft …"
            lanScanning -> "Netzwerk-Suche läuft …"
            !hasScannedBt && !hasScannedLan -> "Noch nicht gesucht"
            else -> "${knownDevices.size} über Bluetooth · ${knownLanDevices.size} über Netzwerk gefunden"
        }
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
        // Rust has already bound this validated sender to the authenticated Noise static key.
        val sender = envelope.optString("sender")
        val authenticatedPeer = activeTransport?.authenticatedPeerDeviceId
        if (sender.isNotEmpty() && (authenticatedPeer == null || authenticatedPeer == sender)) {
            clipboardCoordinator?.onPeerAuthenticated(sender)
        }
        when (kind) {
            "clipboard.state" -> {
                clipboardCoordinator?.onRemoteState(
                    payload.optBoolean("enabled", false),
                    payload.optInt("maxChars", 0)
                )
                return
            }
            "clipboard.set" -> {
                clipboardCoordinator?.onRemoteSet(
                    payload.optString("format"),
                    payload.optString("text"),
                    payload.optString("hash"),
                    payload.optInt("bytes", -1)
                )
                return
            }
        }
        // File transfer handlers run on the RFCOMM reader thread; the manager posts UI updates.
        when (kind) {
            "file.start" -> {
                FileTransferRules.parseOffer(payload)?.let { fileTransferManager?.onFileOffer(it) }
                return
            }
            "file.accept" -> {
                payload.optString("transferId").takeIf { it.isNotEmpty() }?.let { fileTransferManager?.onFileAccept(it) }
                return
            }
            "file.reject" -> {
                payload.optString("transferId").takeIf { it.isNotEmpty() }?.let { fileTransferManager?.onFileReject(it) }
                return
            }
            "file.chunk" -> {
                val transferId = payload.optString("transferId")
                val index = payload.optInt("index", -1)
                val data = payload.optString("data")
                if (transferId.isNotEmpty() && index >= 0 && data.isNotEmpty()) {
                    fileTransferManager?.onFileChunk(transferId, index, data)
                }
                return
            }
            "file.complete" -> {
                val transferId = payload.optString("transferId")
                val sha256 = payload.optString("sha256")
                if (transferId.isNotEmpty() && sha256.isNotEmpty()) {
                    fileTransferManager?.onFileComplete(transferId, sha256)
                }
                return
            }
        }
        val action: () -> Unit = when (kind) {
            "hello" -> {
                val deviceName = payload.optString("deviceName", "Ecosys-Gerät")
                val platform = payload.optString("platform", "unbekannte Plattform")
                ({
                    currentPeerPlatform = platform
                    connectionDetail.text = "$deviceName ($platform) · Noise-authentifizierter Peer"
                    setStatus("$deviceName ist sicher verbunden")
                    addLog("Sicheres Hello von $deviceName ($platform)")
                    updateDeviceBar()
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
        if (activeTransport?.canSendSecurePayload != true) {
            setStatus("Wähle beim Senden Bluetooth oder Netzwerk – die Geräteauswahl folgt danach")
        }
        val dialogContext = ContextThemeWrapper(this, R.style.EcosysDialogTheme)
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(24.dp, 8.dp, 24.dp, 0)
        }
        val editor = EditText(this).apply {
            hint = "Nachricht eingeben"
            contentDescription = getString(R.string.cd_message_input)
            setTextColor(color(R.color.ecosys_ink))
            setHintTextColor(color(R.color.ecosys_faint))
            setTextSize(TypedValue.COMPLEX_UNIT_PX, resources.getDimension(R.dimen.text_body))
            background = ContextCompat.getDrawable(this@MainActivity, R.drawable.bg_input)
            foreground = ContextCompat.getDrawable(this@MainActivity, R.drawable.focus_ring)
            setPadding(14.dp, 12.dp, 14.dp, 12.dp)
            minLines = 3
            maxLines = 6
            gravity = Gravity.TOP or Gravity.START
            minHeight = resources.getDimensionPixelSize(R.dimen.input_min_height)
        }
        container.addView(editor)
        val errorText = label("", R.dimen.text_caption, color(R.color.ecosys_danger)).apply {
            visibility = View.GONE
            setPadding(4.dp, 6.dp, 4.dp, 0)
        }
        container.addView(errorText)

        val dialog = AlertDialog.Builder(dialogContext)
            .setTitle("Sichere Textnachricht")
            .setView(container)
            .setNegativeButton("Abbrechen", null)
            .setPositiveButton("Verschlüsselt senden", null)
            .create()
        dialog.setOnShowListener {
            val positive = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
            val negative = dialog.getButton(AlertDialog.BUTTON_NEGATIVE)
            positive?.setTextColor(color(R.color.ecosys_accent))
            negative?.setTextColor(color(R.color.ecosys_muted))
            positive?.isEnabled = editor.text.isNotBlank()
            if (positive != null) positive.alpha = if (positive.isEnabled) 1f else 0.45f
            editor.addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) = Unit
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    val ready = !s.isNullOrBlank()
                    positive?.isEnabled = ready
                    if (positive != null) positive.alpha = if (ready) 1f else 0.45f
                    errorText.visibility = View.GONE
                }
                override fun afterTextChanged(s: Editable?) = Unit
            })
            positive?.setOnClickListener {
                val body = editor.text.toString().trim()
                if (body.isEmpty()) {
                    errorText.text = "Bitte gib eine Nachricht ein."
                    errorText.visibility = View.VISIBLE
                } else {
                    dialog.dismiss()
                    promptSendPath { path -> startSendOverPath(path, text = body) }
                }
            }
            editor.requestFocus()
        }
        dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE)
        dialog.show()
    }

    private fun sendTextMessage(text: String) {
        val body = text.trim()
        if (body.isEmpty()) return
        if (activeTransport?.canSendSecurePayload != true) {
            setStatus(SecureSessionGate.BLOCKED_REASON)
            return
        }
        val core = nativeNoise ?: return
        val identity = noiseIdentity ?: return
        val messageId = UUID.randomUUID().toString().replace("-", "")
        var envelope: ByteArray? = null
        try {
            envelope = core.encodeTextMessage(identity.publicKey, messageId, System.currentTimeMillis(), body)
            if (activeTransport?.sendSecurePayload(envelope, messageId) == true) {
                addLog("Sichere Nachricht gesendet · warte auf Zustellbestätigung")
                setStatus("Textnachricht verschlüsselt gesendet")
            }
        } catch (error: Throwable) {
            val detail = error.message ?: error.javaClass.simpleName
            addLog("Sicherer Versand fehlgeschlagen: $detail")
            setStatus("Sicherer Versand fehlgeschlagen: $detail")
        } finally {
            envelope?.fill(0)
        }
    }

    private fun sendDeliveryReceipt(receivedId: String) {
        val core = nativeNoise ?: return
        val identity = noiseIdentity ?: return
        if (receivedId.isBlank() || activeTransport?.canSendSecurePayload != true) return
        var envelope: ByteArray? = null
        try {
            val receiptId = UUID.randomUUID().toString().replace("-", "")
            envelope = core.encodeDeliveryReceipt(identity.publicKey, receiptId, System.currentTimeMillis(), receivedId)
            if (activeTransport?.sendSecurePayload(envelope) != true) runOnUiThread { addLog("Zustellbestätigung konnte nicht gesendet werden") }
        } catch (error: Throwable) {
            runOnUiThread { addLog("Zustellbestätigung fehlgeschlagen: " + (error.message ?: error.javaClass.simpleName)) }
        } finally {
            envelope?.fill(0)
        }
    }

    private fun disconnect() {
        clearPendingSend()
        activeTransport?.disconnect()
        activeTransport = null
        currentPeerPlatform = null
        pendingDeviceName = null
        updateDeviceBar()
        clipboardSessionGeneration.incrementAndGet()
        clearPendingRemoteClipboard()
        clipboardCoordinator?.onSessionEnded()
        updateConnectionButtons(false)
        renderKnownPeers()
        updateClipboardUi()
    }

    // ---------------------------------------------------------- clipboard

    /** Encodes and sends clipboard.state only through the authenticated Rust frame path. */
    private fun sendClipboardState(enabled: Boolean, maxChars: Int): Boolean {
        val core = nativeNoise ?: return false
        val identity = noiseIdentity ?: return false
        if (activeTransport?.canSendSecurePayload != true) return false
        var envelope: ByteArray? = null
        return try {
            val messageId = UUID.randomUUID().toString().replace("-", "")
            envelope = core.encodeClipboardState(
                identity.publicKey, messageId, System.currentTimeMillis(), enabled, maxChars
            ) ?: return false
            activeTransport?.sendSecurePayload(envelope) == true
        } catch (_: Throwable) {
            false
        } finally {
            envelope?.fill(0)
        }
    }

    /** Encodes and sends clipboard.set only through the authenticated Rust frame path. */
    private fun sendClipboardSet(update: ClipboardUpdate): Boolean {
        val core = nativeNoise ?: return false
        val identity = noiseIdentity ?: return false
        if (activeTransport?.canSendSecurePayload != true) return false
        var envelope: ByteArray? = null
        return try {
            val messageId = UUID.randomUUID().toString().replace("-", "")
            envelope = core.encodeClipboardSet(
                identity.publicKey, messageId, System.currentTimeMillis(), update.text
            ) ?: return false
            activeTransport?.sendSecurePayload(envelope) == true
        } catch (_: Throwable) {
            false
        } finally {
            envelope?.fill(0)
        }
    }

    private fun clearPendingRemoteClipboard() {
        pendingRemoteClipboard = null
        pendingRemoteClipboardPeer = null
        pendingRemoteClipboardGeneration = -1L
    }

    /** Keeps a received value in memory only until the activity can write it safely. */
    private fun queueRemoteClipboard(text: String) {
        // Bind the value to the session and peer that passed validation before posting it.
        val generation = clipboardSessionGeneration.get()
        val peer = clipboardCoordinator?.snapshot()?.peerId ?: return
        runOnUiThread {
            if (isFinishing || isDestroyed) return@runOnUiThread
            if (generation != clipboardSessionGeneration.get()) return@runOnUiThread
            val snap = clipboardCoordinator?.snapshot() ?: return@runOnUiThread
            if (snap.peerId != peer || !snap.sharingEnabled) return@runOnUiThread
            if (activityResumed) {
                clearPendingRemoteClipboard()
                applyRemoteClipboard(text)
            } else {
                pendingRemoteClipboard = text
                pendingRemoteClipboardPeer = peer
                pendingRemoteClipboardGeneration = generation
            }
        }
    }

    private fun applyRemoteClipboard(text: String) {
        val manager = clipboardManager ?: return
        // The label is a constant; the clipboard text is never logged or persisted by Ecosys.
        manager.setPrimaryClip(ClipData.newPlainText("Ecosys", text))
        // Short notice without content, only when a remote value was actually applied.
        runCatching {
            Toast.makeText(this, getString(R.string.clipboard_received_notice), Toast.LENGTH_SHORT).show()
        }
    }

    /** Reads only plain text and only while the activity is resumed (Android 10+ restriction). */
    private fun readLocalClipboardText(): String? {
        if (!activityResumed) return null
        val clip = clipboardManager?.primaryClip ?: return null
        if (clip.itemCount == 0) return null
        val item = clip.getItemAt(0) ?: return null
        return item.text?.toString()
    }

    private fun scheduleClipboardPoll() {
        if (!activityResumed) return
        clipboardPoll?.let { clipboardHandler.removeCallbacks(it) }
        val runnable = Runnable {
            clipboardPoll = null
            if (activityResumed) shareLocalClipboard(force = false)
        }
        clipboardPoll = runnable
        clipboardHandler.postDelayed(runnable, CLIPBOARD_POLL_DELAY_MS)
    }

    private fun registerClipboardListener() {
        if (clipboardListenerRegistered) return
        val manager = clipboardManager ?: return
        val listener = ClipboardManager.OnPrimaryClipChangedListener { scheduleClipboardPoll() }
        runCatching { manager.addPrimaryClipChangedListener(listener) }.onSuccess {
            clipboardListener = listener
            clipboardListenerRegistered = true
        }
    }

    private fun unregisterClipboardListener() {
        clipboardPoll?.let { clipboardHandler.removeCallbacks(it) }
        clipboardPoll = null
        val manager = clipboardManager
        val listener = clipboardListener
        if (manager != null && listener != null) {
            runCatching { manager.removePrimaryClipChangedListener(listener) }
        }
        clipboardListener = null
        clipboardListenerRegistered = false
    }

    private fun shareLocalClipboard(force: Boolean = false) {
        val coordinator = clipboardCoordinator ?: return
        if (activeTransport?.canSendSecurePayload != true) {
            if (force) {
                setStatus(SecureSessionGate.BLOCKED_REASON)
                updateClipboardUi()
            }
            return
        }
        val text = readLocalClipboardText()
        if (!force) {
            if (coordinator.pollLocalClipboard(text) == ClipboardSendResult.SENT) {
                addLog("Zwischenablage verschlüsselt gesendet")
                setStatus("Zwischenablage verschlüsselt gesendet")
            }
            return
        }
        val result = coordinator.sendNow(text)
        when (result) {
            ClipboardSendResult.SENT -> {
                addLog("Zwischenablage verschlüsselt gesendet")
                setStatus("Zwischenablage verschlüsselt gesendet")
            }
            ClipboardSendResult.NOT_READY -> setStatus(SecureSessionGate.BLOCKED_REASON)
            ClipboardSendResult.NOT_ALLOWED -> setStatus("Aktiviere zuerst das Teilen für dieses Gerät.")
            ClipboardSendResult.WAITING_FOR_PEER -> setStatus("Teilen ist beim anderen Gerät noch nicht aktiv.")
            ClipboardSendResult.TOO_LARGE -> setStatus("Der Text ist für das andere Gerät zu groß.")
            ClipboardSendResult.INVALID -> setStatus("Keine geeignete Text-Zwischenablage vorhanden.")
            ClipboardSendResult.SEND_FAILED -> setStatus("Zwischenablage konnte nicht sicher gesendet werden.")
            ClipboardSendResult.IGNORED -> Unit
        }
        updateClipboardUi()
    }

    private fun toggleClipboardSharing() {
        val coordinator = clipboardCoordinator ?: return
        val enabled = coordinator.toggleSharing()
        if (enabled == null) {
            setStatus(
                if (activeTransport?.canSendSecurePayload == true) "Warte auf die authentifizierte Geräte-ID."
                else SecureSessionGate.BLOCKED_REASON
            )
        } else if (enabled) {
            addLog("Zwischenablage für dieses Gerät freigegeben")
            setStatus("Zwischenablage für dieses Gerät freigegeben")
        } else {
            clearPendingRemoteClipboard()
            addLog("Zwischenablage-Freigabe für dieses Gerät entzogen")
            setStatus("Zwischenablage-Freigabe entzogen")
        }
        updateClipboardUi()
    }

    private fun updateClipboardUi() {
        if (!::clipboardDetail.isInitialized || !::clipboardToggle.isInitialized || !::clipboardSendButton.isInitialized) return
        val connected = activeTransport?.isConnected == true
        val snap = clipboardCoordinator?.snapshot()
        val ready = snap?.sessionReady == true
        val peerKnown = snap?.peerId != null

        val canToggle = snap?.canEnable == true
        clipboardToggle.isEnabled = canToggle
        clipboardToggle.alpha = if (canToggle) 1f else 0.45f
        clipboardToggle.text = when {
            !ready || !peerKnown -> "Teilen nicht verfügbar"
            snap?.sharingEnabled == true -> "Teilen deaktivieren"
            else -> "Teilen aktivieren"
        }

        val canSendNow = snap?.canSendNow == true
        clipboardSendButton.isEnabled = canSendNow
        clipboardSendButton.alpha = if (canSendNow) 1f else 0.45f

        val peer = activeTransport?.peerName ?: "das andere Gerät"
        clipboardDetail.text = when {
            !connected -> "Verbinde zuerst ein Gerät."
            !ready -> StatusMessage.friendly(SecureSessionGate.BLOCKED_REASON)
            !peerKnown -> "Sicherer Kanal aktiv · warte auf die authentifizierte Geräte-ID …"
            snap?.sharingEnabled != true ->
                "Teilen ist für dieses Gerät aus. Aktiviere es, um Text nur mit deinem gekoppelten Gerät zu teilen."
            snap?.remoteEnabled == true ->
                "Teilen aktiv · Text wird verschlüsselt mit $peer ausgetauscht. Automatisch nur bei geöffneter App."
            else -> "Teilen aktiv · warte darauf, dass $peer ebenfalls teilt."
        }
    }

    private fun updateConnectionButtons(connected: Boolean) {
        if (!::disconnectButton.isInitialized) return
        updateSecureSendButton()
        disconnectButton.isEnabled = connected
        disconnectButton.alpha = if (connected) 1f else 0.45f
        updateClipboardUi()
        connectionDot.background = ContextCompat.getDrawable(
            this,
            if (connected) R.drawable.dot_success else R.drawable.dot_idle
        )
        updateOverview()
    }

    private fun setStatus(text: String) {
        if (::statusText.isInitialized) {
            val display = StatusMessage.friendly(text)
            val tone = StatusMessage.toneFor(text)
            val changed = statusText.text?.toString() != display
            statusText.text = display
            statusDot.background = ContextCompat.getDrawable(this, dotFor(tone))
            if (changed) animateStatusText()
        }
        if (::sendButton.isInitialized) updateSecureSendButton()
        if (::overviewConnectionValue.isInitialized) updateOverview()
    }

    private fun dotFor(tone: StatusTone): Int = when (tone) {
        StatusTone.SUCCESS -> R.drawable.dot_success
        StatusTone.ACTIVE -> R.drawable.dot_active
        StatusTone.WARNING -> R.drawable.dot_warning
        StatusTone.ERROR -> R.drawable.dot_error
        StatusTone.IDLE -> R.drawable.dot_idle
    }

    private fun animateStatusText() {
        if (!animationsEnabled()) return
        statusText.alpha = 0.55f
        statusText.animate().alpha(1f).setDuration(160L).start()
    }

    private fun animationsEnabled(): Boolean {
        if (!ValueAnimator.areAnimatorsEnabled()) return false
        return Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) > 0f
    }

    private fun updateSecureSendButton() {
        if (!::sendButton.isInitialized) return
        // Text sending starts by choosing Bluetooth or Netzwerk and then a device
        // found by that search path; sending itself still requires a secure session.
        sendButton.isEnabled = true
        sendButton.alpha = 1f
        updateFileUi()
    }

    private fun updateOverview() {
        if (!::overviewConnectionValue.isInitialized) return
        val connected = activeTransport?.isConnected == true
        val secureReady = activeTransport?.canSendSecurePayload == true
        val noiseAvailable = nativeNoise != null && noiseIdentity != null

        overviewConnectionValue.text = when {
            connected -> "Verbunden"
            bluetoothReady || lanTransport != null -> "Bereit"
            else -> "Inaktiv"
        }
        overviewDevicesValue.text = knownPeers.list().size.toString()
        overviewSecurityValue.text = when {
            secureReady -> "Geschützt"
            connected -> "Prüfung"
            noiseAvailable -> "Bereit"
            else -> "Gesperrt"
        }

        if (::secureStateText.isInitialized && ::securityStateIcon.isInitialized) {
            val message: String
            val tintRes: Int
            when {
                secureReady -> {
                    message = "Sicherer Kanal aktiv · Noise XX authentifiziert"
                    tintRes = R.color.ecosys_success
                }
                connected -> {
                    message = "Sichere Identität wird geprüft …"
                    tintRes = R.color.ecosys_warning
                }
                noiseAvailable -> {
                    message = "Noise XX bereit · sicherer Kanal nach Verbindung verfügbar"
                    tintRes = R.color.ecosys_accent
                }
                else -> {
                    message = "Sicherer Kanal nicht verfügbar · Nutzdaten bleiben gesperrt"
                    tintRes = R.color.ecosys_danger
                }
            }
            secureStateText.text = message
            secureStateText.setTextColor(color(tintRes))
            securityStateIcon.setColorFilter(color(tintRes), PorterDuff.Mode.SRC_IN)
        }
        updateDeviceBar()
    }

    private fun addLog(message: String) {
        val stamp = SimpleDateFormat("HH:mm:ss", Locale.GERMANY).format(Date())
        log.addFirst("$stamp  $message")
        while (log.size > 7) log.removeLast()
        if (::activityText.isInitialized) activityText.text = log.joinToString("\n")
    }

    // ------------------------------------------------------ confirmed known devices

    private fun renderKnownDevices() {
        if (!::confirmedDevicesContainer.isInitialized || !::confirmedDevicesDetail.isInitialized) return
        val store = confirmedDevices
        val devices = store?.list().orEmpty()
        confirmedDevicesDetail.text = when {
            store == null || !store.isAvailable -> getString(R.string.known_devices_unavailable)
            devices.isEmpty() -> getString(R.string.known_devices_empty)
            else -> getString(R.string.known_devices_count, devices.size)
        }
        confirmedDevicesContainer.removeAllViews()
        var first = true
        for (device in devices) {
            if (!first) {
                confirmedDevicesContainer.addView(
                    divider(),
                    LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1.dp).apply {
                        topMargin = 10.dp
                        bottomMargin = 10.dp
                    }
                )
            }
            first = false
            confirmedDevicesContainer.addView(knownDeviceRow(device))
        }
    }

    private fun knownDeviceRow(device: KnownDevice): View {
        val container = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        row.addView(iconTile(R.drawable.ic_lock, 36, color(R.color.ecosys_accent), 18))
        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        texts.addView(label(device.name, R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
        val seen = KnownPeers.describeLastSeen(System.currentTimeMillis(), device.lastConnectedAt)
        val parts = mutableListOf(
            platformLabel(device.platform),
            getString(R.string.known_device_last_connected, seen)
        )
        texts.addView(
            label(parts.joinToString(" · "), R.dimen.text_caption, color(R.color.ecosys_muted)).apply {
                setPadding(0, 2.dp, 0, 0)
            }
        )
        if (!device.lastAddress.isNullOrBlank()) {
            texts.addView(
                label(device.lastAddress, R.dimen.text_caption, color(R.color.ecosys_muted)).apply {
                    setPadding(0, 2.dp, 0, 0)
                }
            )
        }
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        container.addView(row)

        val buttons = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END
        }
        val connect = compactButton(getString(R.string.known_device_connect), primary = true).apply {
            contentDescription = getString(R.string.cd_known_device_connect, device.name)
        }
        connect.setOnClickListener { connectToConfirmedDevice(device) }
        val rename = compactButton(getString(R.string.known_device_rename), primary = false).apply {
            contentDescription = getString(R.string.cd_known_device_rename, device.name)
        }
        rename.setOnClickListener { promptRenameKnownDevice(device) }
        val forget = compactButton(getString(R.string.known_device_forget), primary = false).apply {
            contentDescription = getString(R.string.cd_known_device_forget, device.name)
        }
        forget.setOnClickListener { promptForgetKnownDevice(device) }
        buttons.addView(connect)
        buttons.addView(rename, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            leftMargin = 6.dp
        })
        buttons.addView(forget, LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            leftMargin = 6.dp
        })
        container.addView(buttons, topMargin(8))
        return container
    }

    private fun isConnectedToDeviceName(name: String): Boolean {
        val transport = activeTransport
        if (transport?.isConnected != true) return false
        return transport.peerName?.equals(name, ignoreCase = true) == true ||
            pendingDeviceName?.equals(name, ignoreCase = true) == true
    }

    /**
     * Direct reconnect is offered only for devices stored in the confirmed list.
     * First the last used address is tried, then a short search covers a changed IP.
     */
    @SuppressLint("MissingPermission")
    private fun connectToConfirmedDevice(device: KnownDevice) {
        val store = confirmedDevices
        if (store == null || !store.isAvailable || store.find(device.id) == null) {
            setStatus(getString(R.string.known_device_not_confirmed))
            return
        }
        val lan = KnownDeviceAddress.parseLan(device.lastAddress)
        if (lan != null) {
            if (lanTransport == null) startLanTransport()
            if (lanTransport != null) {
                setStatus(getString(R.string.known_device_connecting_direct, device.name))
                addLog("Direktverbindung zu ${device.name} über ${device.lastAddress}")
                switchTarget(
                    TransportPath.NETWORK,
                    lanDevice = LanDevice(lan.host, lan.port, device.name, device.platform.ifEmpty { "unbekannt" })
                )
                scheduleKnownDeviceFallback(device)
                return
            }
        }
        val mac = KnownDeviceAddress.parseRfcomm(device.lastAddress)
        if (mac != null) {
            val adapter = getSystemService(BluetoothManager::class.java)?.adapter
            if (adapter != null && hasRequiredPermissions()) {
                val btDevice = runCatching { adapter.getRemoteDevice(mac) }.getOrNull()
                if (btDevice != null) {
                    if (btTransport == null) startBluetooth()
                    if (btTransport != null) {
                        setStatus(getString(R.string.known_device_connecting_direct, device.name))
                        addLog("Direktverbindung zu ${device.name} über ${device.lastAddress}")
                        switchTarget(TransportPath.BLUETOOTH, btDevice = btDevice)
                        scheduleKnownDeviceFallback(device)
                        return
                    }
                }
            }
        }
        shortSearchForKnownDevice(device)
    }

    private fun scheduleKnownDeviceFallback(device: KnownDevice) {
        Handler(Looper.getMainLooper()).postDelayed({
            if (isFinishing || isDestroyed) return@postDelayed
            if (!isConnectedToDeviceName(device.name)) {
                shortSearchForKnownDevice(device)
            }
        }, 3000L)
    }

    /** Short discovery after a direct attempt; reports a clear message when the device stays unreachable. */
    @SuppressLint("MissingPermission")
    private fun shortSearchForKnownDevice(device: KnownDevice) {
        setStatus(getString(R.string.known_device_searching, device.name))
        addLog("Kurze Suche nach ${device.name}")
        val wantsNetwork = KnownDeviceAddress.parseLan(device.lastAddress) != null || device.lastAddress == null
        val wantsBluetooth = KnownDeviceAddress.parseRfcomm(device.lastAddress) != null || device.lastAddress == null
        if (wantsNetwork) startLanDiscovery()
        if (wantsBluetooth && hasRequiredPermissions()) startDiscovery()
        Handler(Looper.getMainLooper()).postDelayed({
            if (isFinishing || isDestroyed) return@postDelayed
            if (isConnectedToDeviceName(device.name)) return@postDelayed
            val lan = knownLanDevices.values.firstOrNull {
                it.name.equals(device.name, ignoreCase = true) ||
                    (KnownDeviceAddress.parseLan(device.lastAddress)?.let { saved ->
                        it.host == saved.host && it.port == saved.port
                    } == true)
            }
            if (lan != null) {
                switchTarget(TransportPath.NETWORK, lanDevice = lan)
                return@postDelayed
            }
            val bt = knownDevices.values.firstOrNull {
                val savedMac = KnownDeviceAddress.parseRfcomm(device.lastAddress)
                it.name.equals(device.name, ignoreCase = true) ||
                    (savedMac != null && it.address.equals(savedMac, ignoreCase = true))
            }
            if (bt != null) {
                switchTarget(TransportPath.BLUETOOTH, btDevice = bt)
                return@postDelayed
            }
            val message = getString(R.string.known_device_unreachable, device.name)
            setStatus(message)
            addLog(message)
        }, 9000L)
    }

    private fun promptRenameKnownDevice(device: KnownDevice) {
        val input = EditText(this).apply {
            setText(device.name)
            setSelectAllOnFocus(true)
            hint = getString(R.string.known_device_rename_hint)
            setSingleLine(true)
        }
        val wrapper = FrameLayout(this).apply {
            setPadding(24.dp, 8.dp, 24.dp, 0)
            addView(input)
        }
        AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
            .setTitle(getString(R.string.known_device_rename_title))
            .setView(wrapper)
            .setPositiveButton(getString(R.string.known_device_rename_save)) { _, _ ->
                val newName = input.text.toString().trim()
                val ok = confirmedDevices?.rename(device.id, newName) == true
                setStatus(
                    if (ok) getString(R.string.known_device_renamed, newName)
                    else getString(R.string.known_device_rename_failed)
                )
                renderKnownPeers()
                updateDeviceBar()
            }
            .setNegativeButton("Abbrechen", null)
            .show()
    }

    private fun promptForgetKnownDevice(device: KnownDevice) {
        AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
            .setTitle(getString(R.string.known_device_forget_title))
            .setMessage(getString(R.string.known_device_forget_message, device.name))
            .setPositiveButton(getString(R.string.known_device_forget)) { _, _ ->
                val removed = confirmedDevices?.forget(device.id) == true
                if (removed) {
                    setStatus(getString(R.string.known_device_forgot, device.name))
                    addLog("${device.name} aus den bestätigten Geräten entfernt")
                }
                renderKnownPeers()
                updateDeviceBar()
            }
            .setNegativeButton("Abbrechen", null)
            .show()
    }

    /**
     * Stores a confirmed device after a completed Noise session. If the peer key
     * differs from the stored key, a clear warning requires a fresh confirmation
     * before the new key replaces the old one; the old key is never overwritten silently.
     */
    private fun recordAuthenticatedKnownDevice(source: EcosysTransport?) {
        val store = confirmedDevices ?: return
        if (!store.isAvailable) return
        val transport = source ?: activeTransport ?: return
        val peerId = transport.authenticatedPeerDeviceId ?: return
        val key = transport.authenticatedPeerStaticKey ?: return
        if (key.size != 32) return
        val name = transport.peerName ?: pendingDeviceName ?: getString(R.string.device_fallback_name)
        val platform = currentPeerPlatform ?: "unbekannt"
        val address = transport.lastUsedAddress
        val now = System.currentTimeMillis()
        // The device ID is derived from the Noise key, so a changed key also
        // produces a new ID. Detect that case through the stored address/name.
        val keyHex = key.joinToString("") { "%02x".format(it) }
        val alias = store.list().firstOrNull { stored ->
            stored.id != peerId &&
                !stored.publicKey.equals(keyHex, ignoreCase = true) &&
                ((address != null && stored.lastAddress == address) ||
                    stored.name.equals(name, ignoreCase = true))
        }
        val keyStatus = if (alias != null) KnownDeviceKeyStatus.CHANGED else store.keyStatus(peerId, key)
        when (keyStatus) {
            KnownDeviceKeyStatus.CHANGED -> {
                val message = getString(R.string.known_device_key_changed_message, name)
                setStatus(getString(R.string.known_device_key_changed_status, name))
                addLog("Schlüssel von $name hat sich geändert")
                AlertDialog.Builder(ContextThemeWrapper(this, R.style.EcosysDialogTheme))
                    .setTitle(getString(R.string.known_device_key_changed_title))
                    .setMessage(message)
                    .setPositiveButton(getString(R.string.known_device_key_changed_accept)) { _, _ ->
                        val remembered = store.remember(
                            id = peerId,
                            name = name,
                            platform = platform,
                            publicKey = key,
                            address = address,
                            nowMs = now,
                            replaceChangedKey = true
                        )
                        if (alias != null && remembered != KnownDeviceRememberResult.KEY_CHANGED_REQUIRES_CONFIRMATION && remembered != KnownDeviceRememberResult.FAILED) {
                            store.forget(alias.id)
                        }
                        setStatus(getString(R.string.known_device_key_changed_saved, name))
                        renderKnownPeers()
                    }
                    .setNegativeButton(getString(R.string.known_device_key_changed_keep)) { _, _ ->
                        if (alias == null) store.recordConnection(peerId, null, now)
                        renderKnownPeers()
                    }
                    .setOnCancelListener {
                        if (alias == null) store.recordConnection(peerId, null, now)
                        renderKnownPeers()
                    }
                    .show()
            }
            KnownDeviceKeyStatus.UNKNOWN -> {
                store.remember(
                    id = peerId,
                    name = name,
                    platform = platform,
                    publicKey = key,
                    address = address,
                    nowMs = now
                )
                renderKnownPeers()
            }
            KnownDeviceKeyStatus.MATCHES -> {
                store.recordConnection(peerId, address, now)
                renderKnownPeers()
            }
        }
    }

    // ------------------------------------------------------ known peers

    private fun renderKnownPeers() {
        if (!::knownPeersContainer.isInitialized) return
        renderKnownDevices()

        val peers = knownPeers.list()
        val trusted = peers.count { it.trusted }
        val plural = if (peers.size == 1) "" else "e"
        knownPeersDetail.text = when {
            peers.isEmpty() ->
                "Noch keine Geräte bekannt. Ein Eintrag entsteht nach sicherer Kopplung."
            trusted == 0 -> "${peers.size} Gerät$plural im Verlauf · nicht kryptografisch bestätigt."
            else -> "${peers.size} Gerät$plural im Verlauf · $trusted nur lokal bestätigt."
        }

        knownPeersContainer.removeAllViews()
        var first = true
        for (peer in peers) {
            if (!first) {
                knownPeersContainer.addView(
                    divider(),
                    LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 1.dp).apply {
                        topMargin = 10.dp
                        bottomMargin = 10.dp
                    }
                )
            }
            first = false
            knownPeersContainer.addView(knownPeerRow(peer))
        }
        updateOverview()
    }

    private fun knownPeerRow(peer: KnownPeer): View {
        val container = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }

        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        row.addView(iconTile(R.drawable.ic_phone, 36, color(R.color.ecosys_accent), 18))

        val texts = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(12.dp, 0, 0, 0)
        }
        texts.addView(label(peer.name, R.dimen.text_body, color(R.color.ecosys_ink), medium = true))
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
        texts.addView(
            label(parts.joinToString(" · "), R.dimen.text_caption, color(R.color.ecosys_muted)).apply {
                setPadding(0, 2.dp, 0, 0)
                setLineSpacing(2.dp.toFloat(), 1f)
            }
        )
        row.addView(texts, LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        container.addView(row)

        val toggle = compactButton(if (peer.trusted) "Freigabe entziehen" else "Lokal freigeben", primary = false)
        toggle.setOnClickListener { setPeerTrusted(peer, !peer.trusted) }
        container.addView(toggle, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply {
            topMargin = 8.dp
            gravity = Gravity.END
        })
        return container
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

    // ------------------------------------------------------------ lifecycle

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

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleNfcSendIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        registerClipboardListener()
        nfcCoordinator?.onResume()
        pairingDialogNfcReset?.invoke()
        updateNfcUi()
        pendingRemoteClipboard?.let { text ->
            val generation = pendingRemoteClipboardGeneration
            val peer = pendingRemoteClipboardPeer
            clearPendingRemoteClipboard()
            val snap = clipboardCoordinator?.snapshot()
            if (generation == clipboardSessionGeneration.get() &&
                snap != null && snap.sharingEnabled && snap.peerId == peer
            ) applyRemoteClipboard(text)
        }
        scheduleClipboardPoll()
        updateClipboardUi()
    }

    override fun onPause() {
        activeNfcSendUri = null
        nfcCoordinator?.onPause()
        updateFileUi()
        activityResumed = false
        unregisterClipboardListener()
        super.onPause()
    }

    override fun onDestroy() {
        activityResumed = false
        unregisterClipboardListener()
        clipboardSessionGeneration.incrementAndGet()
        clipboardCoordinator?.onSessionEnded()
        clipboardCoordinator = null
        clearPendingRemoteClipboard()
        if (receiverRegistered) {
            runCatching { unregisterReceiver(discoveryReceiver) }
            receiverRegistered = false
        }
        pairingDialogApprover = null
        pairingDialogStatus = null
        pairingDialogNfcReset = null
        nfcCoordinator?.close()
        nfcCoordinator = null
        fileOfferDialog?.dismiss()
        fileOfferDialog = null
        fileTransferManager?.close()
        fileTransferManager = null
        btTransport?.close()
        btTransport = null
        lanTransport?.close()
        lanTransport = null
        activeTransport = null
        confirmedDevices?.close()
        confirmedDevices = null
        noiseIdentity?.close()
        noiseIdentity = null
        super.onDestroy()
    }

    private fun color(id: Int): Int = ContextCompat.getColor(this, id)

    private fun shortId(id: String): String =
        if (id.length > 14) "${id.take(10)}…${id.takeLast(4)}" else id

    private fun topMargin(top: Int) = LinearLayout.LayoutParams(
        ViewGroup.LayoutParams.MATCH_PARENT,
        ViewGroup.LayoutParams.WRAP_CONTENT
    ).apply { topMargin = top.dp }

    private val Int.dp: Int
        get() = (this * resources.displayMetrics.density).toInt()

    companion object {
        private const val AREA_DEVICES = "devices"
        private const val AREA_FILES = "files"
        private const val AREA_CLIPBOARD = "clipboard"
        const val ACTION_NFC_SEND = "com.tomologaming.ecosys.action.NFC_SEND"
        const val EXTRA_NFC_SEND_URI = "com.tomologaming.ecosys.extra.NFC_SEND_URI"
        private const val PREFS = "ecosys"
        private const val PEERS_KEY = "knownPeers"
        private const val CLIPBOARD_PEERS_KEY = "clipboardPeers"
        private const val CLIPBOARD_POLL_DELAY_MS = 450L
    }
}

private inline fun <reified T : android.os.Parcelable> Intent.getParcelableExtraCompat(name: String): T? =
    if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(name, T::class.java)
    else @Suppress("DEPRECATION") getParcelableExtra(name)
