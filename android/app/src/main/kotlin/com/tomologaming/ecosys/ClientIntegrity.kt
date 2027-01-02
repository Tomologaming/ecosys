package com.tomologaming.ecosys

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

/** Official build claim embedded in the APK as `assets/ecosys-build.json`. */
internal data class BuildAttestationInfo(
    val platform: String,
    val version: String,
    val artifactSha256: String,
    val signature: String
)

internal data class DeviceAnnounceInfo(
    val deviceName: String,
    val platform: String,
    val signingKey: String,
    val signingKeySignature: String,
    val official: Boolean,
    val officialVersion: String,
    val officialArtifactSha256: String,
    val officialSignature: String
)

internal data class OfflineManifestInfo(
    val transferId: String,
    val fileName: String,
    val size: Long,
    val chunks: Int,
    val sha256: String,
    val senderDeviceId: String,
    val signer: String,
    val signature: String
)

internal data class OfflineVerifyResult(val ok: Boolean, val message: String)

/**
 * Parsing and local verification logic for builds, device announcements and
 * offline file manifests. Pure JSON/state helpers stay testable on the JVM;
 * cryptographic signature checks always go through the shared Rust core.
 */
internal object ClientIntegrity {
    const val BUILD_FILE = "ecosys-build.json"
    const val ATTESTATION_FORMAT = "ecosys-build/1"
    const val FILE_MANIFEST_FORMAT = "ecosys-file-manifest/1"

    fun parseBuildAttestation(json: String): BuildAttestationInfo? {
        return try {
            val root = JSONObject(json)
            if (root.optString("format") != ATTESTATION_FORMAT) return null
            val platform = root.optString("platform")
            val version = root.optString("version")
            val artifact = root.optString("artifactSha256")
            val signature = root.optString("signature")
            if (platform.isEmpty() || platform.length > 16) return null
            if (version.isEmpty() || version.length > 32) return null
            if (artifact.isNotEmpty() && !FileTransferRules.isHexLower(artifact, 32)) return null
            if (!FileTransferRules.isHexLower(signature, 64)) return null
            BuildAttestationInfo(platform, version, artifact, signature)
        } catch (_: Exception) {
            null
        }
    }

    fun parseDeviceAnnounce(payload: JSONObject): DeviceAnnounceInfo? {
        val deviceName = payload.optString("deviceName")
        val platform = payload.optString("platform")
        val signingKey = payload.optString("signingKey")
        val binding = payload.optString("signingKeySignature")
        if (deviceName.isEmpty() || deviceName.length > 64) return null
        if (platform.isEmpty() || platform.length > 16) return null
        if (!FileTransferRules.isHexLower(signingKey, 32)) return null
        if (!FileTransferRules.isHexLower(binding, 64)) return null
        if (!payload.has("official") || payload.isNull("official")) return null
        val official = payload.optBoolean("official", false)
        val version = payload.optString("officialVersion")
        val artifact = payload.optString("officialArtifactSha256")
        val signature = payload.optString("officialSignature")
        if (official && (version.isEmpty() || !FileTransferRules.isHexLower(signature, 64))) return null
        return DeviceAnnounceInfo(
            deviceName, platform, signingKey, binding, official,
            version, artifact, signature
        )
    }

    /** Returns true only when the device announce carries a valid project signature. */
    fun isOfficialBuild(core: NativeNoise, announce: DeviceAnnounceInfo, senderDeviceId: String): Boolean {
        if (!announce.official || announce.officialVersion.isEmpty()) return false
        if (!core.verifyDeviceAnnounce(senderDeviceId, announce.signingKey, announce.signingKeySignature)) return false
        return core.verifyOfficialClaim(
            announce.platform, announce.officialVersion,
            announce.officialArtifactSha256, announce.officialSignature
        )
    }

    /**
     * Loads `assets/ecosys-build.json` from the APK and verifies its project
     * signature. Any missing, malformed or forged file means unofficial build.
     */
    fun loadVerifiedAttestation(context: Context, core: NativeNoise): BuildAttestationInfo? {
        return try {
            val text = context.applicationContext.assets.open(BUILD_FILE)
                .bufferedReader(Charsets.UTF_8).use { it.readText() }
            val info = parseBuildAttestation(text) ?: return null
            if (info.platform != "android") return null
            if (!core.verifyOfficialClaim(info.platform, info.version, info.artifactSha256, info.signature)) {
                return null
            }
            info
        } catch (_: Exception) {
            null
        }
    }

