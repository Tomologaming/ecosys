package com.tomologaming.ecosys

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.io.Closeable
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Android Keystore-backed persistence for the Rust Noise static identity and
 * pinned remote Noise public keys.
 *
 * The 32-byte Noise private key is wrapped by a non-exportable Android
 * Keystore AES-256-GCM key. A partial/corrupt record is a hard error: we never
 * silently regenerate an identity and thereby change the device's key pin.
 */
internal class NoiseIdentityStore(context: Context) {
    private val preferences = context.applicationContext.getSharedPreferences(
        PREFERENCES,
        Context.MODE_PRIVATE
    )

    @Synchronized
    fun loadOrCreate(core: NativeNoise): NoiseIdentityMaterial {
        val hasPublic = preferences.contains(PUBLIC_KEY)
        val hasPrivate = preferences.contains(WRAPPED_PRIVATE_KEY)
        val hasTrust = preferences.contains(TRUSTED_KEYS)
        if (hasPublic || hasPrivate || hasTrust) {
            check(hasPublic && hasPrivate) { "Noise identity storage is incomplete; refusing to replace the identity." }
            wrappingKey(createIfMissing = false)
            val publicKey = decode(preferences.getString(PUBLIC_KEY, null), "Noise public key")
            require(publicKey.size == KEY_BYTES) { "Stored Noise public key has an invalid length." }
            val wrapped = decode(preferences.getString(WRAPPED_PRIVATE_KEY, null), "Wrapped Noise private key")
            val validationKey = decrypt(wrapped, IDENTITY_AAD)
            try {
                require(validationKey.size == KEY_BYTES) {
                    "Stored Noise private key has an invalid length."
                }
            } finally {
                validationKey.fill(0)
            }
            return NoiseIdentityMaterial(publicKey, wrapped) { decrypt(wrapped, IDENTITY_AAD) }
        }

        check(!hasWrappingKey()) {
            "Android Keystore contains a Noise wrapping key but its identity record is missing; refusing silent key rotation."
        }

        val generated = core.generateIdentity()
            ?: error("The Rust Noise core could not generate a device identity.")
        require(generated.size == KEY_BYTES * 2) {
            generated.fill(0)
            "The Rust Noise core returned an invalid identity."
        }
        val publicKey = generated.copyOfRange(0, KEY_BYTES)
        val privateKey = generated.copyOfRange(KEY_BYTES, KEY_BYTES * 2)
        return try {
            val wrapped = encrypt(privateKey, IDENTITY_AAD)
            val committed = preferences.edit()
                .putString(PUBLIC_KEY, Base64.encodeToString(publicKey, Base64.NO_WRAP))
                .putString(WRAPPED_PRIVATE_KEY, Base64.encodeToString(wrapped, Base64.NO_WRAP))
                .commit()
            check(committed) { "Noise identity could not be persisted." }
            NoiseIdentityMaterial(publicKey, wrapped) { decrypt(wrapped, IDENTITY_AAD) }
        } catch (error: Throwable) {
            publicKey.fill(0)
            throw error
        } finally {
            privateKey.fill(0)
            generated.fill(0)
        }
    }

    @Synchronized
    fun trustedKeysFlat(): ByteArray {
        val encoded = preferences.getString(TRUSTED_KEYS, null) ?: return ByteArray(0)
        val plaintext = decrypt(decode(encoded, "Noise trust store"), TRUST_AAD)
        try {
            require(plaintext.size % KEY_BYTES == 0 && plaintext.size <= KEY_BYTES * MAX_TRUSTED_KEYS) {
                "Stored Noise trust store is malformed."
            }
            return plaintext.copyOf()
        } finally {
            plaintext.fill(0)
        }
    }

