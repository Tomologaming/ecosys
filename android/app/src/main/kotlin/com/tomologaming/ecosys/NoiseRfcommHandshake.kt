package com.tomologaming.ecosys

import android.os.Handler
import android.os.Looper
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream

/**
 * Runs Noise XX over the connected RFCOMM byte stream.
 *
 * RFCOMM is a stream, not a message transport: every Noise message is therefore
 * carried in a bounded 2-byte big-endian length envelope. This envelope is
 * transport framing only and never contains application plaintext.
 */
internal object NoiseRfcommHandshake {
    private const val MAX_HANDSHAKE_MESSAGE = 65_535
    private const val HANDSHAKE_TIMEOUT_MS = 120_000

    /**
     * Runs Noise XX over any byte-stream transport (Bluetooth RFCOMM or the
     * local network TCP stream). Both use the identical 2-byte big-endian
     * length framing, Noise handshake and SAS/crypto logic.
     */
    fun runStream(
        rawInput: InputStream,
        rawOutput: OutputStream,
        closeTransport: () -> Unit,
        initiator: Boolean,
        core: NativeNoise,
        identity: NoiseIdentityMaterial,
        identityStore: NoiseIdentityStore,
        gate: SecureSessionGate,
        requestApproval: (String) -> Boolean
    ): NativeNoise.SecureSession {
        val input = DataInputStream(rawInput)
        val output = DataOutputStream(rawOutput)
        val timeoutHandler = Handler(Looper.getMainLooper())
        val timeout = Runnable { runCatching { closeTransport() } }
        timeoutHandler.postDelayed(timeout, HANDSHAKE_TIMEOUT_MS.toLong())
        gate.onNoiseHandshakeStarted()

        var handshake: NativeNoise.Handshake? = null
        var pending: NativeNoise.PendingSession? = null
        var trustedKeys: ByteArray? = null
        var remoteKey: ByteArray? = null
        try {
            val role = if (initiator) NativeNoise.ROLE_INITIATOR else NativeNoise.ROLE_RESPONDER
            handshake = identity.withPrivateKey { core.createHandshake(role, it) }

            if (initiator) {
                writeMessage(output, handshake.write(ByteArray(0)))
                handshake.read(readMessage(input))
                writeMessage(output, handshake.write(ByteArray(0)))
            } else {
                handshake.read(readMessage(input))
                writeMessage(output, handshake.write(ByteArray(0)))
                handshake.read(readMessage(input))
            }
            check(handshake.isFinished()) { "Noise XX handshake did not finish." }

            pending = handshake.finish()
            handshake = null
            val peerKey = pending.remoteStaticKey()
            remoteKey = peerKey
            val savedTrustedKeys = identityStore.trustedKeysFlat()
            trustedKeys = savedTrustedKeys
            val alreadyPinned = savedTrustedKeys.asList()
                .chunked(KEY_BYTES)
                .any { it.size == KEY_BYTES && it.toByteArray().contentEquals(peerKey) }

            if (alreadyPinned) {
                gate.onKnownPeerKeyMatched()
            } else {
                gate.onPairingPending()
                if (!requestApproval(pending.pairingCode())) {
                    // Tell the remote side explicitly that pairing was rejected so
                    // both devices abort instead of waiting for the timeout.
                    runCatching { writeMessage(output, pending.sendPairRejection()) }
                    throw SecurityException("Noise pairing was rejected locally.")
                }
                gate.onPairingApproved()
            }

            // Both sides must prove local authorization over the encrypted
            // Noise channel before the remote key is persisted.
            val confirmation = pending.sendPairConfirmation(true)
            writeMessage(output, confirmation)
            pending.receivePairConfirmation(readMessage(input))

            val authorizedSession = pending.authorize(savedTrustedKeys)
            pending = null
            try {
                identityStore.persistTrustedKey(peerKey)
            } catch (error: Throwable) {
                authorizedSession.close()
                throw error
            }
            return authorizedSession
        } finally {
            timeoutHandler.removeCallbacks(timeout)
            handshake?.close()
            pending?.close()
            trustedKeys?.fill(0)
            remoteKey?.fill(0)
        }
    }

    internal fun writeMessage(output: DataOutputStream, message: ByteArray) {
        require(message.isNotEmpty() && message.size <= MAX_HANDSHAKE_MESSAGE) {
            "Noise handshake message length is invalid."
        }
        output.writeShort(message.size)
        output.write(message)
        output.flush()
    }

    internal fun readMessage(input: DataInputStream): ByteArray {
        val length = try {
            input.readUnsignedShort()
        } catch (error: EOFException) {
            throw EOFException("Peer disconnected during Noise handshake.")
        }
        require(length in 1..MAX_HANDSHAKE_MESSAGE) {
            "Noise handshake message length is invalid."
        }
        return ByteArray(length).also(input::readFully)
    }

    private const val KEY_BYTES = 32
}
