package com.tomologaming.ecosys

import android.content.Context
import android.net.Uri
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import java.io.Closeable
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Consent-gated ecosys/1 file transfer over the authenticated RFCOMM Noise
 * session. Every wire message is encoded by the shared Rust core, incoming
 * chunks are written only to app-private quarantine and a verified file is
 * published under the app-specific downloads folder. Nothing is auto-opened.
 * Protocol v1 has no chunk ACK, cancel, resume or delivery confirmation.
 */
internal class FileTransferManager(
    context: Context,
    private val nativeNoise: NativeNoise?,
    private val identityProvider: () -> NoiseIdentityMaterial?,
    private val sendPayload: (ByteArray) -> Boolean,
    /** Signing key pinned for the authenticated Noise peer; null until announced. */
    private val peerSigningKeyProvider: () -> String?,
    private val listener: Listener
) : Closeable {
    interface Listener {
        fun onStateChanged(incoming: IncomingState, outgoing: OutgoingState)
        fun onIncomingFileOffer(offer: FileTransferRules.IncomingFileOffer)
        fun onNotice(message: String)
    }

    enum class Stage {
        IDLE, PREPARING, OFFER_PENDING, WAITING_FOR_ACCEPT, SENDING, RECEIVING,
        SENT, COMPLETED, REJECTED, FAILED, ABORTED
    }

    data class IncomingState(
        val stage: Stage = Stage.IDLE,
        val offer: FileTransferRules.IncomingFileOffer? = null,
        val receivedBytes: Long = 0L,
        val savedPath: String? = null,
        val statusText: String = "Bereit für eingehende Dateien."
    )

    data class OutgoingState(
        val stage: Stage = Stage.IDLE,
        val fileName: String = "",
        val size: Long = 0L,
        val sentBytes: Long = 0L,
        val statusText: String = "Bereit zum Senden."
    )

    private data class Snapshot(val incoming: IncomingState, val outgoing: OutgoingState)
    private data class SendPlan(val uri: Uri, val size: Long, val digest: String, val chunks: Int)

    private val appContext = context.applicationContext
    private val lock = Any()
    @Volatile private var closed = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private val sendExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "ecosys-file-send").apply { isDaemon = true }
    }

    private var incoming = IncomingState()
    private var outgoing = OutgoingState()
    private var pendingOffer: FileTransferRules.IncomingFileOffer? = null
    private var activeIncomingOffer: FileTransferRules.IncomingFileOffer? = null
    private var receiver: NativeNoise.FileReceiver? = null
    private var incomingOutput: FileOutputStream? = null
    private var incomingPart: File? = null
    private var receivedChunks = 0

    private var outgoingTransferId: String? = null
    private var outgoingDigest: String = ""
    private var outgoingChunkCount = 0
    private var outgoingSentChunks = 0
    private var outgoingUri: Uri? = null
    private var outgoingSize = 0L

    // ------------------------------------------------------------ publishing

    private fun snapshotLocked(): Snapshot = Snapshot(incoming, outgoing)

    private fun emit(snapshot: Snapshot) {
        post { listener.onStateChanged(snapshot.incoming, snapshot.outgoing) }
    }

    private fun emitState() {
        val snapshot = synchronized(lock) { snapshotLocked() }
        emit(snapshot)
    }

    private fun notice(message: String) {
        post { listener.onNotice(message) }
    }

    private fun post(action: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            if (!closed) action()
        } else {
            mainHandler.post { if (!closed) action() }
        }
    }

    // -------------------------------------------------------------- outgoing

    fun startSend(uri: Uri) {
        val denied = synchronized(lock) {
            if (closed) return
            val busy = pendingOffer != null || activeIncomingOffer != null ||
                outgoing.stage == Stage.PREPARING ||
                outgoing.stage == Stage.WAITING_FOR_ACCEPT ||
                outgoing.stage == Stage.SENDING
            if (busy) {
                outgoing = outgoing.copy(statusText = "Bitte die laufende Dateiübertragung zuerst abschließen.")
                return@synchronized true
            }
            if (nativeNoise == null || identityProvider() == null) {
                outgoing = OutgoingState(Stage.FAILED, queryDisplayName(uri), 0L, 0L, "Dateiversand erst nach authentifiziertem Noise-Kanal möglich.")
                return@synchronized true
            }
            outgoing = OutgoingState(Stage.PREPARING, queryDisplayName(uri), 0L, 0L, "Datei wird geprüft und gelesen …")
            return@synchronized false
        }
        emitState()
        if (denied) return
        sendExecutor.execute { prepareAndSendOffer(uri) }
    }

    private fun queryDisplayName(uri: Uri): String {
        var name: String? = null
        runCatching {
            appContext.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (column >= 0) name = cursor.getString(column)
                }
            }
        }
        return name?.takeIf { it.isNotBlank() }
            ?: uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() }
            ?: "Datei"
    }

    private fun prepareAndSendOffer(uri: Uri) {
        val core = nativeNoise
        val identity = identityProvider()
        if (core == null || identity == null) {
            failPreparingOutgoing("Dateiversand erst nach authentifiziertem Noise-Kanal möglich.")
            return
        }
        val digest = MessageDigest.getInstance("SHA-256")
        var total = 0L
        val buffer = ByteArray(64 * 1024)
        try {
            val input = appContext.contentResolver.openInputStream(uri)
                ?: throw IllegalStateException("Datei konnte nicht geöffnet werden.")
            input.use { stream ->
                while (true) {
                    val read = stream.read(buffer)
                    if (read < 0) break
                    if (read == 0) continue
                    total += read
                    if (total > FileTransferRules.MAX_FILE_BYTES) {
                        throw IllegalArgumentException("Die Datei ist größer als 100 MB und kann nicht übertragen werden.")
                    }
                    digest.update(buffer, 0, read)
                }
            }
        } catch (error: Throwable) {
            buffer.fill(0)
            failPreparingOutgoing("Datei konnte nicht vorbereitet werden: ${error.message ?: error.javaClass.simpleName}")
            return
        } finally {
            buffer.fill(0)
        }
        val sha256 = digest.digest().joinToString("") { byte -> "%02x".format(byte) }
        val fileName = FileTransferRules.safeOfferFileName(queryDisplayName(uri))
        if (!FileTransferRules.isValidFileName(fileName)) {
            failPreparingOutgoing("Der Dateiname ist für die Übertragung nicht erlaubt.")
            return
        }
        val chunks = FileTransferRules.chunkCount(total)
        if (chunks < 0) {
            failPreparingOutgoing("Die Datei ist größer als 100 MB und kann nicht übertragen werden.")
            return
        }
        val transferId = UUID.randomUUID().toString()
        val snap = synchronized(lock) {
            if (closed || outgoing.stage != Stage.PREPARING) return
            outgoingTransferId = transferId
            outgoingDigest = sha256
            outgoingChunkCount = chunks
            outgoingSentChunks = 0
            outgoingUri = uri
            outgoingSize = total
            outgoing = OutgoingState(Stage.WAITING_FOR_ACCEPT, fileName, total, 0L, "Dateiangebot wird gesendet …")
            snapshotLocked()
        }
        emit(snap)

        try {
            val offerEnvelope = identity.withPrivateKey { privateKey ->
                core.encodeFileOffer(
                    identity.publicKey, privateKey, newMessageId(), System.currentTimeMillis(),
                    transferId, fileName, total, chunks, sha256
                )
            }
            val sent = try {
                sendPayload(offerEnvelope)
            } finally {
                offerEnvelope.fill(0)
            }
            if (!sent) {
                abortOutgoing(transferId, "Dateiangebot konnte nicht gesendet werden: sicherer Kanal nicht verfügbar.")
                return
            }
            val waiting = synchronized(lock) {
                if (!closed && outgoingTransferId == transferId && outgoing.stage == Stage.WAITING_FOR_ACCEPT) {
                    outgoing = outgoing.copy(statusText = "Dateiangebot gesendet – warte auf Annahme …")
                }
                snapshotLocked()
            }
            emit(waiting)
        } catch (error: Throwable) {
            abortOutgoing(transferId, "Dateiangebot konnte nicht gesendet werden: ${error.message ?: error.javaClass.simpleName}")
        }
    }

    fun onFileAccept(transferId: String) {
        var start = false
        var duplicate = false
        val snap = synchronized(lock) {
            if (closed || outgoingTransferId != transferId) return
            when (outgoing.stage) {
                Stage.WAITING_FOR_ACCEPT -> {
                    outgoing = outgoing.copy(stage = Stage.SENDING, sentBytes = 0L, statusText = "Datei wird gesendet …")
                    outgoingSentChunks = 0
                    start = true
                }
                Stage.SENDING -> duplicate = true
                else -> {}
            }
            snapshotLocked()
        }
        if (duplicate) {
            abortOutgoing(transferId, "Ungültige doppelte Annahme – Dateiübertragung abgebrochen.")
            return
        }
        if (!start) return
        emit(snap)
        sendExecutor.execute { sendOutgoingChunks(transferId) }
    }

    private fun sendOutgoingChunks(transferId: String) {
        val core = nativeNoise
        val identity = identityProvider()
        if (core == null || identity == null) {
            abortOutgoing(transferId, "Dateiübertragung fehlgeschlagen: sicherer Kanal nicht verfügbar.")
            return
        }
        val plan: SendPlan? = synchronized(lock) {
            if (closed || outgoingTransferId != transferId || outgoing.stage != Stage.SENDING) return
            val uri = outgoingUri
            if (uri == null || outgoingDigest.isEmpty()) null
            else SendPlan(uri, outgoingSize, outgoingDigest, outgoingChunkCount)
        }
        if (plan == null) {
            abortOutgoing(transferId, "Datei konnte nicht gesendet werden.")
            return
        }
        val buffer = ByteArray(FileTransferRules.CHUNK_BYTES)
        try {
            val input = appContext.contentResolver.openInputStream(plan.uri)
                ?: throw IllegalStateException("Datei konnte nicht geöffnet werden.")
            input.use { stream ->
                for (index in 0 until plan.chunks) {
                    val active = synchronized(lock) {
                        !closed && outgoingTransferId == transferId && outgoing.stage == Stage.SENDING
                    }
                    if (!active) return
                    val expected = minOf(
                        FileTransferRules.CHUNK_BYTES.toLong(),
                        plan.size - index.toLong() * FileTransferRules.CHUNK_BYTES
                    ).toInt()
                    var filled = 0
                    while (filled < expected) {
                        val read = stream.read(buffer, filled, expected - filled)
                        if (read < 0) throw IllegalStateException("Die Datei hat sich während des Sendens verändert.")
                        filled += read
                    }
                    val chunk = buffer.copyOf(expected)
                    try {
                        val chunkEnvelope = core.encodeFileChunk(
                            identity.publicKey, newMessageId(), System.currentTimeMillis(),
                            transferId, index, chunk
                        )
                        val sent = try {
                            sendPayload(chunkEnvelope)
                        } finally {
                            chunkEnvelope.fill(0)
                        }
                        if (!sent) {
                            abortOutgoing(transferId, "Dateiübertragung fehlgeschlagen: sicherer Kanal nicht verfügbar.")
                            return
                        }
                    } finally {
                        chunk.fill(0)
                    }
                    val snap = synchronized(lock) {
                        if (!closed && outgoingTransferId == transferId && outgoing.stage == Stage.SENDING) {
                            outgoingSentChunks = index + 1
                            val sentBytes = minOf((index + 1).toLong() * FileTransferRules.CHUNK_BYTES, plan.size)
                            outgoing = outgoing.copy(sentBytes = sentBytes, statusText = "Datei wird gesendet …")
                        }
                        snapshotLocked()
                    }
                    emit(snap)
                }
                if (stream.read() >= 0) {
                    throw IllegalStateException("Die Datei hat sich während des Sendens verändert.")
                }
            }
        } catch (error: Throwable) {
            abortOutgoing(transferId, "Dateiübertragung fehlgeschlagen: ${error.message ?: error.javaClass.simpleName}")
            return
        } finally {
            buffer.fill(0)
        }
        val stillActive = synchronized(lock) {
            !closed && outgoingTransferId == transferId && outgoing.stage == Stage.SENDING
        }
        if (!stillActive) return
        try {
            val completeEnvelope = core.encodeFileComplete(
                identity.publicKey, newMessageId(), System.currentTimeMillis(),
                transferId, plan.digest
            )
            val sent = try {
                sendPayload(completeEnvelope)
            } finally {
                completeEnvelope.fill(0)
            }
            if (!sent) {
                abortOutgoing(transferId, "Abschluss konnte nicht gesendet werden: sicherer Kanal nicht verfügbar.")
                return
            }
            val snap = synchronized(lock) {
                if (!closed && outgoingTransferId == transferId && outgoing.stage == Stage.SENDING) {
                    val name = outgoing.fileName
                    outgoing = OutgoingState(
                        Stage.SENT, name, plan.size, plan.size,
                        "Datei gesendet – keine Zustellbestätigung in Protokoll v1."
                    )
                    outgoingTransferId = null
                    outgoingUri = null
                    outgoingDigest = ""
                    outgoingChunkCount = 0
                    outgoingSentChunks = 0
                }
                snapshotLocked()
            }
            emit(snap)
        } catch (error: Throwable) {
            abortOutgoing(transferId, "Abschluss konnte nicht gesendet werden: ${error.message ?: error.javaClass.simpleName}")
        }
    }

    fun onFileReject(transferId: String) {
        val snap = synchronized(lock) {
            if (closed || outgoingTransferId != transferId) return
            if (outgoing.stage != Stage.WAITING_FOR_ACCEPT && outgoing.stage != Stage.SENDING) return
            val name = outgoing.fileName
            val size = outgoing.size
            val sent = outgoing.sentBytes
            outgoingTransferId = null
            outgoingUri = null
            outgoingDigest = ""
            outgoingChunkCount = 0
            outgoingSentChunks = 0
            outgoing = OutgoingState(Stage.REJECTED, name, size, sent, "Dateiangebot wurde von der Gegenstelle abgelehnt.")
            snapshotLocked()
        }
        emit(snap)
        notice("Dateiangebot abgelehnt.")
    }

    private fun failPreparingOutgoing(reason: String) {
        val snap = synchronized(lock) {
            if (closed || outgoing.stage != Stage.PREPARING) return
            outgoing = OutgoingState(Stage.FAILED, outgoing.fileName, 0L, 0L, reason)
            snapshotLocked()
        }
        emit(snap)
        notice(reason)
    }

    private fun abortOutgoing(transferId: String?, reason: String) {
        val snap = synchronized(lock) {
            if (closed) return
            if (transferId != null && outgoingTransferId != transferId) return
            if (outgoing.stage != Stage.WAITING_FOR_ACCEPT && outgoing.stage != Stage.SENDING && outgoing.stage != Stage.PREPARING) return
            val name = outgoing.fileName
            val size = outgoing.size
            val sent = outgoing.sentBytes
            outgoingTransferId = null
            outgoingUri = null
            outgoingDigest = ""
            outgoingChunkCount = 0
            outgoingSentChunks = 0
            outgoing = OutgoingState(Stage.FAILED, name, size, sent, reason)
            snapshotLocked()
        }
        emit(snap)
        notice(reason)
    }

    // -------------------------------------------------------------- incoming

    fun onFileOffer(offer: FileTransferRules.IncomingFileOffer) {
        var showOffer = false
        var rejectId: String? = null
        val core = nativeNoise
        val pinnedSigner = peerSigningKeyProvider()
        val signatureValid = core != null && pinnedSigner != null &&
            pinnedSigner == offer.signer &&
            core.verifyFileSignature(
                offer.signer, offer.transferId, offer.fileName,
                offer.size, offer.chunks, offer.sha256, offer.signature
            )
        var invalidReason: String? = null
        val snap: Snapshot? = synchronized(lock) {
            if (closed) return
            if (!FileTransferRules.isValidOffer(offer)) {
                rejectId = offer.transferId.takeIf(FileTransferRules::isValidIdentifier)
                return@synchronized null
            }
            if (pendingOffer != null || activeIncomingOffer != null) {
                rejectId = offer.transferId
                return@synchronized null
            }
            if (!signatureValid) {
                rejectId = offer.transferId
                invalidReason = if (pinnedSigner == null) {
                    "Dateiangebot ohne bekannten Geräteschlüssel abgelehnt – Signatur nicht prüfbar."
                } else {
                    "Dateisignatur passt nicht zum gekoppelten Gerät – Datei möglicherweise manipuliert. Angebot abgelehnt."
                }
                incoming = IncomingState(
                    Stage.FAILED, offer, 0L, null, invalidReason!!
                )
                return@synchronized snapshotLocked()
            }
            pendingOffer = offer
            incoming = IncomingState(
                Stage.OFFER_PENDING, offer, 0L, null,
                "Dateiangebot empfangen: ${offer.fileName} (${FileTransferRules.formatSize(offer.size)}) – signiert und warte auf Entscheidung."
            )
            showOffer = true
            snapshotLocked()
        }
        rejectId?.let { sendReject(it) }
        if (snap != null) {
            emit(snap)
            if (invalidReason != null) {
                notice(invalidReason!!)
            } else {
                notice("Dateiangebot empfangen: ${offer.fileName} (${FileTransferRules.formatSize(offer.size)})")
            }
        }
        if (showOffer) post { listener.onIncomingFileOffer(offer) }
    }

    fun acceptIncoming(transferId: String) {
        val core = nativeNoise
        val identity = identityProvider()
        if (core == null || identity == null) {
            failPendingOffer(transferId, "Datei konnte nicht angenommen werden: sicherer Dateikanal nicht verfügbar.")
            return
        }
        val offer = synchronized(lock) {
            val pending = pendingOffer
            if (closed || pending == null || pending.transferId != transferId || activeIncomingOffer != null) return
            pending
        }
        var newReceiver: NativeNoise.FileReceiver? = null
        var output: FileOutputStream? = null
        var part: File? = null
        try {
            newReceiver = core.createFileReceiver(offer)
            check(newReceiver.accept()) { "Dateiempfang konnte nicht freigegeben werden." }
            val directory = File(appContext.filesDir, "quarantine")
            if (!directory.exists() && !directory.mkdirs()) throw IllegalStateException("Quarantäneordner nicht verfügbar.")
            part = File(directory, UUID.randomUUID().toString() + ".part")
            output = FileOutputStream(part)
            val acceptEnvelope = core.encodeFileAccept(
                identity.publicKey, newMessageId(), System.currentTimeMillis(), offer.transferId
            )
            val installed = synchronized(lock) {
                if (closed) {
                    false
                } else {
                    pendingOffer = null
                    receiver = newReceiver
                    incomingOutput = output
                    incomingPart = part
                    activeIncomingOffer = offer
                    receivedChunks = 0
                    incoming = IncomingState(
                        Stage.RECEIVING, offer, 0L, null, "Annahme gesendet – warte auf Dateidaten …"
                    )
                    true
                }
            }
            if (!installed) {
                acceptEnvelope.fill(0)
                throw IllegalStateException("Dateiempfang abgebrochen.")
            }
            emitState()
            val sent = try {
                sendPayload(acceptEnvelope)
            } catch (_: Throwable) {
                false
            } finally {
                acceptEnvelope.fill(0)
            }
            if (!sent) {
                abortIncoming(offer.transferId, "Datei konnte nicht angenommen werden: sicherer Kanal nicht verfügbar.")
            }
        } catch (error: Throwable) {
            runCatching { output?.close() }
            runCatching { part?.delete() }
            runCatching { newReceiver?.close() }
            val installed = synchronized(lock) { activeIncomingOffer == offer }
            if (installed) {
                abortIncoming(offer.transferId, "Datei konnte nicht angenommen werden: ${error.message ?: error.javaClass.simpleName}")
            } else {
                failPendingOffer(offer.transferId, "Datei konnte nicht angenommen werden: ${error.message ?: error.javaClass.simpleName}")
            }
        }
    }

    fun rejectIncoming(transferId: String) {
        val offer = synchronized(lock) {
            val pending = pendingOffer
            if (closed || pending == null || pending.transferId != transferId) return
            pendingOffer = null
            incoming = IncomingState(Stage.REJECTED, pending, 0L, null, "Dateiangebot abgelehnt.")
            pending
        }
        emitState()
        sendReject(offer.transferId)
    }

    private fun failPendingOffer(transferId: String, reason: String) {
        val snap: Snapshot? = synchronized(lock) {
            val pending = pendingOffer
            if (closed || pending == null || pending.transferId != transferId) return
            pendingOffer = null
            incoming = IncomingState(Stage.FAILED, pending, 0L, null, reason)
            snapshotLocked()
        }
        if (snap != null) {
            emit(snap)
            notice(reason)
        }
    }

    private fun sendReject(transferId: String) {
        val core = nativeNoise ?: return
        val identity = identityProvider() ?: return
        try {
            val envelope = core.encodeFileReject(
                identity.publicKey, newMessageId(), System.currentTimeMillis(), transferId
            )
            try {
                sendPayload(envelope)
            } finally {
                envelope.fill(0)
            }
        } catch (_: Throwable) {
            // The sender will time out or see the session end; no fake confirmation is sent.
        }
    }

    fun onFileChunk(transferId: String, index: Int, dataBase64: String) {
        var abortReason: String? = null
        var snap: Snapshot? = null
        synchronized(lock) {
            if (closed) return
            val offer = activeIncomingOffer
            val output = incomingOutput
            val activeReceiver = receiver
            if (offer == null || offer.transferId != transferId || output == null ||
                activeReceiver == null || incomingPart == null || incoming.stage != Stage.RECEIVING
            ) return
            if (index != receivedChunks) {
                abortReason = "Unerwartetes Dateisegment – Empfang abgebrochen, Teil-Datei gelöscht."
                return@synchronized
            }
            val expected = minOf(
                FileTransferRules.CHUNK_BYTES.toLong(),
                offer.size - receivedChunks.toLong() * FileTransferRules.CHUNK_BYTES
            ).toInt()
            val bytes = FileTransferRules.decodeCanonicalChunkBase64(dataBase64)
            if (bytes == null || bytes.size != expected || expected <= 0) {
                bytes?.fill(0)
                abortReason = "Ungültiges Dateisegment – Empfang abgebrochen, Teil-Datei gelöscht."
                return@synchronized
            }
            try {
                if (!activeReceiver.acceptChunk(index, bytes)) {
                    abortReason = "Dateisegment wurde abgelehnt – Empfang abgebrochen, Teil-Datei gelöscht."
                } else {
                    output.write(bytes)
                    receivedChunks += 1
                    incoming = incoming.copy(
                        receivedBytes = minOf(receivedChunks.toLong() * FileTransferRules.CHUNK_BYTES, offer.size),
                        statusText = "Datei wird empfangen und geprüft …"
                    )
                    snap = snapshotLocked()
                }
            } catch (error: Throwable) {
                abortReason = "Datei konnte nicht gespeichert werden: ${error.message ?: error.javaClass.simpleName}"
            } finally {
                bytes.fill(0)
            }
        }
        val reason = abortReason
        if (reason != null) {
            abortIncoming(transferId, reason)
            return
        }
        snap?.let { emit(it) }
    }

    fun onFileComplete(transferId: String, sha256: String) {
        var abortReason: String? = null
        var snap: Snapshot? = null
        synchronized(lock) {
            if (closed) return
            val offer = activeIncomingOffer
            val output = incomingOutput
            val activeReceiver = receiver
            val part = incomingPart
            if (offer == null || offer.transferId != transferId || output == null ||
                activeReceiver == null || part == null || incoming.stage != Stage.RECEIVING
            ) return
            if (receivedChunks != offer.chunks) {
                abortReason = "Unvollständige Datei – Empfang abgebrochen, Teil-Datei gelöscht."
                return@synchronized
            }
            if (sha256 != offer.sha256) {
                abortReason = "SHA-256-Prüfung fehlgeschlagen – Datei beschädigt oder manipuliert. Teil-Datei gelöscht, nichts gespeichert."
                return@synchronized
            }
            try {
                output.flush()
                output.fd.sync()
                output.close()
                incomingOutput = null
                if (!activeReceiver.finish()) {
                    throw IllegalStateException("SHA-256-Prüfung fehlgeschlagen – Datei beschädigt oder manipuliert.")
                }
                val destination = publishReceived(part, offer)
                incomingPart = null
                receiver = null
                activeIncomingOffer = null
                receivedChunks = 0
                incoming = IncomingState(
                    Stage.COMPLETED, offer, offer.size, destination.absolutePath,
                    "Datei verifiziert und gespeichert."
                )
                snap = snapshotLocked()
            } catch (error: Throwable) {
                abortReason = "Datei konnte nicht gesichert werden: ${error.message ?: error.javaClass.simpleName}"
            }
        }
        val reason = abortReason
        if (reason != null) {
            abortIncoming(transferId, reason)
            return
        }
        val completed = snap ?: return
        emit(completed)
        notice("Datei empfangen und gespeichert: ${completed.incoming.offer?.fileName ?: "Datei"}")
    }

    private fun abortIncoming(transferId: String, reason: String) {
        var snap: Snapshot? = null
        var part: File? = null
        synchronized(lock) {
            if (closed) return
            val offer = activeIncomingOffer
            if (offer == null || offer.transferId != transferId) return
            runCatching { incomingOutput?.close() }
            incomingOutput = null
            runCatching { receiver?.close() }
            receiver = null
            part = incomingPart
            incomingPart = null
            activeIncomingOffer = null
            receivedChunks = 0
            incoming = IncomingState(Stage.FAILED, offer, incoming.receivedBytes, null, reason)
            snap = snapshotLocked()
        }
        runCatching { part?.delete() }
        val aborted = snap ?: return
        emit(aborted)
        notice(reason)
    }

    private fun publishReceived(part: File, offer: FileTransferRules.IncomingFileOffer): File {
        val directory = receivedDirectory()
        if (!directory.exists() && !directory.mkdirs()) {
            throw IllegalStateException("Empfangsordner nicht verfügbar.")
        }
        val destination = FileTransferRules.nonCollidingFile(directory, FileTransferRules.safeLocalFileName(offer.fileName))
        if (part.renameTo(destination)) return destination
        try {
            FileInputStream(part).use { input ->
                FileOutputStream(destination).use { output ->
                    input.copyTo(output)
                    output.fd.sync()
                }
            }
        } catch (error: Throwable) {
            runCatching { destination.delete() }
            throw error
        }
        if (part.exists() && !part.delete()) {
            runCatching { destination.delete() }
            throw IllegalStateException("Teil-Datei konnte nicht entfernt werden.")
        }
        return destination
    }

    private fun receivedDirectory(): File {
        val external = appContext.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
        return File(external ?: appContext.filesDir, "Ecosys")
    }

    // -------------------------------------------------------------- lifecycle

    /** Aborts local transfers when the RFCOMM/Noise session ends; quarantine is deleted. */
    fun onSessionEnded() {
        var snap: Snapshot? = null
        var part: File? = null
        synchronized(lock) {
            if (closed) return
            val hadIncoming = activeIncomingOffer != null || pendingOffer != null ||
                incoming.stage == Stage.RECEIVING || incoming.stage == Stage.OFFER_PENDING
            val hadOutgoing = outgoingTransferId != null || outgoing.stage == Stage.PREPARING ||
                outgoing.stage == Stage.WAITING_FOR_ACCEPT || outgoing.stage == Stage.SENDING
            runCatching { incomingOutput?.close() }
            incomingOutput = null
            runCatching { receiver?.close() }
            receiver = null
            part = incomingPart
            incomingPart = null
            activeIncomingOffer = null
            pendingOffer = null
            receivedChunks = 0
            outgoingTransferId = null
            outgoingUri = null
            outgoingDigest = ""
            outgoingChunkCount = 0
            outgoingSentChunks = 0
            if (hadIncoming) {
                incoming = IncomingState(
                    Stage.ABORTED, incoming.offer, incoming.receivedBytes, null,
                    "Verbindung getrennt – Dateiübertragung abgebrochen, Teil-Datei gelöscht."
                )
            }
            if (hadOutgoing) {
                outgoing = OutgoingState(
                    Stage.ABORTED, outgoing.fileName, outgoing.size, outgoing.sentBytes,
                    "Verbindung getrennt – Dateiübertragung abgebrochen."
                )
            }
            if (hadIncoming || hadOutgoing) snap = snapshotLocked()
        }
        runCatching { part?.delete() }
        snap?.let { emit(it) }
    }

    override fun close() {
        var part: File? = null
        synchronized(lock) {
            if (closed) return
            closed = true
            runCatching { incomingOutput?.close() }
            incomingOutput = null
            runCatching { receiver?.close() }
            receiver = null
            part = incomingPart
            incomingPart = null
            activeIncomingOffer = null
            pendingOffer = null
            outgoingTransferId = null
            outgoingUri = null
        }
        runCatching { part?.delete() }
        mainHandler.removeCallbacksAndMessages(null)
        sendExecutor.shutdownNow()
    }

    private fun newMessageId(): String = UUID.randomUUID().toString().replace("-", "")
}
