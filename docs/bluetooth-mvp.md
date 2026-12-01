# Bluetooth MVP: aktueller Sicherheitsstatus

Die frühere Bluetooth-MVP-Implementierung erlaubte Android ↔ Windows HELLO-Nachrichten und
optionale Zwischenablage-Synchronisierung im Klartext. Dieser Nachrichtenpfad ist auf dem
Fail-closed-Branch bewusst deaktiviert. Die Anleitung unten beschreibt deshalb den aktuellen
Stand und nicht mehr den alten manuellen Sendetest.

## Was weiterhin funktioniert

- Android kann per Bluetooth Classic/RFCOMM sichtbar gemacht werden und Verbindungen annehmen.
- Windows kann Ecosys-Geräte über RFCOMM und BLE finden und eine Transportverbindung aufbauen. Unauthentifizierte GATT-Schreibvorgänge werden mit einem ATT-Fehler für fehlende Authentifizierung abgelehnt.
- iOS kann Ecosys-Geräte per BLE finden, verbinden und den BLE-Peripheral-Dienst anbieten. Eingehende GATT-Schreibvorgänge werden als nicht authentifiziert abgelehnt.
- Die Web-Brücke kann per Web Bluetooth ein BLE-Gerät auswählen und verbinden.
- Die Web-Brücke und iOS Share Extension können Dateien/Text/Bilder lokal auswählen oder importieren.

Eine erfolgreiche Verbindung bedeutet ausschließlich, dass die Bluetooth-Transportebene steht.
Sie bedeutet weder, dass das Gegenüber authentifiziert ist, noch dass Nachrichten verschlüsselt
übertragen werden können.

## Was aktuell bewusst gesperrt ist

| Funktion | Aktueller Zustand |
|---|---|
| Android/Windows HELLO und sonstige App-Nachrichten | Senden blockiert; eingehende Legacy-JSON-Daten werden verworfen |
| iOS HELLO-Test | Deaktiviert; eingehende Legacy-Daten werden vor ECS1/JSON verworfen |
| Windows ↔ Android Zwischenablage | Deaktiviert; kein Klartext-Fallback |
| Web-Bluetooth-Dateiversand | Senden deaktiviert; keine Datei-Chunks werden geschrieben |
| Web-Bluetooth-Dateieingang | Eingehende Daten werden vor ECS1/JSON verworfen |
| iOS Share Extension | Importiert Inhalte lokal; keine Übertragung |
| Historische Peer-Freigaben | Lokale UI-Freigaben, keine kryptografische Identität oder Noise-Key-Pins |

Alte Clients und dieser Branch sind absichtlich nicht mehr anwendungsdaten-kompatibel. Ein
automatischer Fallback auf Klartext darf nicht wieder eingeführt werden.

## Gerätehistorie

Die bestehenden Einträge bleiben erhalten, damit ein Update keine lokal gespeicherten
Benutzerdaten löscht. Das alte Feld `trusted` ist jedoch nur eine historische lokale Freigabe.
Es beweist keine Identität, ist nicht an einen Noise-Static-Key gebunden und darf keine
Nachrichten- oder Clipboard-Aktion autorisieren. Neue Einträge dürfen erst nach einer sicheren
Noise-Kopplung angelegt werden.

## Was für die Wiederfreigabe fehlt

1. Rust Noise XX Core über stabile native Bindings in Android, Windows und iOS einbinden.
2. Noise Static Keys in Android Keystore, Windows geschütztem CNG/DPAPI-Speicher und Apple
   Keychain dauerhaft und sicher speichern.
3. Remote Noise Static Public Keys pinnen; nicht Bluetooth-Adressen, Gerätenamen oder alte IDs.
4. Noise XX über die tatsächlichen RFCOMM/GATT-Bytekanäle aushandeln und HELLO ausschließlich
   innerhalb verschlüsselter Handshake-Payloads transportieren.
5. Encrypted Frame Writer und authentifizierten Receive Decoder auf allen Plattformen integrieren.
6. SAS-Vergleich, beidseitiges verschlüsseltes Pairing-Confirm, Zeitlimits und Fehlersperren
   durch die UI führen.
7. Testvektoren, negative Sicherheits-Tests, Fuzzing und echte Geräteinteroperabilität validieren.

Erst nachdem beide Endpunkte denselben authentifizierten Noise-Kanal verwenden, dürfen
Zwischenablage, Dateiübertragung und Share-Extension-Senden wieder aktiviert werden.

## Validierung

Auf diesem Branch wurden Tests für die Zustands-Gates ergänzt, aber hier nicht ausgeführt.
Es wurde kein Android-, Windows- oder iOS-Build und kein CI-Workflow gestartet. Die Änderungen
sind daher nicht als build-verifiziert oder produktionsreif zu verstehen.
