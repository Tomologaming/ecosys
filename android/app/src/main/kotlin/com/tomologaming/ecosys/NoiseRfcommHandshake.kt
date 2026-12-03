package com.tomologaming.ecosys

import android.bluetooth.BluetoothSocket
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.EOFException

/**
 * Runs Noise XX over the connected RFCOMM byte stream.
 *
 * RFCOMM is a stream, not a message transport: every Noise message is therefore
 * carried in a bounded 4-byte big-endian length envelope. This envelope is
 * transport framing only and never contains application plaintext.
 */
internal object NoiseRfcommHandshake {
    private const val MAX_HANDSHAKE_MESSAGE = 64 * 1024
    private const val HANDSHAKE_TIMEOUT_MS = 120_000

    fun run(
        socket: BluetoothSocket,
        initiator: Boolean,
        core: NativeNoise,
        identity: NoiseIdentityMaterial,
        identityStore: NoiseIdentityStore,
        gate: SecureSessionGate,
        requestApproval: (String) -> Boolean
    ): NativeNoise.SecureSession {
        val input = DataInputStream(socket.inputStream)
        val output = DataOutputStream(socket.outputStream)
        socket.soTimeout = HANDSHAKE_TIMEOUT_MS
        gate.onNoiseHandshakeStarted()

        var handshake: NativeNoise.Handshake? = null
        var pending: NativeNoise.PendingSession? = null
        var session: NativeNoise.SecureSession? = null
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
            remoteKey = pending.remoteStaticKey()
            trustedKeys = identityStore.trustedKeysFlat()
            val alreadyPinned = trustedKeys.asList()
                .chunked(KEY_BYTES)
                .any { it.size == KEY_BYTES && it.toByteArray().contentEquals(remoteKey) }

            if (alreadyPinned) {
                gate.onKnownPeerKeyMatched()
            } else {
                // A different key for an already-known transport peer is not
                // a new pairing opportunity: the Noise static key is the identity.
                val existingKeys = trustedKeys.asList().chunked(KEY_BYTES)
                check(existingKeys.none { it.size == KEY_BYTES && it.toByteArray().contentEquals(remoteKey) }) {
                    "Noise peer key mismatch."
                }
                gate.onPairingPending()
                check(requestApproval(pending.pairingCode())) {
                    val rejection = pending.sendPairConfirmation(false)
                    writeMessage(output, rejection)
                    throw SecurityException("Noise pairing was rejected locally.")
                }
                gate.onPairingApproved()
            }

            // Both sides must prove local authorization over the encrypted
            // Noise channel before the remote key is persisted.
            val confirmation = pending.sendPairConfirmation(true)
            writeMessage(output, confirmation)
            pending.receivePairConfirmation(readMessage(input))

            session = pending.authorize(trustedKeys)
            pending = null
            identityStore.persistTrustedKey(remoteKey)
            return session.also { session = null }
        } catch (error: Throwable) {
            session?.close()
            throw error
        } finally {
            handshake?.close()
            pending?.close()
            trustedKeys?.fill(0)
            remoteKey?.fill(0)
        }
    }

    private fun writeMessage(output: DataOutputStream, message: ByteArray) {
        require(message.isNotEmpty() && message.size <= MAX_HANDSHAKE_MESSAGE) {
            "Noise handshake message length is invalid."
        }
        output.writeInt(message.size)
        output.write(message)
        output.flush()
    }

    private fun readMessage(input: DataInputStream): ByteArray {
        val length = try {
            input.readInt()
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
