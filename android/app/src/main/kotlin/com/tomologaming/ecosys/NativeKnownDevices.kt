package com.tomologaming.ecosys

import java.io.Closeable

/**
 * Typed owner for the shared Rust known-device store (JNI).
 *
 * The Rust core keeps the JSON document and writes it atomically to the given
 * app-private profile path. Public metadata only; private keys never enter this
 * store. All status codes are documented in `core/src/android_jni.rs`.
 */
class NativeKnownDevices(path: String) : Closeable {
    companion object {
        init {
            System.loadLibrary("ecosys_core")
        }
    }

    private external fun nativeOpen(path: String): Long
    private external fun nativeList(handle: Long): String?
    private external fun nativeKeyStatus(handle: Long, id: String, publicKey: ByteArray): Int
    private external fun nativeRemember(
        handle: Long,
        id: String,
        name: String,
        platform: String,
        publicKey: ByteArray,
        address: String?,
        nowMs: Long,
        replaceChangedKey: Boolean
    ): Int
    private external fun nativeRename(handle: Long, id: String, name: String): Int
    private external fun nativeForget(handle: Long, id: String): Int
    private external fun nativeRecordConnection(handle: Long, id: String, address: String?, nowMs: Long): Int
    private external fun nativeFree(handle: Long)

    private var handle: Long = 0

    init {
        handle = nativeOpen(path)
    }

    val isOpen: Boolean
        get() = handle != 0L

    @Synchronized
    fun listJson(): String? {
        val current = handle
        if (current == 0L) return null
        return nativeList(current)
    }

    @Synchronized
    fun keyStatus(id: String, publicKey: ByteArray): Int {
        val current = handle
        if (current == 0L || publicKey.size != 32) return -1
        return nativeKeyStatus(current, id, publicKey)
    }

    @Synchronized
    fun remember(
        id: String,
        name: String,
        platform: String,
        publicKey: ByteArray,
        address: String?,
        nowMs: Long,
        replaceChangedKey: Boolean
    ): Int {
        val current = handle
        if (current == 0L || publicKey.size != 32) return -1
        return nativeRemember(current, id, name, platform, publicKey, address, nowMs, replaceChangedKey)
    }

    @Synchronized
    fun rename(id: String, name: String): Int {
        val current = handle
        if (current == 0L) return 3
        return nativeRename(current, id, name)
    }

    @Synchronized
    fun forget(id: String): Int {
        val current = handle
        if (current == 0L) return 3
        return nativeForget(current, id)
    }

    @Synchronized
    fun recordConnection(id: String, address: String?, nowMs: Long): Int {
        val current = handle
        if (current == 0L) return 3
        return nativeRecordConnection(current, id, address, nowMs)
    }

    @Synchronized
    override fun close() {
        val current = handle
        handle = 0
        if (current != 0L) nativeFree(current)
    }
}
