package com.tomologaming.ecosys

import org.json.JSONArray
import org.json.JSONObject
import java.io.Closeable
import java.util.Locale

/**
 * A device confirmed through a completed Noise pairing. Unlike [KnownPeer] this
 * entry carries the confirmed Noise static public key and the last used address,
 * so the app can offer a direct reconnect to exactly this device.
 * `publicKey` is the 64-character lowercase hex form of the 32-byte key.
 */
data class KnownDevice(
    val id: String,
    val name: String,
    val platform: String,
    val publicKey: String,
    val lastAddress: String?,
    val lastConnectedAt: Long
)

enum class KnownDeviceKeyStatus { UNKNOWN, MATCHES, CHANGED }

enum class KnownDeviceRememberResult {
    ADDED,
    UPDATED,
    UNCHANGED,
    KEY_CHANGED_REQUIRES_CONFIRMATION,
    FAILED
}

data class KnownLanAddress(val host: String, val port: Int)

/**
 * Pure rules for the known-device document shared by all Ecosys clients.
 * No Android or JNI types, so decoding, bounds and address parsing are covered
 * by JVM unit tests.
 */
object KnownDevicesJson {
    const val MAX_DEVICES = 64
    const val MAX_NAME_LENGTH = 64
    const val MAX_PLATFORM_LENGTH = 16
    const val MAX_ADDRESS_LENGTH = 256
    const val MAX_LAST_SEEN = 20L * 365 * 24 * 60 * 60 * 1000

    private val HEX_32 = Regex("^[0-9a-fA-F]{64}$")

    fun isValidKeyHex(value: String): Boolean = HEX_32.matches(value)

    /**
     * Decodes the JSON array written by the Rust store. Damaged entries are
     * skipped instead of discarding the whole list; duplicate IDs keep the
     * newest connection. The result is sorted newest first and bounded.
     */
    fun decode(json: String?): List<KnownDevice> {
        if (json.isNullOrBlank()) return emptyList()
        val array = try {
            JSONArray(json)
        } catch (_: Exception) {
            return emptyList()
        }
        val result = LinkedHashMap<String, KnownDevice>()
        for (index in 0 until array.length()) {
            val entry = array.optJSONObject(index) ?: continue
            val id = entry.optString("id", "").trim().take(128)
            if (id.isEmpty()) continue
            val rawKey = entry.optString("publicKey", "").trim()
            if (!isValidKeyHex(rawKey)) continue
            val name = cleanName(entry.optString("name", ""))
            val platform = cleanPlatform(entry.optString("platform", ""))
            val address = entry.optString("lastAddress", "").trim()
                .filterNot { it.isISOControl() }
                .take(MAX_ADDRESS_LENGTH)
                .ifEmpty { null }
            val lastConnectedAt = entry.optLong("lastConnectedAt", 0L)
                .coerceIn(0L, MAX_LAST_SEEN)
            val device = KnownDevice(
                id = id,
                name = name,
                platform = platform,
                publicKey = rawKey.lowercase(Locale.ROOT),
                lastAddress = address,
                lastConnectedAt = lastConnectedAt
            )
            val existing = result[id]
            if (existing == null || existing.lastConnectedAt <= device.lastConnectedAt) {
                result[id] = device
            }
        }
        return result.values
            .sortedWith(compareByDescending<KnownDevice> { it.lastConnectedAt }.thenBy { it.name })
            .take(MAX_DEVICES)
    }

    fun cleanName(raw: String?): String {
        val cleaned = raw.orEmpty().filterNot { it.isISOControl() }.trim()
        if (cleaned.isEmpty()) return "Unbekanntes Gerät"
        return cleaned.take(MAX_NAME_LENGTH)
    }

    fun cleanPlatform(raw: String?): String {
        val cleaned = raw.orEmpty().trim().lowercase(Locale.ROOT)
        if (cleaned.isEmpty()) return "unbekannt"
        return cleaned.take(MAX_PLATFORM_LENGTH)
    }
}

/** Parses the transport address stored in `lastAddress`. */
object KnownDeviceAddress {
    /** `lan:192.168.1.23:53318` -> host and port; null for any other format. */
    fun parseLan(address: String?): KnownLanAddress? {
        val value = address?.trim().orEmpty()
        if (!value.startsWith("lan:")) return null
        val suffix = value.removePrefix("lan:")
        val separator = suffix.lastIndexOf(':')
        if (separator <= 0) return null
        val host = suffix.substring(0, separator)
        val port = suffix.substring(separator + 1).toIntOrNull() ?: return null
        if (port !in 1..65535) return null
        if (host.isEmpty() || host.any { it.isWhitespace() || it.isISOControl() }) return null
        return KnownLanAddress(host, port)
    }

    /** `rfcomm:AA:BB:CC:DD:EE:FF` -> Bluetooth MAC; null for other formats. */
    fun parseRfcomm(address: String?): String? {
        val value = address?.trim().orEmpty()
        if (!value.startsWith("rfcomm:")) return null
        val mac = value.removePrefix("rfcomm:")
        if (!Regex("^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$").matches(mac)) return null
        return mac.uppercase(Locale.ROOT)
    }
}

/**
 * Android facade over the Rust known-device store. The document lives in the
 * app-private per-user directory (`filesDir/known-devices.json`), never in the
 * repository.
 */
class KnownDeviceStore(path: String) : Closeable {
    private val native = NativeKnownDevices(path)

    val isAvailable: Boolean
        get() = native.isOpen

    fun list(): List<KnownDevice> = KnownDevicesJson.decode(native.listJson())

    fun find(id: String?): KnownDevice? =
        if (id == null) null else list().firstOrNull { it.id == id }

    fun keyStatus(id: String, publicKey: ByteArray): KnownDeviceKeyStatus =
        when (native.keyStatus(id, publicKey)) {
            1 -> KnownDeviceKeyStatus.MATCHES
            2 -> KnownDeviceKeyStatus.CHANGED
            else -> KnownDeviceKeyStatus.UNKNOWN
        }

    fun remember(
        id: String,
        name: String?,
        platform: String?,
        publicKey: ByteArray,
        address: String?,
        nowMs: Long = System.currentTimeMillis(),
        replaceChangedKey: Boolean = false
    ): KnownDeviceRememberResult = when (
        native.remember(
            id = id,
            name = KnownDevicesJson.cleanName(name),
            platform = KnownDevicesJson.cleanPlatform(platform),
            publicKey = publicKey,
            address = address?.trim()?.ifEmpty { null },
            nowMs = nowMs,
            replaceChangedKey = replaceChangedKey
        )
    ) {
        0 -> KnownDeviceRememberResult.ADDED
        1 -> KnownDeviceRememberResult.UPDATED
        2 -> KnownDeviceRememberResult.UNCHANGED
        3 -> KnownDeviceRememberResult.KEY_CHANGED_REQUIRES_CONFIRMATION
        else -> KnownDeviceRememberResult.FAILED
    }

    fun rename(id: String, newName: String): Boolean {
        val cleaned = newName.trim()
        if (cleaned.isEmpty()) return false
        return native.rename(id, cleaned) == 0
    }

    fun forget(id: String): Boolean = native.forget(id) == 0

    fun recordConnection(
        id: String,
        address: String?,
        nowMs: Long = System.currentTimeMillis()
    ): Boolean = native.recordConnection(id, address?.trim()?.ifEmpty { null }, nowMs) == 0

    override fun close() = native.close()
}
