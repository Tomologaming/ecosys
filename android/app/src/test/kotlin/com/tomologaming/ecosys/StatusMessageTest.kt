package com.tomologaming.ecosys

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class StatusMessageTest {

    @Test
    fun `technical transport errors become short understandable messages`() {
        assertEquals(
            "Verbindung fehlgeschlagen. Prüfe Bluetooth und versuche es erneut.",
            StatusMessage.friendly("Verbindung fehlgeschlagen: java.io.IOException: read failed, socket might closed")
        )
        assertEquals(
            "Sichere Kopplung fehlgeschlagen. Bitte versuche es erneut.",
            StatusMessage.friendly("Sicheres Pairing fehlgeschlagen: Noise pairing was rejected locally.")
        )
        assertEquals(
            "Bluetooth-Dienst ist nicht verfügbar.",
            StatusMessage.friendly("Bluetooth-Server: Bluetooth is not enabled")
        )
        assertEquals(
            "Der sichere Kanal ist noch nicht bereit. Nutzdaten bleiben gesperrt.",
            StatusMessage.friendly(SecureSessionGate.BLOCKED_REASON)
        )
        assertEquals(
            "Zu viele Kopplungsversuche. Bitte warte zehn Minuten.",
            StatusMessage.friendly("Zu viele Pairing-Versuche mit diesem Gerät. Bitte zehn Minuten warten.")
        )
    }

    @Test
    fun `plain user-facing states are kept unchanged`() {
        assertEquals("Verbinde mit Pixel …", StatusMessage.friendly("Verbinde mit Pixel …"))
        assertEquals("Textnachricht verschlüsselt gesendet", StatusMessage.friendly("Textnachricht verschlüsselt gesendet"))
        assertEquals("2 Geräte gefunden", StatusMessage.friendly("2 Geräte gefunden"))
    }

    @Test
    fun `tone highlights success, activity, warnings and errors`() {
        assertEquals(StatusTone.SUCCESS, StatusMessage.toneFor("Noise XX authentifiziert · verschlüsselte RFCOMM-Frames bereit"))
        assertEquals(StatusTone.SUCCESS, StatusMessage.toneFor("Textnachricht verschlüsselt gesendet"))
        assertEquals(StatusTone.SUCCESS, StatusMessage.toneFor("Pixel ist sicher verbunden"))

        assertEquals(StatusTone.ACTIVE, StatusMessage.toneFor("Suche nach Geräten in der Nähe …"))
        assertEquals(StatusTone.ACTIVE, StatusMessage.toneFor("Verbinde mit Pixel 8 …"))
        assertEquals(StatusTone.ACTIVE, StatusMessage.toneFor("Bluetooth verbunden mit Pixel · starte Noise XX …"))

        assertEquals(StatusTone.WARNING, StatusMessage.toneFor("Bluetooth ist ausgeschaltet"))
        assertEquals(StatusTone.WARNING, StatusMessage.toneFor(SecureSessionGate.BLOCKED_REASON))
        assertEquals(StatusTone.WARNING, StatusMessage.toneFor("Keine Geräte gefunden"))

        assertEquals(StatusTone.ERROR, StatusMessage.toneFor("Verbindung fehlgeschlagen: timeout"))
        assertEquals(StatusTone.ERROR, StatusMessage.toneFor("Sicheres Pairing fehlgeschlagen: rejected"))

        assertEquals(StatusTone.IDLE, StatusMessage.toneFor("Ecosys gestartet"))
    }

    @Test
    fun `friendly messages never return empty text`() {
        val samples = listOf(
            "Sicherer RFCOMM-Empfang beendet: EOF",
            "Sicherer Versand fehlgeschlagen: boom",
            "Bluetooth ist ausgeschaltet",
            "Suche konnte nicht gestartet werden"
        )
        for (sample in samples) {
            val friendly = StatusMessage.friendly(sample)
            assertTrue(friendly.isNotBlank())
            assertTrue(!friendly.contains("RFCOMM"))
        }
    }
}
