package com.tomologaming.ecosys

/** Visual tone of a status line. Keeps UI colours consistent across all states. */
enum class StatusTone {
    IDLE,
    ACTIVE,
    SUCCESS,
    WARNING,
    ERROR
}

/**
 * Turns transport and protocol state strings into short, understandable German
 * status messages. Raw technical details stay in the activity log.
 *
 * Pure Kotlin without Android types so the mapping is covered by JVM tests.
 */
object StatusMessage {

    fun friendly(state: String): String {
        val text = state.trim()
        return when {
            text.startsWith("Sicheres Pairing fehlgeschlagen") ->
                "Sichere Kopplung fehlgeschlagen. Bitte versuche es erneut."
            text.startsWith("Verbindung fehlgeschlagen") ->
                "Verbindung fehlgeschlagen. Prüfe Bluetooth und versuche es erneut."
            text.startsWith("Bluetooth-Server:") ->
                "Bluetooth-Dienst ist nicht verfügbar."
            text.startsWith("Netzwerk-Server:") ->
                "Netzwerk-Dienst ist nicht verfügbar."
            text.startsWith("Netzwerk-Verbindung fehlgeschlagen") ->
                "Verbindung über das Netzwerk fehlgeschlagen. Prüfe, ob beide Geräte im selben WLAN sind."
            text.startsWith("Sicherer RFCOMM-Empfang beendet") ->
                "Die sichere Verbindung wurde beendet."
            text.startsWith("Sicherer RFCOMM-Versand fehlgeschlagen") ->
                "Die Nachricht konnte nicht sicher gesendet werden."
            text.startsWith("Sicherer Netzwerk-Empfang beendet") ->
                "Die sichere Verbindung wurde beendet."
            text.startsWith("Sicherer Netzwerk-Versand fehlgeschlagen") ->
                "Die Nachricht konnte nicht sicher gesendet werden."
            text.startsWith("Sichere Verschlüsselung fehlgeschlagen") ->
                "Die Nachricht konnte nicht sicher verschlüsselt werden."
            text.startsWith("Sicherer Versand fehlgeschlagen") ->
                "Die Nachricht konnte nicht sicher gesendet werden."
            text.startsWith("Sicherer Kanal nicht verfügbar") ->
                "Der sichere Kanal ist noch nicht bereit. Nutzdaten bleiben gesperrt."
            text.startsWith("Bluetooth ist ausgeschaltet") ->
                "Bluetooth ist ausgeschaltet. Bitte schalte Bluetooth ein."
            text.startsWith("Bluetooth wird nicht unterstützt") ->
                "Dieses Gerät unterstützt kein Bluetooth."
            text.startsWith("Bluetooth-Berechtigungen fehlen") ->
                "Die Bluetooth-Berechtigung fehlt."
            text.startsWith("Suche konnte nicht gestartet werden") ->
                "Die Gerätesuche konnte nicht gestartet werden."
            text.startsWith("Zu viele Pairing-Versuche") ->
                "Zu viele Kopplungsversuche. Bitte warte zehn Minuten."
            text.startsWith("Zustellbestätigung fehlgeschlagen") ->
                "Die Zustellbestätigung konnte nicht gesendet werden."
            text.startsWith("Zustellbestätigung konnte nicht gesendet werden") ->
                "Die Zustellbestätigung konnte nicht gesendet werden."
            else -> text
        }
    }

    fun toneFor(state: String): StatusTone {
        val text = state.lowercase()

        if (text.contains("fehlgeschlagen") ||
            text.contains("nicht unterstützt") ||
            text.contains("berechtigungen fehlen") ||
            text.contains("bluetooth-server:") ||
            text.contains("zu viele pairing-versuche")
        ) {
            return StatusTone.ERROR
        }

        if (text.contains("ausgeschaltet") ||
            text.contains("gesperrt") ||
            text.contains("blockiert") ||
            text.contains("nicht verfügbar") ||
            text.contains("beendet") ||
            text.contains("abgelehnt") ||
            text.contains("keine geräte gefunden")
        ) {
            return StatusTone.WARNING
        }

        if (text.contains("suche") ||
            text.contains("starte noise") ||
            text.contains("verbinde mit") ||
            text.contains("wird geprüft") ||
            text.contains("läuft") ||
            text.contains("prüfe sichere identität")
        ) {
            return StatusTone.ACTIVE
        }

        if (text.contains("authentifiziert") ||
            text.contains("erfolgreich") ||
            text.contains("verschlüsselt gesendet") ||
            text.contains("bereit") ||
            text.contains("gefunden") ||
            text.contains("sicher verbunden") ||
            text.contains("lokal freigegeben") ||
            text.contains("vergessen") ||
            text.contains("entzogen") ||
            text.contains("verbunden")
        ) {
            return StatusTone.SUCCESS
        }

        return StatusTone.IDLE
    }
}
