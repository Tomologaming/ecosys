package com.tomologaming.ecosys

import java.io.Closeable

/**
 * Typed owner for the shared Rust Noise XX core.
 *
 * The JNI surface stays private. Opaque native handles are consumed or freed
 * exactly once by these wrappers; callers never manage raw pointers.
 */
class NativeNoise {
    companion object {
        init {
            System.loadLibrary("ecosys_core")
        }

        const val ROLE_INITIATOR = 0
        const val ROLE_RESPONDER = 1
    }

    private external fun nativeGenerateIdentity(): ByteArray?
    private external fun nativeCreateHandshake(role: Int, privateKey: ByteArray): Long
    private external fun nativeHandshakeWrite(handle: Long, payload: ByteArray): ByteArray?
    private external fun nativeHandshakeRead(handle: Long, message: ByteArray): ByteArray?
    private external fun nativeHandshakeFinished(handle: Long): Boolean
    private external fun nativeFinishHandshake(handle: Long): Long
    private external fun nativePendingPairingCode(handle: Long): String?
    private external fun nativePendingRemoteStaticKey(handle: Long): ByteArray?
    private external fun nativeSendPairConfirmation(handle: Long, approved: Boolean): ByteArray?
    private external fun nativeReceivePairConfirmation(handle: Long, message: ByteArray): Boolean
    private external fun nativeAuthorize(handle: Long, trustedKeysFlat: ByteArray): Long
    private external fun nativeSessionRemoteStaticKey(handle: Long): ByteArray?
    private external fun nativeEncrypt(handle: Long, plaintext: ByteArray): ByteArray?
    private external fun nativeDecrypt(handle: Long, ciphertext: ByteArray): ByteArray?
    private external fun nativeSessionEncryptFrame(handle: Long, plaintext: ByteArray): ByteArray?
    private external fun nativeSessionDecryptFrame(handle: Long, frame: ByteArray): ByteArray?
    private external fun nativeSessionValidateMessage(handle: Long, message: ByteArray): Boolean
    private external fun nativeEncodeTextMessage(localKey: ByteArray, messageId: String, timestampMs: Long, text: String): ByteArray?
    private external fun nativeEncodeDeliveryReceipt(localKey: ByteArray, messageId: String, timestampMs: Long, receivedId: String): ByteArray?
    private external fun nativeSessionTrackOutgoingText(handle: Long, messageId: String): Boolean
    private external fun nativeFreeHandshake(handle: Long)
    private external fun nativeFreePending(handle: Long)
    private external fun nativeFreeSession(handle: Long)

    fun encodeTextMessage(localPublicKey: ByteArray, messageId: String, timestampMs: Long, text: String): ByteArray =
        nativeEncodeTextMessage(localPublicKey, messageId, timestampMs, text)
            ?: error("Rust text message encoding failed.")

    fun encodeDeliveryReceipt(localPublicKey: ByteArray, messageId: String, timestampMs: Long, receivedId: String): ByteArray =
        nativeEncodeDeliveryReceipt(localPublicKey, messageId, timestampMs, receivedId)
            ?: error("Rust delivery receipt encoding failed.")

    fun generateIdentity(): ByteArray =
        nativeGenerateIdentity() ?: error("Rust Noise identity generation failed.")

    fun createHandshake(role: Int, privateKey: ByteArray): Handshake {
        require(role == ROLE_INITIATOR || role == ROLE_RESPONDER)
        require(privateKey.size == 32)
        val handle = nativeCreateHandshake(role, privateKey)
        check(handle != 0L) { "Rust Noise handshake could not be created." }
        return Handshake(this, handle)
    }

    class Handshake internal constructor(
        private val owner: NativeNoise,
        initialHandle: Long
    ) : Closeable {
        private var handle = initialHandle

        @Synchronized
        fun write(payload: ByteArray): ByteArray = try {
            owner.nativeHandshakeWrite(requireHandle(), payload)
                ?: error("Noise handshake write failed.")
        } catch (error: Throwable) {
            close()
            throw error
        }

        @Synchronized
        fun read(message: ByteArray): ByteArray = try {
            owner.nativeHandshakeRead(requireHandle(), message)
                ?: error("Noise handshake message was rejected.")
        } catch (error: Throwable) {
            close()
            throw error
        }

        @Synchronized
        fun isFinished(): Boolean = owner.nativeHandshakeFinished(requireHandle())

        @Synchronized
        fun finish(): PendingSession {
            val current = requireHandle()
            handle = 0
            val pending = owner.nativeFinishHandshake(current)
            check(pending != 0L) { "Noise XX handshake is incomplete or invalid." }
            return PendingSession(owner, pending)
        }

        private fun requireHandle(): Long =
            handle.takeIf { it != 0L } ?: error("Noise handshake has already been closed.")

        @Synchronized
        override fun close() {
            if (handle != 0L) {
                owner.nativeFreeHandshake(handle)
                handle = 0
            }
        }
    }

