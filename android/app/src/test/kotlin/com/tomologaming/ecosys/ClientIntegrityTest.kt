package com.tomologaming.ecosys

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ClientIntegrityTest {
    private val digest = "a".repeat(64)

    @Test
    fun parsesOnlyStrictlyFormattedBuildAttestations() {
        val ok = ClientIntegrity.parseBuildAttestation(
            """{"format":"ecosys-build/1","platform":"android","version":"1.2.3","artifactSha256":"","signature":"${"b".repeat(128)}"}"""
        )
        assertNotNull(ok)
        assertEquals("android", ok!!.platform)
        assertEquals("1.2.3", ok.version)
        assertNull(ClientIntegrity.parseBuildAttestation("""{"format":"other","platform":"android","version":"1.2.3","signature":"${"b".repeat(128)}"}"""))
        assertNull(ClientIntegrity.parseBuildAttestation("""{"format":"ecosys-build/1","platform":"android","version":"1.2.3","signature":"short"}"""))
    }

    @Test
    fun parsesDeviceAnnouncementsAndRejectsUnsignedClaims() {
        val announce = ClientIntegrity.parseDeviceAnnounce(
            org.json.JSONObject()
                .put("deviceName", "Laptop")
                .put("platform", "windows")
                .put("signingKey", "c".repeat(64))
                .put("signingKeySignature", "d".repeat(128))
                .put("official", false)
        )
        assertNotNull(announce)
        assertFalse(announce!!.official)
        assertNull(
            ClientIntegrity.parseDeviceAnnounce(
                org.json.JSONObject()
                    .put("deviceName", "Laptop")
                    .put("platform", "windows")
                    .put("signingKey", "c".repeat(64))
                    .put("signingKeySignature", "d".repeat(128))
                    .put("official", true)
            )
        )
    }

    @Test
    fun offlineVerificationRequiresPinnedDeviceKeyDigestAndSignature() {
        val manifestJson = """{"format":"ecosys-file-manifest/1","transferId":"t-1","fileName":"foto.jpg","size":3,"chunks":1,"sha256":"$digest","senderDeviceId":"noise-${"1".repeat(64)}","signer":"${"e".repeat(64)}","signature":"${"f".repeat(128)}"}"""
        val ok = ClientIntegrity.verifyOfflineFile(manifestJson, digest, 3, "e".repeat(64)) { true }
        assertTrue(ok.ok)
        val unknown = ClientIntegrity.verifyOfflineFile(manifestJson, digest, 3, null) { true }
        assertFalse(unknown.ok)
        val wrongKey = ClientIntegrity.verifyOfflineFile(manifestJson, digest, 3, "0".repeat(64)) { true }
        assertFalse(wrongKey.ok)
        val damaged = ClientIntegrity.verifyOfflineFile(manifestJson, "b".repeat(64), 3, "e".repeat(64)) { true }
        assertFalse(damaged.ok)
        assertTrue(damaged.message.contains("beschädigt oder manipuliert"))
        val badSignature = ClientIntegrity.verifyOfflineFile(manifestJson, digest, 3, "e".repeat(64)) { false }
        assertFalse(badSignature.ok)
    }
}
