package com.tomologaming.ecosys

/** Result of an attempt to send the local clipboard to the connected peer. */
enum class ClipboardSendResult {
    SENT,
    IGNORED,
    NOT_READY,
    NOT_ALLOWED,
    WAITING_FOR_PEER,
    INVALID,
    TOO_LARGE,
    SEND_FAILED
}

/** Read-only view of the clipboard state for the current authenticated session. */
data class ClipboardSnapshot(
    val sessionReady: Boolean,
    val peerId: String?,
    val sharingEnabled: Boolean,
    val remoteEnabled: Boolean,
    val remoteMaxChars: Int,
    val canEnable: Boolean,
    val canSendNow: Boolean
)

/**
 * Pure clipboard sync policy for one authenticated Android session.
 *
 * Consent is stored per peer device ID (the Noise-bound `sender`). Clipboard
 * text and hashes stay in memory only and are never passed to persistence or
 * logging callbacks. All Android specific clipboard and transport access is
 * injected so the gating and echo behaviour can be tested on the JVM.
 */
class ClipboardCoordinator(
    allowedPeers: Set<String> = emptySet(),
    private val canSend: () -> Boolean,
    private val sendState: (enabled: Boolean, maxChars: Int) -> Boolean,
    private val sendSet: (ClipboardUpdate) -> Boolean,
    private val applyRemote: (String) -> Unit,
    private val persistAllowed: (Set<String>) -> Unit,
    private val onChanged: () -> Unit
) {
    private val lock = Any()
    private val allowedPeers = allowedPeers.toMutableSet()
    private var peerId: String? = null
    private var rules = ClipboardSync()
    private var remoteEnabled = false
    private var remoteMaxChars = 0

    private fun sessionReadyLocked(): Boolean = peerId != null && canSend()

    /**
     * Records the Noise-bound sender of a validated message. The first message
     * of a session (for example `hello`) also announces the local sharing state
     * when this peer was already allowed.
     */
    fun onPeerAuthenticated(peerId: String) {
        if (peerId.isBlank()) return
        var announce: Boolean? = null
        synchronized(lock) {
            if (this.peerId == peerId) return
            this.peerId = peerId
            remoteEnabled = false
            remoteMaxChars = 0
            val allowed = peerId in allowedPeers
            rules = ClipboardSync().apply { setEnabled(allowed) }
            if (allowed && canSend()) announce = true
        }
        announce?.let { enabled -> runCatching { sendState(enabled, ClipboardSync.MAX_CHARS) } }
        onChanged()
    }

    /** Clears all in-memory session state. The persisted peer allowlist stays. */
    fun onSessionEnded() {
        synchronized(lock) {
            peerId = null
            remoteEnabled = false
            remoteMaxChars = 0
            rules = ClipboardSync()
        }
        onChanged()
    }

    /**
     * Toggles explicit clipboard sharing for the current authenticated peer.
     * Returns the new sharing state, or null when no authenticated peer is ready.
     */
    fun toggleSharing(): Boolean? {
        val enabled: Boolean
        val changed: Set<String>
        synchronized(lock) {
            val peer = peerId ?: return null
            if (!canSend()) return null
            enabled = if (peer in allowedPeers) {
                allowedPeers.remove(peer)
                false
            } else {
                allowedPeers.add(peer)
                true
            }
            rules.setEnabled(enabled)
            changed = allowedPeers.toSet()
        }
        persistAllowed(changed)
        runCatching { sendState(enabled, ClipboardSync.MAX_CHARS) }
        onChanged()
        return enabled
    }

    /** Stores the peer's advertised clipboard state for this session only. */
    fun onRemoteState(enabled: Boolean, maxChars: Int) {
        synchronized(lock) {
            if (!sessionReadyLocked()) return
            remoteEnabled = enabled
            remoteMaxChars = if (enabled) maxChars.coerceIn(0, ClipboardSync.MAX_CHARS) else 0
        }
        onChanged()
    }

    /**
     * Applies a validated `clipboard.set`. Unknown formats are ignored for
     * forward compatibility. Returns the applied update, or null.
     */
    fun onRemoteSet(format: String, text: String, hash: String, bytes: Int): ClipboardUpdate? {
        val update: ClipboardUpdate
        synchronized(lock) {
            if (format != ClipboardSync.FORMAT) return null
            if (!sessionReadyLocked()) return null
            if (peerId !in allowedPeers) return null
            update = rules.incoming(text, hash, bytes) ?: return null
        }
        runCatching { applyRemote(update.text) }
        return update
    }

    /**
     * Auto-sync path. Applies all gates, deduplicates and suppresses echoes.
     * A failed transport send releases the dedupe marker so the next poll can retry.
     */
    fun pollLocalClipboard(text: String?): ClipboardSendResult {
        val update: ClipboardUpdate
        synchronized(lock) {
            if (!sessionReadyLocked()) return ClipboardSendResult.NOT_READY
            if (peerId !in allowedPeers) return ClipboardSendResult.NOT_ALLOWED
            if (!remoteEnabled || remoteMaxChars <= 0) return ClipboardSendResult.WAITING_FOR_PEER
            val candidate = ClipboardSync.create(text) ?: return ClipboardSendResult.IGNORED
            if (candidate.chars > remoteMaxChars) return ClipboardSendResult.TOO_LARGE
            update = rules.outgoing(text) ?: return ClipboardSendResult.IGNORED
        }
        return deliver(update)
    }

    /** Explicit "Jetzt senden": pushes the current value once, even when unchanged. */
    fun sendNow(text: String?): ClipboardSendResult {
        val update: ClipboardUpdate
        synchronized(lock) {
            if (!sessionReadyLocked()) return ClipboardSendResult.NOT_READY
            if (peerId !in allowedPeers) return ClipboardSendResult.NOT_ALLOWED
            if (!remoteEnabled || remoteMaxChars <= 0) return ClipboardSendResult.WAITING_FOR_PEER
            val candidate = ClipboardSync.create(text) ?: return ClipboardSendResult.INVALID
            if (candidate.chars > remoteMaxChars) return ClipboardSendResult.TOO_LARGE
            rules.allowResend()
            update = rules.outgoing(text) ?: return ClipboardSendResult.INVALID
        }
        return deliver(update)
    }

    private fun deliver(update: ClipboardUpdate): ClipboardSendResult {
        val sent = try {
            sendSet(update)
        } catch (_: Throwable) {
            false
        }
        if (sent) return ClipboardSendResult.SENT
        synchronized(lock) { rules.allowResend() }
        return ClipboardSendResult.SEND_FAILED
    }

    fun snapshot(): ClipboardSnapshot {
        synchronized(lock) {
            val ready = sessionReadyLocked()
            val sharing = ready && peerId in allowedPeers
            return ClipboardSnapshot(
                sessionReady = ready,
                peerId = peerId,
                sharingEnabled = sharing,
                remoteEnabled = remoteEnabled,
                remoteMaxChars = remoteMaxChars,
                canEnable = ready,
                canSendNow = sharing && remoteEnabled && remoteMaxChars > 0
            )
        }
    }
}