    fun parseOfflineManifest(json: String): OfflineManifestInfo? {
        return try {
            val root = JSONObject(json)
            if (root.optString("format") != FILE_MANIFEST_FORMAT) return null
            val transferId = root.optString("transferId")
            val fileName = root.optString("fileName")
            val sizeNumber = root.opt("size") as? Number ?: return null
            val chunksNumber = root.opt("chunks") as? Number ?: return null
            val sha256 = root.optString("sha256")
            val sender = root.optString("senderDeviceId")
            val signer = root.optString("signer")
            val signature = root.optString("signature")
            if (!FileTransferRules.isValidIdentifier(transferId)) return null
            if (!FileTransferRules.isValidFileName(fileName)) return null
            if (!FileTransferRules.isValidSha256(sha256)) return null
            if (!FileTransferRules.isHexLower(signer, 32) || !FileTransferRules.isHexLower(signature, 64)) return null
            if (!FileTransferRules.isValidIdentifier(sender) || !sender.startsWith("noise-")) return null
            val size = sizeNumber.toLong()
            val chunks = chunksNumber.toLong()
            if (size < 0 || size > FileTransferRules.MAX_FILE_BYTES) return null
            if (chunks < 0 || chunks > Int.MAX_VALUE || chunks.toInt() != FileTransferRules.chunkCount(size)) return null
            OfflineManifestInfo(transferId, fileName, size, chunks.toInt(), sha256, sender, signer, signature)
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Verifies an offline file manifest against the actual file bytes and the
     * signing key pinned for the sender device during an earlier pairing.
     */
    fun verifyOfflineFile(
        manifestJson: String,
        actualSha256: String,
        actualSize: Long,
        pinnedSigner: String?,
        verifySignature: (OfflineManifestInfo) -> Boolean
    ): OfflineVerifyResult {
        val manifest = parseOfflineManifest(manifestJson)
            ?: return OfflineVerifyResult(false, "Manifest ungültig – Datei nicht geprüft.")
        if (pinnedSigner == null) {
            return OfflineVerifyResult(false, "Kein bekannter Geräteschlüssel für ${manifest.senderDeviceId}. Erst mit dem Gerät koppeln.")
        }
        if (pinnedSigner != manifest.signer) {
            return OfflineVerifyResult(false, "Signatur passt nicht zum bekannten Geräteschlüssel – Datei beschädigt oder manipuliert.")
        }
        if (actualSize != manifest.size || actualSha256 != manifest.sha256) {
            return OfflineVerifyResult(false, "SHA-256 stimmt nicht – Datei beschädigt oder manipuliert.")
        }
        if (!verifySignature(manifest)) {
            return OfflineVerifyResult(false, "Signatur ungültig – Datei beschädigt oder manipuliert.")
        }
        return OfflineVerifyResult(true, "Datei offline geprüft: „${manifest.fileName}“ stimmt mit dem signierten Geräteschlüssel überein.")
    }

    fun sha256Hex(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    fun verifyOfflineFile(
        manifestJson: String,
        file: File,
        core: NativeNoise,
        pinnedSigner: String?
    ): OfflineVerifyResult {
        if (!file.isFile) return OfflineVerifyResult(false, "Datei nicht gefunden.")
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        val actual = digest.digest().joinToString("") { "%02x".format(it) }
        return verifyOfflineFile(manifestJson, actual, file.length(), pinnedSigner) { manifest ->
            core.verifyFileSignature(
                manifest.signer, manifest.transferId, manifest.fileName,
                manifest.size, manifest.chunks, manifest.sha256, manifest.signature
            )
        }
    }
}

/** Persisted opt-in: reject connections from unofficial clients. */
internal class ClientSecuritySettings(context: Context) {
    private val preferences = context.applicationContext.getSharedPreferences(
        "ecosys_client_security", Context.MODE_PRIVATE
    )

    var onlyOfficialClients: Boolean
        get() = preferences.getBoolean(KEY_ONLY_OFFICIAL, false)
        set(value) {
            preferences.edit().putBoolean(KEY_ONLY_OFFICIAL, value).apply()
        }

    private companion object {
        const val KEY_ONLY_OFFICIAL = "only_official_clients"
    }
}

/**
 * Pins each peer's Ed25519 device signing key by its Noise-bound `noise-...`
 * device ID. The binding is first established inside an authenticated Noise
 * session (`device.announce`) and later reused for offline file verification.
 */
internal class PeerSigningKeyStore(context: Context) {
    private val preferences = context.applicationContext.getSharedPreferences(
        "ecosys_peer_signing_keys", Context.MODE_PRIVATE
    )

    @Synchronized
    fun get(deviceId: String): String? {
        val value = preferences.getString(deviceId, null) ?: return null
        return value.takeIf { FileTransferRules.isHexLower(it, 32) }
    }

    /** Returns true when the pinned key changed. */
    @Synchronized
    fun remember(deviceId: String, signingKeyHex: String): Boolean {
        if (deviceId.isEmpty() || !FileTransferRules.isHexLower(signingKeyHex, 32)) return false
        val existing = get(deviceId)
        if (existing == signingKeyHex) return false
        preferences.edit().putString(deviceId, signingKeyHex).apply()
        return existing != null
    }
}
