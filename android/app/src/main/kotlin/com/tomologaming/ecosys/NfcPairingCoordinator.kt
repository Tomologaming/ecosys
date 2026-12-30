package com.tomologaming.ecosys

import android.app.Activity
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.IsoDep
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import java.io.IOException
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Foreground-only NFC coordinator for pairing (SAS replacement) and the
 * "Mit NFC senden" transfer trigger.
 *
 * It combines two Android NFC roles:
 *  - ISO-DEP reader mode (NfcAdapter.enableReaderMode) while a pairing or
 *    send action is armed, and
 *  - Host Card Emulation (EcosysHceService) while the "NFC-Pairing-Modus"
 *    switch is on or a pairing confirmation is armed.
 *
 * Nothing is active in the background: reader mode and HCE only answer while
 * the activity is resumed, an action was explicitly armed by the user and its
 * bounded time window (120 s pairing, 60 s send) has not expired.
 *
 * Pairing token validation is SAS + MAC + replay. The fingerprint field is
 * informational (it identifies the device) and is not used as a trust anchor;
 * the SAS derived by the Rust Noise XX core is the shared secret.
 */
internal class NfcPairingCoordinator(
    private val activity: Activity,
    private val localFingerprint: () -> String?,
    private val listener: Listener
) {
    interface Listener {
        fun onNfcStatus(message: String)
        fun onNfcPairingConfirmed(peer: NfcToken)
        fun onNfcSendAcknowledged(peer: NfcToken)
        fun onNfcSendRequest(peer: NfcToken)
    }

    private data class ArmedPairing(val sas: String, val nonce: String, val localToken: NfcToken)
    private data class ArmedSend(val nonce: String, val localToken: NfcToken)
    private data class ReaderAction(
        val localToken: NfcToken,
        val expectedKind: NfcTokenKind,
        val expectedSas: String?,
        val nonce: String
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val adapter: NfcAdapter? = NfcAdapter.getDefaultAdapter(activity)
    private val replayCache = NfcReplayCache()
    private val executor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "ecosys-nfc-reader").apply { isDaemon = true }
    }
    private val lock = Any()
    private var resumed = false
    private var closed = false
    private var pairingMode = false
    private var activePairing: ArmedPairing? = null
    private var activeSend: ArmedSend? = null
    private var readerModeActive = false
    private var pairingTimeout: Runnable? = null
    private var sendTimeout: Runnable? = null

    val hasHardware: Boolean get() = adapter != null
    val isEnabled: Boolean get() = adapter?.isEnabled == true
    val isPairingModeActive: Boolean get() = synchronized(lock) { pairingMode }
    val isPairingArmed: Boolean get() = synchronized(lock) { activePairing != null }
    val isSendArmed: Boolean get() = synchronized(lock) { activeSend != null }

    private val readerCallback = NfcAdapter.ReaderCallback { tag -> onTagDiscovered(tag) }

    init {
        instance = this
    }

    // ------------------------------------------------------------ user actions

    /**
     * Explicit "NFC-Pairing-Modus" switch. Enables HCE standby (so an Android
     * peer or this device can exchange tokens) while the activity is resumed.
     */
    fun setPairingMode(enabled: Boolean): Boolean {
        if (enabled) {
            val problem = availabilityProblem()
            if (problem != null) {
                report(problem)
                return false
            }
        }
        synchronized(lock) { pairingMode = enabled }
        updateReaderMode()
        report(
            if (enabled) "NFC-Pairing-Modus aktiv – halte die Geräte aneinander."
            else "NFC-Pairing-Modus aus."
        )
        return enabled
    }

    /**
     * Arms the SAS confirmation for the currently displayed pairing code.
     * Returns only for a backed, normalized SAS and usable NFC hardware.
     */
    fun armPairing(sas: String): Boolean {
        val digits = NfcToken.normalizeSas(sas)
        if (digits == null) {
            report("Der Sicherheitscode ist für NFC ungültig.")
            return false
        }
        val problem = availabilityProblem()
        if (problem != null) {
            report(problem)
            return false
        }
        val fingerprint = localFingerprint()
        if (fingerprint == null) {
            report("Noise-Identität ist nicht verfügbar; NFC-Bestätigung nicht möglich.")
            return false
        }
        val nonce = NfcToken.newNonce()
        val token = NfcToken.create(NfcTokenKind.PAIR, fingerprint, digits, nonce)
        val timeout = Runnable { onPairingTimeout(nonce) }
        val scheduled = synchronized(lock) {
            if (closed) return false
            cancelPairingTimeoutLocked()
            cancelSendTimeoutLocked()
            activeSend = null
            activePairing = ArmedPairing(digits, nonce, token)
            pairingTimeout = timeout
            true
        }
        if (!scheduled) return false
        mainHandler.postDelayed(timeout, PAIRING_ARM_TIMEOUT_MS)
        updateReaderMode()
        report("NFC aktiv – halte die Geräte aneinander, um den Code zu bestätigen.")
        return true
    }

    /** Arms the "Mit NFC senden" trigger. Requires a free NFC window. */
    fun armSend(): Boolean {
        val problem = availabilityProblem()
        if (problem != null) {
            report(problem)
            return false
        }
        val fingerprint = localFingerprint()
        if (fingerprint == null) {
            report("Noise-Identität ist nicht verfügbar; NFC-Senden nicht möglich.")
            return false
        }
        val nonce = NfcToken.newNonce()
        val token = NfcToken.create(NfcTokenKind.SEND, fingerprint, NfcToken.NO_SAS, nonce)
        val timeout = Runnable { onSendTimeout(nonce) }
        val scheduled = synchronized(lock) {
            if (closed) return false
            if (activePairing != null) return false
            cancelSendTimeoutLocked()
            activeSend = ArmedSend(nonce, token)
            sendTimeout = timeout
            true
        }
        if (!scheduled) {
            report("Eine NFC-SAS-Bestätigung läuft noch. Bitte zuerst abschließen.")
            return false
        }
        mainHandler.postDelayed(timeout, SEND_ARM_TIMEOUT_MS)
        updateReaderMode()
        report("NFC-Senden aktiv – halte das Gerät an den NFC-Bereich des Empfängers.")
        return true
    }

    fun disarmPairing() {
        val changed = synchronized(lock) {
            if (activePairing == null) return
            activePairing = null
            cancelPairingTimeoutLocked()
            true
        }
        if (changed) updateReaderMode()
    }

    fun disarmSend() {
        val changed = synchronized(lock) {
            if (activeSend == null) return
            activeSend = null
            cancelSendTimeoutLocked()
            true
        }
        if (changed) updateReaderMode()
    }

    // --------------------------------------------------------------- lifecycle

    fun onResume() {
        synchronized(lock) { resumed = true }
        updateReaderMode()
        if (isPairingModeActive && !isEnabled) {
            report("NFC ist ausgeschaltet. Bitte in den Systemeinstellungen aktivieren.")
        }
    }

    fun onPause() {
        synchronized(lock) {
            resumed = false
            activePairing = null
            activeSend = null
            cancelPairingTimeoutLocked()
            cancelSendTimeoutLocked()
        }
        applyReaderMode()
    }

    fun close() {
        synchronized(lock) {
            closed = true
            resumed = false
            pairingMode = false
            activePairing = null
            activeSend = null
            cancelPairingTimeoutLocked()
            cancelSendTimeoutLocked()
        }
        applyReaderMode()
        executor.shutdownNow()
        if (instance === this) instance = null
    }

    // ----------------------------------------------------------- reader (ISO-DEP)

    private fun onTagDiscovered(tag: Tag) {
        val action = synchronized(lock) {
            val pairing = activePairing
            val send = activeSend
            when {
                pairing != null -> ReaderAction(pairing.localToken, NfcTokenKind.PAIR, pairing.sas, pairing.nonce)
                send != null -> ReaderAction(send.localToken, NfcTokenKind.SEND, null, send.nonce)
                else -> null
            }
        } ?: return
        executor.execute { exchangeWithTag(tag, action) }
    }

    private fun exchangeWithTag(tag: Tag, action: ReaderAction) {
        val isoDep = IsoDep.get(tag)
        if (isoDep == null) {
            report("Dieses NFC-Gerät unterstützt kein ISO-DEP.")
            return
        }
        try {
            isoDep.connect()
            val select = NfcApdu.parseResponse(isoDep.transceive(NfcApdu.SELECT_APDU))
            if (select == null) {
                report("Ungültige NFC-Antwort empfangen.")
                return
            }
            if (select.statusWord != NfcApdu.SW_OK) {
                report(
                    if (select.statusWord == NfcApdu.SW_NOT_FOUND || select.statusWord == NfcApdu.SW_CONDITIONS_NOT_SATISFIED)
                        "NFC beim Gegenüber ist nicht eingeschaltet. Aktiviere dort den NFC-Pairing-Modus."
                    else
                        "NFC-Gegenstelle hat den Vorgang abgelehnt (${hexWord(select.statusWord)})."
                )
                return
            }
            val localBytes = action.localToken.encode().toByteArray(Charsets.UTF_8)
            val response = NfcApdu.parseResponse(isoDep.transceive(NfcApdu.buildExchangeApdu(localBytes)))
            if (response == null) {
                report("Ungültige NFC-Antwort empfangen.")
                return
            }
            if (response.statusWord != NfcApdu.SW_OK) {
                report(
                    if (response.statusWord == NfcApdu.SW_CONDITIONS_NOT_SATISFIED || response.statusWord == NfcApdu.SW_WRONG_DATA)
                        "NFC-Abgleich abgelehnt: Sicherheitscode oder Vorgang passt nicht."
                    else
                        "NFC-Austausch fehlgeschlagen (${hexWord(response.statusWord)})."
                )
                return
            }
            val remoteRaw = String(response.data, Charsets.UTF_8)
            when (val result = NfcToken.validate(remoteRaw, action.expectedKind, action.expectedSas, replayCache)) {
                is NfcValidationResult.Accepted -> mainHandler.post { deliverReaderSuccess(result.token, action) }
                is NfcValidationResult.Rejected -> report("NFC-Abgleich fehlgeschlagen: ${result.reason}")
            }
        } catch (error: IOException) {
            report("NFC-Verbindung unterbrochen. Bitte erneut antippen.")
        } catch (error: RuntimeException) {
            report("NFC-Austausch fehlgeschlagen. Bitte erneut antippen.")
        } finally {
            runCatching { isoDep.close() }
        }
    }

    private fun deliverReaderSuccess(token: NfcToken, action: ReaderAction) {
        val confirmed = synchronized(lock) {
            when (action.expectedKind) {
                NfcTokenKind.PAIR -> {
                    if (activePairing?.nonce != action.nonce) return@synchronized false
                    activePairing = null
                    cancelPairingTimeoutLocked()
                    true
                }
                NfcTokenKind.SEND -> {
                    if (activeSend?.nonce != action.nonce) return@synchronized false
                    activeSend = null
                    cancelSendTimeoutLocked()
                    true
                }
            }
        }
        if (!confirmed) return
        applyReaderMode()
        when (action.expectedKind) {
            NfcTokenKind.PAIR -> {
                report("NFC bestätigt: Der Sicherheitscode stimmt auf beiden Geräten überein.")
                listener.onNfcPairingConfirmed(token)
            }
            NfcTokenKind.SEND -> {
                report("NFC bestätigt: Empfänger erkannt – Übertragung startet über den sicheren Kanal.")
                listener.onNfcSendAcknowledged(token)
            }
        }
    }

    // ------------------------------------------------- Host Card Emulation (HCE)

    /**
     * Handles one APDU from [EcosysHceService]. Called on a binder thread.
     * Returns the APDU response bytes including the status word.
     */
    fun processApdu(command: ByteArray): ByteArray {
        if (command.isEmpty()) return NfcApdu.statusWord(NfcApdu.SW_WRONG_DATA)
        if (NfcApdu.isSelectCommand(command)) {
            val data = NfcApdu.commandData(command) ?: return NfcApdu.statusWord(NfcApdu.SW_WRONG_DATA)
            if (!data.contentEquals(NfcApdu.AID)) return NfcApdu.statusWord(NfcApdu.SW_NOT_FOUND)
            return NfcApdu.statusWord(if (hceSelectable()) NfcApdu.SW_OK else NfcApdu.SW_NOT_FOUND)
        }
        if (NfcApdu.isExchangeCommand(command)) {
            if (!hceSelectable()) return NfcApdu.statusWord(NfcApdu.SW_NOT_FOUND)
            val data = NfcApdu.commandData(command) ?: return NfcApdu.statusWord(NfcApdu.SW_WRONG_DATA)
            return handleHceExchange(data)
        }
        return NfcApdu.statusWord(NfcApdu.SW_NOT_FOUND)
    }

    private fun hceSelectable(): Boolean = synchronized(lock) {
        !closed && resumed && (pairingMode || activePairing != null)
    }

    private fun handleHceExchange(data: ByteArray): ByteArray {
        val raw = String(data, Charsets.UTF_8)
        val peer = NfcToken.parse(raw)
            ?: return NfcApdu.statusWord(NfcApdu.SW_CONDITIONS_NOT_SATISFIED)
        return when (peer.kind) {
            NfcTokenKind.PAIR -> {
                val active = synchronized(lock) { activePairing }
                if (active == null || peer.sas != active.sas) {
                    return NfcApdu.statusWord(NfcApdu.SW_CONDITIONS_NOT_SATISFIED)
                }
                if (!replayCache.tryAccept(peer.nonce)) {
                    return NfcApdu.statusWord(NfcApdu.SW_CONDITIONS_NOT_SATISFIED)
                }
                val response = NfcApdu.dataWithStatusWord(active.localToken.encode().toByteArray(Charsets.UTF_8))
                mainHandler.post { deliverHcePairing(peer, active.nonce) }
                response
            }
            NfcTokenKind.SEND -> {
                val allowed = synchronized(lock) { !closed && resumed && pairingMode }
                if (!allowed) return NfcApdu.statusWord(NfcApdu.SW_CONDITIONS_NOT_SATISFIED)
                val fingerprint = localFingerprint()
                    ?: return NfcApdu.statusWord(NfcApdu.SW_CONDITIONS_NOT_SATISFIED)
                if (!replayCache.tryAccept(peer.nonce)) {
                    return NfcApdu.statusWord(NfcApdu.SW_CONDITIONS_NOT_SATISFIED)
                }
                val reply = NfcToken.create(NfcTokenKind.SEND, fingerprint, NfcToken.NO_SAS, NfcToken.newNonce())
                mainHandler.post {
                    report("NFC-Sendeanfrage von Gerät ${peer.fingerprint.take(8)}… empfangen – bleib in Ecosys.")
                    listener.onNfcSendRequest(peer)
                }
                NfcApdu.dataWithStatusWord(reply.encode().toByteArray(Charsets.UTF_8))
            }
        }
    }

    private fun deliverHcePairing(peer: NfcToken, nonce: String) {
        val confirmed = synchronized(lock) {
            if (activePairing?.nonce != nonce) return@synchronized false
            activePairing = null
            cancelPairingTimeoutLocked()
            true
        }
        if (!confirmed) return
        applyReaderMode()
        report("NFC bestätigt: Der Sicherheitscode stimmt auf beiden Geräten überein.")
        listener.onNfcPairingConfirmed(peer)
    }

    // ------------------------------------------------------------------ helpers

    private fun availabilityProblem(): String? = when {
        adapter == null -> "Dieses Gerät hat kein NFC."
        !adapter.isEnabled -> "NFC ist ausgeschaltet. Bitte in den Systemeinstellungen aktivieren."
        else -> null
    }

    private fun onPairingTimeout(nonce: String) {
        val expired = synchronized(lock) {
            if (activePairing?.nonce != nonce) return
            activePairing = null
            pairingTimeout = null
            true
        }
        if (!expired) return
        applyReaderMode()
        report("NFC-Zeitfenster abgelaufen. Bitte „Mit NFC authentifizieren“ erneut starten.")
    }

    private fun onSendTimeout(nonce: String) {
        val expired = synchronized(lock) {
            if (activeSend?.nonce != nonce) return
            activeSend = null
            sendTimeout = null
            true
        }
        if (!expired) return
        applyReaderMode()
        report("NFC-Zeitfenster für das Senden abgelaufen. Bitte erneut starten.")
    }

    private fun cancelPairingTimeoutLocked() {
        pairingTimeout?.let { mainHandler.removeCallbacks(it) }
        pairingTimeout = null
    }

    private fun cancelSendTimeoutLocked() {
        sendTimeout?.let { mainHandler.removeCallbacks(it) }
        sendTimeout = null
    }

    private fun updateReaderMode() {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            applyReaderMode()
        } else {
            mainHandler.post { applyReaderMode() }
        }
    }

    private fun applyReaderMode() {
        val want = synchronized(lock) {
            !closed && resumed && (activePairing != null || activeSend != null)
        }
        val available = adapter != null && adapter.isEnabled
        if (!want || !available) {
            if (readerModeActive) {
                runCatching { adapter?.disableReaderMode(activity) }
                readerModeActive = false
            }
            return
        }
        if (readerModeActive) return
        val flags = NfcAdapter.FLAG_READER_NFC_A or
            NfcAdapter.FLAG_READER_NFC_B or
            NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK
        val extras = Bundle().apply {
            putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 250)
        }
        runCatching { adapter!!.enableReaderMode(activity, readerCallback, flags, extras) }
            .onSuccess { readerModeActive = true }
            .onFailure { report("NFC-Lesemodus konnte nicht gestartet werden.") }
    }

    private fun report(message: String) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            listener.onNfcStatus(message)
        } else {
            mainHandler.post { listener.onNfcStatus(message) }
        }
    }

    private fun hexWord(statusWord: Int): String = String.format(Locale.ROOT, "%04X", statusWord)

    companion object {
        const val PAIRING_ARM_TIMEOUT_MS = 120_000L
        const val SEND_ARM_TIMEOUT_MS = 60_000L

        @Volatile
        private var instance: NfcPairingCoordinator? = null

        /** Entry point for [EcosysHceService]; returns 6A82 when no coordinator is active. */
        fun processHceCommand(command: ByteArray): ByteArray =
            instance?.processApdu(command) ?: NfcApdu.statusWord(NfcApdu.SW_NOT_FOUND)
    }
}
