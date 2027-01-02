package com.tomologaming.ecosys

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class KnownDevicesTest {
    private fun key(seed: Int): String = "%02x".format(seed).repeat(32)

    @Test
    fun decodesConfirmedDevicesNewestFirst() {
        val json = """
            [
              {"id":"noise-b","name":"Arbeits-iPhone","platform":"iOS","publicKey":"${key(2)}","lastAddress":"lan:192.168.1.23:53318","lastConnectedAt":200},
              {"id":"noise-a","name":"PC","platform":"windows","publicKey":"${key(1)}","lastAddress":"lan:192.168.1.5:53318","lastConnectedAt":100}
            ]
        """.trimIndent()
        val devices = KnownDevicesJson.decode(json)
        assertEquals(2, devices.size)
        assertEquals("noise-b", devices[0].id)
        assertEquals("Arbeits-iPhone", devices[0].name)
        assertEquals("ios", devices[0].platform)
        assertEquals(key(2), devices[0].publicKey)
        assertEquals("lan:192.168.1.23:53318", devices[0].lastAddress)
        assertEquals(200L, devices[0].lastConnectedAt)
        assertEquals("noise-a", devices[1].id)
    }

    @Test
    fun skipsDamagedEntriesAndKeepsTheNewestDuplicate() {
        val json = """
            [
              {"id":"noise-a","name":"Alt","platform":"android","publicKey":"${key(1)}","lastConnectedAt":10},
              {"id":"broken-key","name":"X","platform":"ios","publicKey":"zz"},
              {"id":"","name":"Ohne ID","platform":"ios","publicKey":"${key(2)}"},
              {"id":"noise-a","name":"Neu","platform":"android","publicKey":"${key(3)}","lastAddress":"lan:10.0.0.7:53318","lastConnectedAt":20},
              "nonsense"
            ]
        """.trimIndent()
        val devices = KnownDevicesJson.decode(json)
        assertEquals(1, devices.size)
        assertEquals("Neu", devices[0].name)
        assertEquals(key(3), devices[0].publicKey)
        assertEquals(20L, devices[0].lastConnectedAt)
    }

    @Test
    fun toleratesInvalidJsonAndEmptyInput() {
        assertTrue(KnownDevicesJson.decode(null).isEmpty())
        assertTrue(KnownDevicesJson.decode("").isEmpty())
        assertTrue(KnownDevicesJson.decode("not json").isEmpty())
        assertTrue(KnownDevicesJson.decode("{\"devices\":[]}").isEmpty())
    }

    @Test
    fun cleansNamesPlatformsAndBoundsTheList() {
        assertEquals("Unbekanntes Gerät", KnownDevicesJson.cleanName("  \u0007 "))
        assertEquals("ios", KnownDevicesJson.cleanPlatform("  iOS "))
        assertEquals("unbekannt", KnownDevicesJson.cleanPlatform(null))
        val entries = ArrayList<String>()
        for (index in 1..(KnownDevicesJson.MAX_DEVICES + 5)) {
            entries.add(
                "{\"id\":\"noise-$index\",\"name\":\"Gerät $index\",\"platform\":\"android\"," +
                    "\"publicKey\":\"${key(index % 256)}\",\"lastConnectedAt\":$index}"
            )
        }
        val decoded = KnownDevicesJson.decode(entries.joinToString(prefix = "[", postfix = "]"))
        assertEquals(KnownDevicesJson.MAX_DEVICES, decoded.size)
        assertEquals("Gerät ${KnownDevicesJson.MAX_DEVICES + 5}", decoded.first().name)
    }

    @Test
    fun validatesKeyHexFormat() {
        assertTrue(KnownDevicesJson.isValidKeyHex(key(7)))
        assertFalse(KnownDevicesJson.isValidKeyHex(key(7).dropLast(1)))
        assertFalse(KnownDevicesJson.isValidKeyHex("g".repeat(64)))
    }

    @Test
    fun parsesStoredLanAndRfcommAddresses() {
        val lan = KnownDeviceAddress.parseLan("lan:192.168.1.23:53318")
        assertEquals("192.168.1.23", lan?.host)
        assertEquals(53318, lan?.port)
        assertNull(KnownDeviceAddress.parseLan("lan:192.168.1.23"))
        assertNull(KnownDeviceAddress.parseLan("lan:192.168.1.23:0"))
        assertNull(KnownDeviceAddress.parseLan("lan:192.168.1.23:99999"))
        assertNull(KnownDeviceAddress.parseLan("rfcomm:AA:BB:CC:DD:EE:FF"))
        assertNull(KnownDeviceAddress.parseLan(null))

        assertEquals("AA:BB:CC:DD:EE:FF", KnownDeviceAddress.parseRfcomm("rfcomm:aa:bb:cc:dd:ee:ff"))
        assertNull(KnownDeviceAddress.parseRfcomm("rfcomm:not-a-mac"))
        assertNull(KnownDeviceAddress.parseRfcomm("lan:192.168.1.23:53318"))
    }
}
