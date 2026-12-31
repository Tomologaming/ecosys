package com.tomologaming.ecosys

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class LanDiscoveryTest {

    @Test
    fun parsesValidInfoResponseAndBuildsResponse() {
        val response = LanDiscovery.infoResponse(port = 53318, name = "Testgerät")
        val text = String(response, Charsets.UTF_8)
        val device = LanDiscovery.parseInfoResponse(text, "192.168.1.20")
        assertEquals("192.168.1.20", device?.host)
        assertEquals(53318, device?.port)
        assertEquals("Testgerät", device?.name)
        assertEquals("android", device?.platform)
    }

    @Test
    fun rejectsWrongServiceWrongVersionAndMalformedBodies() {
        val body = """{"service":"other","version":1,"name":"X","platform":"android","port":53318}"""
        val response = "HTTP/1.0 200 OK\r\nContent-Length: ${body.toByteArray().size}\r\n\r\n$body"
        assertNull(LanDiscovery.parseInfoResponse(response, "192.168.1.20"))

        val wrongVersion = """{"service":"ecosys-lan","version":2,"name":"X","platform":"android","port":53318}"""
        val response2 = "HTTP/1.0 200 OK\r\nContent-Length: ${wrongVersion.toByteArray().size}\r\n\r\n$wrongVersion"
        assertNull(LanDiscovery.parseInfoResponse(response2, "192.168.1.20"))

        assertNull(LanDiscovery.parseInfoResponse("HTTP/1.0 200 OK\r\n\r\n", "192.168.1.20"))
        assertNull(LanDiscovery.parseInfoResponse("HTTP/1.0 200 OK\r\nContent-Length: 100\r\n\r\n{}", "192.168.1.20"))
        assertNull(LanDiscovery.parseInfoResponse("not a response", "192.168.1.20"))
    }

    @Test
    fun rejectsInvalidPortAndSanitizesNames() {
        val badPort = """{"service":"ecosys-lan","version":1,"name":"X","platform":"android","port":70000}"""
        val response = "HTTP/1.0 200 OK\r\nContent-Length: ${badPort.toByteArray().size}\r\n\r\n$badPort"
        assertNull(LanDiscovery.parseInfoResponse(response, "192.168.1.20"))
        assertEquals("Ecosys-Gerät", LanDiscovery.sanitizeName("  \n\t "))
        assertEquals("ABC", LanDiscovery.sanitizeName("ABC"))
    }
}