    /**
     * Persists a new remote static public key with AES-GCM integrity protection.
     * Call this before the app-data gate is opened for a newly paired peer.
     */
    @Synchronized
    fun persistTrustedKey(remoteStaticKey: ByteArray): Boolean {
        require(remoteStaticKey.size == KEY_BYTES) { "Remote Noise key must be 32 bytes." }
        val current = trustedKeysFlat()
        try {
            val keys = current.asList().chunked(KEY_BYTES).map { it.toByteArray() }
            if (keys.any { it.contentEquals(remoteStaticKey) }) return false
            require(keys.size < MAX_TRUSTED_KEYS) { "Noise trust store is full." }
            val next = ByteArray(current.size + KEY_BYTES)
            current.copyInto(next)
            remoteStaticKey.copyInto(next, current.size)
            try {
                val wrapped = encrypt(next, TRUST_AAD)
                check(
                    preferences.edit()
                        .putString(TRUSTED_KEYS, Base64.encodeToString(wrapped, Base64.NO_WRAP))
                        .commit()
                ) { "Noise trust store could not be persisted." }
                return true
            } finally {
                next.fill(0)
            }
        } finally {
            current.fill(0)
        }
    }

    private fun encrypt(plaintext: ByteArray, aad: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, wrappingKey())
        cipher.updateAAD(aad)
        val encrypted = cipher.doFinal(plaintext)
        return cipher.iv + encrypted
    }

    private fun decrypt(sealed: ByteArray, aad: ByteArray): ByteArray {
        require(sealed.size >= NONCE_BYTES + TAG_BYTES) { "Encrypted Noise record is truncated." }
        val nonce = sealed.copyOfRange(0, NONCE_BYTES)
        val ciphertext = sealed.copyOfRange(NONCE_BYTES, sealed.size)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, wrappingKey(createIfMissing = false), GCMParameterSpec(TAG_BITS, nonce))
        cipher.updateAAD(aad)
        return cipher.doFinal(ciphertext)
    }

    private fun hasWrappingKey(): Boolean {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        return keyStore.getKey(KEY_ALIAS, null) is SecretKey
    }

    private fun wrappingKey(createIfMissing: Boolean = true): SecretKey {
        val keyStore = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (keyStore.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        check(createIfMissing) { "Android Keystore Noise wrapping key is missing; refusing to regenerate the device identity." }

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .setUserAuthenticationRequired(false)
                .build()
        )
        return generator.generateKey()
    }

    private fun decode(value: String?, label: String): ByteArray {
        require(!value.isNullOrBlank()) { "$label is missing." }
        return Base64.decode(value, Base64.NO_WRAP)
    }

    companion object {
        private const val PREFERENCES = "ecosys.noise.identity.v1"
        private const val KEY_ALIAS = "ecosys.noise.wrap.v1"
        private const val PUBLIC_KEY = "noise.public"
        private const val WRAPPED_PRIVATE_KEY = "noise.private.wrapped"
        private const val TRUSTED_KEYS = "noise.trusted.wrapped"
        private const val KEY_BYTES = 32
        private const val NONCE_BYTES = 12
        private const val TAG_BYTES = 16
        private const val TAG_BITS = 128
        private const val MAX_TRUSTED_KEYS = 128
        private val IDENTITY_AAD = "ecosys/android/noise-identity/v1".toByteArray(Charsets.UTF_8)
        private val TRUST_AAD = "ecosys/android/noise-trust/v1".toByteArray(Charsets.UTF_8)
    }
}

/**
 * Holds only the public key and its encrypted private-key envelope. The private
 * key is unwrapped only for the duration of a handshake call and then cleared.
 */
internal class NoiseIdentityMaterial(
    val publicKey: ByteArray,
    private val wrappedPrivateKey: ByteArray,
    private val unwrap: (ByteArray) -> ByteArray
) : Closeable {
    fun <T> withPrivateKey(block: (ByteArray) -> T): T {
        val privateKey = unwrap(wrappedPrivateKey)
        try {
            require(privateKey.size == 32) { "Noise private key has an invalid length." }
            return block(privateKey)
        } finally {
            privateKey.fill(0)
        }
    }

    override fun close() {
        publicKey.fill(0)
        wrappedPrivateKey.fill(0)
    }
}
