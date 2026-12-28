# Bluetooth MVP: aktueller Sicherheitsstatus

Die frühere Bluetooth-MVP-Implementierung erlaubte Android ↔ Windows HELLO-Nachrichten und
optionale Zwischenablage-Synchronisierung im Klartext. Dieser Nachrichtenpfad ist auf dem
Fail-closed-Branch bewusst deaktiviert. Der gemeinsame Rust Noise-Core ist auf allen drei nativen
Plattformen angebunden und mit dem Live-Transport verbunden. Aktueller Stand (28.12.2026): siehe
`README.md` und `docs/roadmap.md`.

## Was weiterhin funktioniert

- Android kann per Bluetooth Classic/RFCOMM sichtbar gemacht werden und Verbindungen annehmen.
- Windows kann Ecosys-Geräte über RFCOMM und BLE finden und eine Transportverbindung aufbauen.
- iOS kann Ecosys-Geräte per BLE finden, verbinden und den BLE-Peripheral-Dienst anbieten.
  iOS führt inzwischen auch den Noise-XX-Handshake und die SAS-/Pairing-Bestätigung über
  CoreBluetooth aus.
- Die Web-Brücke kann per Web Bluetooth ein BLE-Gerät auswählen und verbinden.
- Die Web-Brücke kann Dateien/Text/Bilder lokal auswählen; die iOS Share Extension überträgt ausgewählte Inhalte direkt im Filesheet (ohne App Group) an ein anderes Ecosys-iPhone, und die Ecosys-App sendet selbst ausgewählte Dateien über denselben authentifizierten Kanal.

Eine erfolgreiche Transportverbindung bedeutet nicht, dass die Gegenstelle authentifiziert ist
oder dass App-Daten übertragen werden dürfen. Auf iOS kann die Noise-Sitzung authentifiziert
werden; die Sitzung ist aber noch nicht mit dem Anwendungsdaten-Framing verbunden.

## Aktueller Sicherheitsstatus

| Plattform | Noise-Core / Schlüsselablage | Live-Handshake | App-Daten |
|---|---|---|---|
| Android | Rust JNI + Android Keystore | Live RFCOMM Noise XX/SAS | Validierter Empfang und UI-Routing für Hello/Text/Receipts/Dateien; verschlüsselter Text- und Dateiversand (RFCOMM, Zustimmung, Quarantäne, SHA-256) aktiv; Zwischenablage gesperrt |
| Windows | Rust C ABI + .NET + DPAPI CurrentUser | Live RFCOMM und BLE GATT Noise XX/SAS | Validierter Empfang und UI-Routing für Hello/Text/Receipts/Dateien; verschlüsselter Text- und Dateiversand (RFCOMM/BLE mit gemeinsamer Rust-Fragmentierung) aktiv; Zwischenablage gesperrt |
| iOS/iPadOS | Swift C ABI + device-only Keychain | Live CoreBluetooth Noise XX/SAS | Validierter Empfang und UI-Routing für Hello/Text/Receipts/Dateien; verschlüsselter Textversand und iPhone-zu-iPhone-Share-Sheet-Dateiübertragung (eigene Swift-BLE-Fragmentierung, Quarantäne, SHA-256; Xcode/CI- und Gerätevalidierung ausstehend); Zwischenablage gesperrt |
| Web | Keine Noise-Bindung | Nicht implementiert | Gesperrt |

## Was aktuell bewusst gesperrt ist

| Funktion | Aktueller Zustand |
|---|---|
| Zwischenablage | Deaktiviert; kein Klartext-Fallback |
| Bilder | Kein gesonderter Bildkanal; die iOS Share Extension nutzt den Dateipfad nur für iPhone-zu-iPhone |
| Web-Bluetooth-Nutzdaten | Senden deaktiviert; keine Datei-Chunks werden geschrieben; eingehende Daten werden vor ECS1/JSON verworfen |
| Web-Bluetooth-Dateiversand | Senden deaktiviert; keine Datei-Chunks werden geschrieben |
| Web-Bluetooth-Dateieingang | Eingehende Daten werden vor ECS1/JSON verworfen |
| iOS Share Extension (andere Ziele) | Nur iPhone-zu-iPhone über verschlüsselte BLE-Sitzung; kein Versand an Windows/Android; lokale Ablage nur als Staging |
| Historische Peer-Freigaben | Lokale UI-Freigaben, keine kryptografische Identität oder Noise-Key-Pins |

Alte Clients und dieser Branch sind absichtlich nicht mehr anwendungsdaten-kompatibel. Ein
automatischer Fallback auf Klartext darf nicht wieder eingeführt werden.

## Gerätehistorie

Die bestehenden Einträge bleiben erhalten, damit ein Update keine lokal gespeicherten
Benutzerdaten löscht. Das alte Feld `trusted` ist jedoch nur eine historische lokale Freigabe.
Es beweist keine Identität, ist nicht an einen Noise-Static-Key gebunden und darf keine
Nachrichten- oder Clipboard-Aktion autorisieren. Nur die vom Rust Noise-Core geprüften
öffentlichen Static Keys dürfen für die kryptografische Wiedererkennung verwendet werden.

## Historische Wiederfreigabe-Checkliste (durch den aktuellen Stand überholt)

Die folgenden Punkte sind inzwischen umgesetzt; aktueller Stand siehe `README.md` und
`docs/roadmap.md`. Die Liste bleibt als historische Planungsnotiz erhalten.

1. Android JNI Noise XX mit dem tatsächlichen RFCOMM-Reader/Writer verbinden.
2. Windows .NET-Binding und DPAPI-Store mit dem tatsächlichen RFCOMM-/BLE-GATT-Transport
   verbinden und eine SAS-Bestätigungsoberfläche ergänzen.
3. Auf allen Plattformen begrenztes Stream-Framing und den Rust FrameDecoder an den Transport
   anschließen.
4. App-Nachrichten ausschließlich nach erfolgreichem Noise-Decrypt parsen.
5. Cross-Platform-Testvektoren, negative Tests, Reconnect-Tests, Fuzzing und echte Geräte-
   Interoperabilität validieren.

Erst nachdem beide Endpunkte denselben authentifizierten Noise-Kanal verwenden und jeden
App-Frame über die Rust SecureSession verschlüsseln/authentifizieren, dürfen sensible
Nutzdaten übertragen werden. Dateiübertragung ist in den oben beschriebenen, getrennten
Abläufen für Windows/Android (RFCOMM/BLE) und iOS (Share Sheet, iPhone-zu-iPhone) umgesetzt;
Zwischenablage und plattformübergreifende Dateiübertragung mit iOS bleiben offen.

## Validierung

Der Windows-Integrationszweig ergänzt einen nativen Rust/.NET/DPAPI-Selbsttest und erweitert
GitHub Actions um den Windows-Rust-Build. Diese neuen Schritte gelten erst nach einem grünen
GitHub-Actions-Lauf als build-verifiziert. Physische Gerätevalidierung und unabhängiges
Krypto-Review bleiben offen.