    class PendingSession internal constructor(
        private val owner: NativeNoise,
        initialHandle: Long
    ) : Closeable {
        private var handle = initialHandle

        @Synchronized
        fun pairingCode(): String =
            owner.nativePendingPairingCode(requireHandle())
                ?: error("Noise pairing code is unavailable.")

        @Synchronized
        fun remoteStaticKey(): ByteArray =
            owner.nativePendingRemoteStaticKey(requireHandle())
                ?: error("Remote Noise identity is unavailable.")

        @Synchronized
        fun sendPairConfirmation(approved: Boolean): ByteArray = try {
            owner.nativeSendPairConfirmation(requireHandle(), approved)
                ?: error("Local pairing confirmation was rejected.")
        } catch (error: Throwable) {
            close()
            throw error
        }

        @Synchronized
        fun receivePairConfirmation(message: ByteArray) {
            try {
                check(owner.nativeReceivePairConfirmation(requireHandle(), message)) {
                    "Remote encrypted pairing confirmation was rejected."
                }
            } catch (error: Throwable) {
                close()
                throw error
            }
        }

        /**
         * Consumes this pending handle. The caller must persist the returned
         * remote static key in Android Keystore-backed trust storage before
         * opening the application-data gate.
         */
        @Synchronized
        fun authorize(trustedKeysFlat: ByteArray): SecureSession {
            val current = requireHandle()
            handle = 0
            val session = owner.nativeAuthorize(current, trustedKeysFlat)
            check(session != 0L) { "Noise peer authorization failed." }
            return SecureSession(owner, session)
        }

        private fun requireHandle(): Long =
            handle.takeIf { it != 0L } ?: error("Pending Noise session has already been consumed.")

        @Synchronized
        override fun close() {
            if (handle != 0L) {
                owner.nativeFreePending(handle)
                handle = 0
            }
        }
    }

    class SecureSession internal constructor(
        private val owner: NativeNoise,
        initialHandle: Long
    ) : Closeable {
        private var handle = initialHandle

        @Synchronized
        fun remoteStaticKey(): ByteArray =
            owner.nativeSessionRemoteStaticKey(requireHandle())
                ?: error("Authenticated remote key is unavailable.")

        @Synchronized
        fun encrypt(plaintext: ByteArray): ByteArray =
            owner.nativeEncrypt(requireHandle(), plaintext)
                ?: error("Noise encryption failed.")

        @Synchronized
        fun decrypt(ciphertext: ByteArray): ByteArray = try {
            owner.nativeDecrypt(requireHandle(), ciphertext)
                ?: error("Noise authentication or decryption failed.")
        } catch (error: Throwable) {
            // Authentication failure is fatal: never reuse this cipher state.
            close()
            throw error
        }

        /** Encrypts one plaintext message and applies the shared Rust frame envelope. */
        @Synchronized
        fun encryptFrame(plaintext: ByteArray): ByteArray =
            owner.nativeSessionEncryptFrame(requireHandle(), plaintext)
                ?: error("Noise frame encryption failed.")

        /** Validates the frame envelope and authenticates/decrypts one Rust frame. */
        @Synchronized
        fun decryptFrame(frame: ByteArray): ByteArray = try {
            owner.nativeSessionDecryptFrame(requireHandle(), frame)
                ?: error("Noise frame authentication or decryption failed.")
        } catch (error: Throwable) {
            close()
            throw error
        }

        /** Validates ecosys/1 and binds sender to the authenticated remote Noise key. */
        @Synchronized
        fun validateMessage(message: ByteArray): Boolean =
            owner.nativeSessionValidateMessage(requireHandle(), message)

        @Synchronized
        fun recordOutgoingText(messageId: String) {
            check(owner.nativeSessionTrackOutgoingText(requireHandle(), messageId)) {
                "Rust delivery tracking rejected the outgoing message ID."
            }
        }

        private fun requireHandle(): Long =
            handle.takeIf { it != 0L } ?: error("Secure Noise session has been closed.")

        @Synchronized
        override fun close() {
            if (handle != 0L) {
                owner.nativeFreeSession(handle)
                handle = 0
            }
        }
    }
}
