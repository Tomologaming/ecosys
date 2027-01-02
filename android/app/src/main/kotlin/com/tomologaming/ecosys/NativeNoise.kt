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
    private external fun nativeSendPairRejection(handle: Long): ByteArray?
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
    private external fun nativeEncodeClipboardSet(localKey: ByteArray, messageId: String, timestampMs: Long, text: String): ByteArray?
    private external fun nativeEncodeClipboardState(localKey: ByteArray, messageId: String, timestampMs: Long, enabled: Boolean, maxChars: Int): ByteArray?
    private external fun nativeEncodeFileOffer(localKey: ByteArray, localPrivateKey: ByteArray, messageId: String, timestampMs: Long, transferId: String, fileName: String, size: Long, chunks: Int, sha256: String): ByteArray?
    private external fun nativeDeviceSigningPublicKey(localPrivateKey: ByteArray): String?
    private external fun nativeEncodeDeviceAnnounce(
        localKey: ByteArray, localPrivateKey: ByteArray, messageId: String, timestampMs: Long,
        deviceName: String, platform: String, officialVersion: String, officialArtifactSha256: String,
        officialSignature: String
    ): ByteArray?
    private external fun nativeVerifyEd25519(publicKeyHex: String, message: ByteArray, signatureHex: String): Boolean
    private external fun nativeVerifyOfficialClaim(platform: String, version: String, artifactSha256: String, signatureHex: String): Boolean
    private external fun nativeVerifyFileSignature(
        signerHex: String, transferId: String, fileName: String, size: Long, chunks: Int,
        sha256: String, signatureHex: String
    ): Boolean
    private external fun nativeVerifyDeviceAnnounce(deviceId: String, signingKeyHex: String, signatureHex: String): Boolean
    private external fun nativeProjectPublicKey(): String?
    private external fun nativeEncodeFileAccept(localKey: ByteArray, messageId: String, timestampMs: Long, transferId: String): ByteArray?
    private external fun nativeEncodeFileReject(localKey: ByteArray, messageId: String, timestampMs: Long, transferId: String): ByteArray?
    private external fun nativeEncodeFileChunk(localKey: ByteArray, messageId: String, timestampMs: Long, transferId: String, index: Int, data: ByteArray): ByteArray?
    private external fun nativeEncodeFileComplete(localKey: ByteArray, messageId: String, timestampMs: Long, transferId: String, sha256: String): ByteArray?
    private external fun nativeFileReceiverNew(transferId: String, fileName: String, size: Long, chunks: Int, sha256: String): Long
    private external fun nativeFileReceiverAccept(handle: Long): Boolean
    private external fun nativeFileReceiverAcceptChunk(handle: Long, index: Int, data: ByteArray): Boolean
    private external fun nativeFileReceiverFinish(handle: Long): Boolean
    private external fun nativeFileReceiverFree(handle: Long)
    private external fun nativeSessionTrackOutgoingText(handle: Long, messageId: String): Boolean
    private external fun nativeDeviceIdFromStaticKey(localKey: ByteArray): String?
    private external fun nativeFreeHandshake(handle: Long)
    private external fun nativeFreePending(handle: Long)
    private external fun nativeFreeSession(handle: Long)

    fun encodeTextMessage(localPublicKey: ByteArray, messageId: String, timestampMs: Long, text: String): ByteArray =
        nativeEncodeTextMessage(localPublicKey, messageId, timestampMs, text)
            ?: error("Rust text message encoding failed.")

    fun encodeDeliveryReceipt(localPublicKey: ByteArray, messageId: String, timestampMs: Long, receivedId: String): ByteArray =
        nativeEncodeDeliveryReceipt(localPublicKey, messageId, timestampMs, receivedId)
            ?: error("Rust delivery receipt encoding failed.")

    /** Encodes a clipboard.set envelope in Rust; null means empty, oversized or otherwise invalid. */
    fun encodeClipboardSet(localKey: ByteArray, messageId: String, timestampMs: Long, text: String): ByteArray? =
        nativeEncodeClipboardSet(localKey, messageId, timestampMs, text)

    /** Derives the Noise-bound `noise-...` device ID from a 32-byte static public key. */
    fun deviceIdFromStaticKey(staticKey: ByteArray): String? {
        if (staticKey.size != 32) return null
        return nativeDeviceIdFromStaticKey(staticKey)?.takeIf { it.startsWith("noise-") }
    }

    /** Encodes a clipboard.state envelope in Rust; never sends it itself. */
    fun encodeClipboardState(
        localKey: ByteArray,
        messageId: String,
        timestampMs: Long,
        enabled: Boolean,
        maxChars: Int = ClipboardSync.MAX_CHARS
    ): ByteArray? = nativeEncodeClipboardState(localKey, messageId, timestampMs, enabled, maxChars)

    /** Encodes a signed `file.offer`; the device signing key is derived from the Noise private key. */
    fun encodeFileOffer(
        localPublicKey: ByteArray, localPrivateKey: ByteArray, messageId: String, timestampMs: Long,
        transferId: String, fileName: String, size: Long, chunks: Int, sha256: String
    ): ByteArray = nativeEncodeFileOffer(localPublicKey, localPrivateKey, messageId, timestampMs, transferId, fileName, size, chunks, sha256)
        ?: error("Rust file offer encoding failed.")

    /** 64 lowercase hex characters: Ed25519 device signing public key derived from the Noise private key. */
    fun deviceSigningPublicKey(localPrivateKey: ByteArray): String? =
        nativeDeviceSigningPublicKey(localPrivateKey)?.takeIf { it.length == 64 }

    /** Encodes the automatic post-auth `device.announce`; empty officialVersion means unofficial build. */
    fun encodeDeviceAnnounce(
        localPublicKey: ByteArray, localPrivateKey: ByteArray, messageId: String, timestampMs: Long,
        deviceName: String, platform: String, officialVersion: String = "",
        officialArtifactSha256: String = "", officialSignature: String = ""
    ): ByteArray? = nativeEncodeDeviceAnnounce(
        localPublicKey, localPrivateKey, messageId, timestampMs, deviceName, platform,
        officialVersion, officialArtifactSha256, officialSignature
    )

    fun verifyEd25519(publicKeyHex: String, message: ByteArray, signatureHex: String): Boolean =
        if (publicKeyHex.length == 64 && signatureHex.length == 128) {
            nativeVerifyEd25519(publicKeyHex, message, signatureHex)
        } else false

    fun verifyOfficialClaim(platform: String, version: String, artifactSha256: String, signatureHex: String): Boolean =
        version.isNotEmpty() && signatureHex.length == 128 &&
            nativeVerifyOfficialClaim(platform, version, artifactSha256, signatureHex)

    fun verifyFileSignature(
        signerHex: String, transferId: String, fileName: String, size: Long, chunks: Int,
        sha256: String, signatureHex: String
    ): Boolean = signerHex.length == 64 && signatureHex.length == 128 &&
        nativeVerifyFileSignature(signerHex, transferId, fileName, size, chunks, sha256, signatureHex)

    fun verifyDeviceAnnounce(deviceId: String, signingKeyHex: String, signatureHex: String): Boolean =
        signingKeyHex.length == 64 && signatureHex.length == 128 &&
            nativeVerifyDeviceAnnounce(deviceId, signingKeyHex, signatureHex)

    fun projectPublicKey(): String? = nativeProjectPublicKey()?.takeIf { it.length == 64 }

    fun encodeFileAccept(localPublicKey: ByteArray, messageId: String, timestampMs: Long, transferId: String): ByteArray =
        nativeEncodeFileAccept(localPublicKey, messageId, timestampMs, transferId)
            ?: error("Rust file accept encoding failed.")

    fun encodeFileReject(localPublicKey: ByteArray, messageId: String, timestampMs: Long, transferId: String): ByteArray =
        nativeEncodeFileReject(localPublicKey, messageId, timestampMs, transferId)
            ?: error("Rust file reject encoding failed.")

    fun encodeFileChunk(
        localPublicKey: ByteArray, messageId: String, timestampMs: Long,
        transferId: String, index: Int, data: ByteArray
    ): ByteArray = nativeEncodeFileChunk(localPublicKey, messageId, timestampMs, transferId, index, data)
        ?: error("Rust file chunk encoding failed.")

    fun encodeFileComplete(localPublicKey: ByteArray, messageId: String, timestampMs: Long, transferId: String, sha256: String): ByteArray =
        nativeEncodeFileComplete(localPublicKey, messageId, timestampMs, transferId, sha256)
            ?: error("Rust file complete encoding failed.")

    fun createFileReceiver(offer: FileTransferRules.IncomingFileOffer): FileReceiver {
        check(offer.size >= 0 && offer.chunks >= 0) { "Rust file receiver offer is invalid." }
        val handle = nativeFileReceiverNew(offer.transferId, offer.fileName, offer.size, offer.chunks, offer.sha256)
        check(handle != 0L) { "Rust file receiver could not be created." }
        return FileReceiver(this, handle)
    }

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
        fun sendPairRejection(): ByteArray = try {
            owner.nativeSendPairRejection(requireHandle())
                ?: error("Local pairing rejection could not be sent.")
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

    /**
     * Consent-gated, bounded Rust receiver state. The caller owns quarantine
     * I/O and must call [accept] only after explicit user approval.
     */
    class FileReceiver internal constructor(
        private val owner: NativeNoise,
        initialHandle: Long
    ) : Closeable {
        private var handle = initialHandle

        @Synchronized
        fun accept(): Boolean {
            val current = requireHandle()
            return owner.nativeFileReceiverAccept(current)
        }

        @Synchronized
        fun acceptChunk(index: Int, data: ByteArray): Boolean {
            if (index < 0 || handle == 0L) return false
            val accepted = owner.nativeFileReceiverAcceptChunk(handle, index, data)
            if (!accepted) close()
            return accepted
        }

        @Synchronized
        fun finish(): Boolean {
            val current = handle
            if (current == 0L) return false
            return try {
                owner.nativeFileReceiverFinish(current)
            } finally {
                close()
            }
        }

        private fun requireHandle(): Long =
            handle.takeIf { it != 0L } ?: error("File receiver has already been closed.")

        @Synchronized
        override fun close() {
            if (handle != 0L) {
                owner.nativeFileReceiverFree(handle)
                handle = 0
            }
        }
    }
}
