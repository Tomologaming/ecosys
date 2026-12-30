> **Aktualisierung 30.12.2026 – Folgearbeiten: Windows-Absturz, WLAN-Knopf und WLAN-first:** Der beim ersten Scan-Ergebnis auftretende Windows-Absturz `NullReferenceException` in `DeviceRow.PositionButton` (und dasselbe latente Muster in `KnownPeerRow.PositionToggle`) ist behoben: `Height` wird erst nach dem Erzeugen des Knopfs gesetzt, die Positionierung prüft null. WLAN/LAN-Einträge stehen auf Windows und iOS vor Bluetooth-Einträgen und haben auf Windows ein WLAN-Symbol. Die Windows-Einstellungen enthalten einen Knopf `WLAN-Einstellungen` (`ms-settings:network-wifi`); einen separaten WLAN-Ein-/Aus-Schalter gibt es nicht, jede Suche prüft WLAN und Bluetooth. Die Windows-Subnetzsuche bevorzugt physische WLAN-/Ethernet-Adapter; iOS wiederholt eine leere erste LAN-Suche einmal und drosselt Fortschrittsanzeige (max. 10×/s) sowie Zustandsspeicherung (max. 1×/s). Geprüft: Windows-Build lokal 0 Warnungen/0 Fehler, CI `build` und `build-ios` grün auf Commit `a11eb3a`; physische Gerätevalidierung und Geschwindigkeitsmessung stehen aus. Details: `docs/lan-transfer.md`, Mintlify-Doku (de/en) und `CHANGELOG.md`.
> **Aktualisierung 30.12.2026 – WLAN/LAN-Schnellweg (LocalSend-inspiriert):** Ecosys hat jetzt zusätzlich zu Bluetooth einen lokalen WLAN/LAN-Transport für iOS (Haupt-App und Share Extension) und Windows, inspiriert von LocalSend, aber als eigene Clean-Room-Implementierung. Lizenz: Die LocalSend-App steht unter Apache-2.0 (Upstream-`LICENSE` am 30.12.2026 geprüft); es wurde kein LocalSend-Code, keine Grafik und kein Protokolldokument übernommen oder verlinkt, und Ecosys ist nicht mit LocalSend kompatibel (LocalSend nutzt Port 53317, Ecosys 53318). Ablauf: Ein kurzer HTTP-artiger Probe `GET /ecosys/info HTTP/1.0` an TCP-Port 53318 im lokalen IPv4-`/24`-Subnetz liefert nur `{service:"ecosys-lan",version:1,name,platform,port}` (keine Multicast-/Broadcast-/Bonjour-Erkennung, kein neues Entitlement). Jede echte Verbindung beginnt mit Noise XX und 2-Byte-Big-Endian-Rahmen wie bei RFCOMM; danach gelten unverändert SAS/Pins, verschlüsselte `ecosys/1`-Frames, ausdrückliche Datei-Zustimmung, Quarantäne, SHA-256- und Byte-Prüfung. Kein Klartext-Fallback. iOS: `LANTransport.swift`; die Haupt-App betreibt den `NWListener` und empfängt (nur solange sie aktiv ist, iOS-Background-Suspension), Share Extension und App scannen/verbinden als Initiator; `NSLocalNetworkUsageDescription` in beiden Info.plists, keine App Group. Windows: `StreamSocketListener` auf 53318 und paralleler Subnetz-Scan in `BluetoothTransport.cs`, WLAN-Einträge mit Detail „WLAN · schnelles lokales Netz“; Firewall-Freigabe für private Netze nötig. Grenzen: gleiches WLAN/Subnetz, keine AP-/Client-Isolation, Empfänger-App auf iOS im Vordergrund, Android noch ohne LAN-Pfad. Geprüft: Windows-Build lokal 0 Warnungen/0 Fehler, CI (`build` und `build-ios` inkl. der drei neuen LAN-Tests) grün am 30.12.2026, Plist-Parse; physische Gerätetests stehen aus. Details: `docs/lan-transfer.md`.
> **Aktualisierung 29.12.2026 – iOS↔iOS-L2CAP-Fallback und Windows-BLE-NRE:** Der iPhone↔iPhone-L2CAP-Schnellweg fiel vermutlich wegen drei Fehlern auf GATT (~33 KB/s) zurück: (1) Der Responder schloss den L2CAP-Kanal, wenn `CBL2CAPChannel.peer` nil oder kein `CBCentral` war; der Peer dient jetzt nur noch als Rate-Limit-Schlüssel. (2) GATT-Subscribe und L2CAP-Open derselben Verbindung verbrauchten zwei der fünf Pairing-Versuche pro Peer und 10 Minuten; sie zählen jetzt als ein Versuch (`IOSPairingAttemptLimiter.tryAcquireTransportStep`, 30-s-Fenster). (3) Eine verspätete GATT-Subscription riss einen aktiven L2CAP-Transport ab; sie wird jetzt nur gemerkt, und ein späterer L2CAP-Abbruch setzt den Responder-Handshake auf GATT fort. Außerdem ergänzt ein später PSM-Callback den Dienst nach, der L2CAP-Fallback wartet 4 s statt 2,5 s, der GATT-Pump sendet 32 Fragmente pro Turn mit 2-ms-Retry, und der Bereit-Text zeigt „L2CAP“ oder „BLE-GATT“. iOS→Windows bleibt GATT-only, weil Windows keine L2CAP-API hat. Windows: `GattSubscribedClient.Session?.DeviceId?.Id` wird null-sicher gelesen (eine fehlende ID überspringt nur das Rate-Limit, nicht die Noise-Sitzung), Fehler im Subscribed-Clients-Callback räumen `activeGattClient`/`gattServerSessionActive` auf und brechen den Koordinator ab, `OnGattServerWriteRequested` holt und erledigt das Deferral im try/catch, Pairing-Dialog und Nachrichtenverarbeitung fallen fail-closed statt in den UI-Thread zu werfen, und der Absturzdialog zeigt Ausnahmetyp und obersten Stack-Frame (vollständig in `%LOCALAPPDATA%\Ecosys\crash.log`). Geprüft: Swift-/C#-Syntaxprüfung (tree-sitter); Xcode-/Windows-Build, CI und Gerätetests stehen aus.
> **Aktualisierung 29.12.2026 – „Öffnen in“/Share-Sheet-App-Zeile ohne Extension (iOS):** Die iOS-Haupt-App akzeptiert Dateien jetzt zusätzlich über `CFBundleDocumentTypes` (`public.data`, `public.content`, Rolle `Viewer`, Rang `Alternate`) und `.onOpenURL`: Dateien, die in anderen Apps über „Teilen“ → „Ecosys“ bzw. „Öffnen in…“ gewählt werden, starten die Haupt-App, werden kurz gebündelt (250 ms) und laufen durch dieselbe lokale Outbox-Validierung (`ShareOutgoingJobBuilder`, 32 Dateien, 100 MiB pro Datei, 512 MiB gesamt, SHA-256) und den bestehenden Freigabeablauf. Das braucht weder App Group noch Entitlement noch zusätzliche Extension und bleibt nutzbar, wenn Sideloadly die Extensions entfernt; die bestehende Share-Extension (ohne App Group) bleibt für Text und Transfers direkt im Filesheet erhalten. Kostenlose Apple-IDs erlauben 10 neue App-IDs pro 7 Tage; die App belegt mit Share- und Widget-Extension 3, eine Erneuerung mit gleicher Bundle-ID verbraucht keine neuen. Geprüft: Plist-/Swift-Syntaxprüfung und GitHub-CI; Gerätetest steht aus.
> **Aktualisierung 28.12.2026 – iOS↔Windows-Dateiübertragung, BLE-Tempo und Filesheet-Pfadfix:** Drei Fehler aus dem Gerätetest sind behoben: (1) Die iOS-Share-Extension bricht nicht mehr mit „unsicherer Pfad“ ab, weil die Pfadprüfung in `ShareInboxStore.swift` jetzt lexikalisch über `ShareHandoffPath` läuft und die `/private/var`-, `/private/tmp`- und `/private/etc`-Aliase normalisiert, bevor ein noch nicht angelegter Kindpfad gegen sein bestehendes Basisverzeichnis geprüft wird. (2) Der langsame BLE-Transfer (iOS-Zentralrolle wartete pro Fragment auf eine ATT-Antwort) nutzt jetzt Write Without Response mit `canSendWriteWithoutResponse`/`peripheralIsReady`-Flusskontrolle und fällt nur bei Charakteristiken ohne Write Without Response auf Write With Response zurück; die Peripheral-Rolle verarbeitet gebündelte Schreibanfragen der Reihe nach und antwortet einmal pro Callback. (3) Windows findet Geräte jetzt auch über einen aktiven BLE-Advertisement-Watcher (2,5 s, Ecosys-Service-UUID oder Name „Ecosys“) und verbindet ungepinnte Geräte per `ble:<Adresse>` über `BluetoothLEDevice.FromBluetoothAddressAsync`; außerdem nutzen iOS und Windows dieselbe Rust-BLE-Fragmentierung (`core/src/ble_fragment.rs`, Arten `0x01`–`0x04`) für jede Noise-Nachricht inklusive Handshake, der Windows-Empfänger bestätigt jeden Chunk mit `file.ack` und beantwortet `file.finish` mit `file.complete`, und der iOS-Empfänger akzeptiert das ältere `file.complete` der Windows-Sender als Abschluss. Android hat keinen BLE-Transport, Android↔iOS bleibt daher unmöglich. BLE bleibt physikalisch langsamer als AirDrop/Wi-Fi. Geprüft: `cargo test --all-targets` mit 63 Tests, .NET-8-Build von `Ecosys.Windows` und `Ecosys.SelfTest` mit 0 Warnungen/0 Fehlern, Swift-Syntaxprüfung (tree-sitter); offen: Swift-/Xcode-Kompilierung und Swift-Tests, Windows-SelfTest-Lauf sowie echte iPhone-/Windows-Gerätetests.
> **Aktualisierung 28.12.2026 – Filesheet-Transfer ohne App Group (iOS):** Die iOS-Share-Extension ist jetzt eigenständig und nutzt keine App Group mehr: Sie kopiert ausgewählte Dateien/Bilder/Text in ein eigenes temporäres Sitzungsverzeichnis, validiert Manifest, Namen, Größen und SHA-256 und führt die Übertragung im Vordergrund selbst aus (kompakte SwiftUI-Ansicht mit Geräteauswahl, großem „Jetzt teilen“-Knopf, Fortschritt mit Warnung). Der Sicherheitscode wird nur bei unbekanntem Gerät oder wenn der gespeicherte Noise-Schlüssel nicht innerhalb der letzten 15 Minuten erfolgreich autorisiert wurde angezeigt (`IOSNoiseTrustPolicy` + lokaler `IOSNoiseTrustRecencyStore`, Zeitstempel erst nach erfolgreichem `authorize`). Die Ecosys-App selbst kann über `.fileImporter` Dateien auswählen, lokal unter `Application Support/Ecosys/OutgoingInbox` vorbereiten und sendet erst nach ausdrücklichem „Jetzt teilen“ über dieselbe authentifizierte Noise-XX-Sitzung. App Group-Entitlements und das `ecosys://`-Schema wurden entfernt; der Live-Activity-Abbruch nutzt `UserDefaults.standard`. Die Extension hat eine eigene Keychain-Identität und eigene Pins (kein geteilter Keychain-Zugriff ohne App Group); der Empfänger verlangt weiterhin ausdrückliche Zustimmung, Quarantäne und SHA-256-Prüfung. Geprüft: Swift-Syntaxprüfung, Plist-/Projektprüfung; Swift-Kompilierung und Gerätetests stehen über GitHub-CI bzw. echte iPhones aus.
> **Aktualisierung 15.12.2026 – iOS-Share-Sheet-Dateiübertragung (iPhone zu iPhone):** Die iOS-Dateiübertragung ist im Quellcode implementiert: Die Share Extension übergibt Dateien/Bilder/Text über die geschützte App Group `group.com.tomologaming.ecosys` mit validiertem Manifest, Hashes und atomarem Staging→Pending→Processing-Handoff, ohne selbst Bluetooth oder Noise zu verwenden. Die Haupt-App übernimmt den Auftrag, wählt das Ecosys-iPhone, führt Noise XX mit expliziter SAS-Bestätigung (bzw. gepinntem Noise-Schlüssel) aus und überträgt ausschließlich über die authentifizierte Sitzung. Der Rust-Core validiert/encodiert `file.offer`/`file.accept`/`file.chunk`/`file.ack`/`file.finish`/`file.complete`/`file.cancel`/`file.error`, prüft Sequenz, Größe und SHA-256 und unterstützt die idempotente Wiederholung des letzten exakten Chunks; die bestehende `IOSFileQuarantineReceiver`-Quarantäne wird erst nach vollständiger Prüfung nach „Received Files“ verschoben. BLE-Nachrichten (inkl. Handshake) werden ATT-limitiert als `[flags][index:2 BE][payload]` fragmentiert, mit begrenztem Puffer und strenger Wiederzusammensetzung. CoreBluetooth-State-Restoration und Background-Modes sind eingerichtet; Noise-Schlüssel bleiben absichtlich nur im Speicher, daher erzwingt eine wiederhergestellte Verbindung einen frischen Noise-XX-Handshake, und eine unterbrochene Übertragung wird als unterbrochen/fehlgeschlagen persistiert und nur sauber von vorn (unvollständige Dateien) wiederholt. Eine ActivityKit-Live-Activity (inkl. Dynamic Island und Abbrechen-Intent) zeigt den Fortschritt, führt aber selbst keinen Transfer aus und garantiert keine Hintergrundausführung. iOS-Plattformgrenzen: Share Extensions können ihre Host-App nicht zuverlässig öffnen (best-effort `ecosys://transfer/<id>` plus persistenter App-Group-Auftrag); Hintergrund-BLE und Live Activities sind Best-Effort und werden von iOS gedrosselt/beendet. Windows ist ausdrücklich nicht Teil dieses Auftrags und unverändert. **Verifikationsstand:** Rust-Tests (49) sind erfolgreich; die Umgebung hatte kein macOS/Xcode/Swift/Simulator und keine echten iPhones, daher wurden iOS-Build, Swift-Tests, Widget-Einbettung und ein echter BLE-Transfer nicht lokal ausgeführt. CI und physische Gerätevalidierung stehen aus. Details: `docs/ios-share-sheet-file-transfer.md`. Es existiert keine separate Datei `verschlüsselung.md` und kein Audit-Skill/Dokument im Repository oder Account; die vorhandenen Sicherheitsvorgaben/Audit-Ergebnisse in `VERSCHLÜSSLUNG.MD`, `protocol/security.md`, `docs/security-m2-fail-closed.md` und `docs/secure-session-engine-m2.md` wurden berücksichtigt (Fail-Closed, keine BLE-ID als Identität, begrenzte Parser/Puffer, Zeroisierung, Keychain-Pins, explizite SAS, Quarantäne, kein Klartext-Fallback).

> **Aktualisierung 28.12.2026 (maßgeblicher Implementierungsstand):** Die nachfolgende historische Tabelle und der ursprüngliche Meilensteinplan sind an mehreren Stellen überholt. Android RFCOMM, Windows RFCOMM/BLE GATT und iOS BLE verwenden inzwischen live die authentifizierten Rust-Frame-APIs. Alle drei Plattformen validieren empfangene `ecosys/1`-Nachrichten im Rust-Core, binden die Sender-ID an den authentifizierten Noise-Static-Key, wenden Replay-Schutz an und leiten validierte `hello`-, `text`-, `receipt`- und Datei-Nachrichten an die jeweilige UI weiter. Ausgehende Textnachrichten werden mit dem Rust-Encoder erstellt und ausschließlich über die autorisierte Noise-Sitzung verschlüsselt übertragen. Empfangene Textnachrichten lösen nach erfolgreicher Validierung eine verschlüsselte Zustellbestätigung aus. Windows (RFCOMM und fragmentiertes BLE) und Android (RFCOMM) implementieren Dateiübertragung mit Zustimmung, Quarantäne und SHA-256-Prüfung; Windows nutzt die gemeinsame Rust-BLE-Fragmentierung für Anwendungsframes. iOS implementiert die iPhone-zu-iPhone-Dateiübertragung über das Share Sheet mit eigenem `file.offer`/`ack`/`finish`/`complete`-Ablauf und eigener BLE-Fragmentierung (Quellcode und Unit-Tests; Xcode/CI- und Gerätevalidierung ausstehend). Die iOS- und die Windows/Android-Protokolle sind noch nicht vereinheitlicht; Dateiübertragung zwischen iOS und Windows/Android sowie Zwischenablage bleiben deaktiviert. Physische Cross-Platform-Tests, Fuzzing und unabhängiges Krypto-Review sind weiterhin offen. Für den aktuellen Stand sind `README.md` und `docs/roadmap.md` maßgeblich.
> **Aktualisierung 11.12.2026 – Beginn der Dateiübertragung:** Im gemeinsamen Rust-Core liegt nun eine erste transportneutrale Empfänger-Zustandsmaschine (`core/src/file_transfer.rs`). Sie erzwingt explizite Annahme, begrenzt Dateien auf 100 MiB, validiert bereinigte Dateinamen und strikt sequenzielle 32-KiB-Chunks und prüft am Ende SHA-256. Bei fehlerhaften oder falsch sortierten Chunks wird der Transferzustand geschlossen. Die Spezifikation steht in `protocol/messages.md`. **Das ist noch kein aktivierter Dateitransfer:** Nachrichten-Dispatch/FFI, Sender, BLE-Fragmentierung, iOS-Dateiauswahl, Quarantäne-Speicher und iOS-Empfangsoberfläche sind noch nicht integriert. Bis diese Teile fertig und getestet sind, bleibt Dateiübertragung deaktiviert. Windows-Installer/Inno-Workflow bleibt unverändert.
> **Aktualisierung 27.12.2026 – Dateiübertragung in Windows:** Der gemeinsame Rust-Core umfasst jetzt validierte Encoder für `file.start`, `file.accept`, `file.reject`, `file.chunk` (Standard-Base64) und `file.complete` sowie die bestehende Empfänger-Zustandsmaschine, exportiert über `ecosys_ios_encode_file_*` und `ecosys_windows_*`. Der Windows-Client nutzt sie für Dateitransfer in beide Richtungen über RFCOMM: Dateiangebote werden erst nach ausdrücklicher Zustimmung angenommen, Chunks von Rust geprüft und in `%LOCALAPPDATA%\Ecosys\Quarantine` geschrieben, die fertige Datei wird nach SHA-256- und Bytezahlprüfung sicher nach `Downloads\Ecosys` verschoben; bei Ablehnung, Protokollfehler, Digest-Fehler oder Trennung wird die unvollständige Datei gelöscht. Über BLE lehnt Windows Dateiangebote ab, weil der ~44-KiB-Chunk-Envelope nicht in ATT-Payloads passt (BLE-Fragmentierung fehlt weiterhin). Android und iOS müssen die `file.*`-Nachrichten noch in Transport und UI verdrahten; iOS braucht dafür zusätzlich BLE-Fragmentierung oder einen anderen Transport. Chunk-ACK, Abbruch und Resume sind nicht Teil von Protokoll v1. Geprüft: 47 Rust-Tests, .NET-Build 0 Warnungen/0 Fehler, Rules-Prüflogik-Harness; offen: Windows-UI-Lauf, nativer SelfTest-Lauf, echte Geräteübertragung und Cross-Platform-Dateitests. Maßgeblich bleiben `README.md`, `protocol/messages.md` und `docs/windows-noise-core.md`.
> **Aktualisierung 28.12.2026 – Dateiübertragung und BLE-Fragmentierung (Stand nach dem Merge mit iOS-Share-Sheet):** Der gemeinsame Rust-Core enthält die transportneutrale BLE-Fragmentierung (`core/src/ble_fragment.rs`, Paketarten `0x01` Single, `0x02` First mit 2-Byte-Gesamtlänge, `0x03` Middle, `0x04` Last; max. Frame 65.535 Bytes), exportiert über `ecosys_ios_ble_*`/`ecosys_windows_ble_*`, sowie Android-JNI-Bindings für die fünf Datei-Encoder und den Empfänger. Windows nutzt die Rust-Fragmentierung für authentifizierte BLE-Anwendungsframes (Handshake-/Steuerungsnachrichten bleiben roh); iOS nutzt `BLEFragmentCodec` (`[flags:1][fragment index:2 BE][payload]`) für jede Noise-Nachricht. Android (RFCOMM) und Windows (RFCOMM/BLE) verdrahten Dateiangebote, ausdrückliche Zustimmung, private Quarantäne, Rust-Chunkprüfung, SHA-256-/Bytezahlprüfung und sichere Ablage (Windows `Downloads\Ecosys`, Android app-spezifischer `Download/Ecosys`-Ordner) mit dem `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete`-Ablauf; unvollständige Dateien werden bei Ablehnung, Fehler oder Trennung gelöscht. iOS implementiert die iPhone-zu-iPhone-Share-Sheet-Übertragung mit `file.offer`/`file.ack`/`file.finish`/`file.complete`/`file.cancel`/`file.error`, Quarantäne, SHA-256-Prüfung und Ablage unter `Documents/Received Files` (Quellcode/Unit-Tests; Xcode/CI- und Gerätevalidierung ausstehend). Die iOS- und Windows/Android-Formate (Protokoll und BLE-Fragmentierung) sind noch nicht vereinheitlicht; plattformübergreifende Dateiübertragung mit iOS und Zwischenablage bleiben deaktiviert. Geprüft: `cargo test` mit 62 Tests und .NET-Build 0 Warnungen/0 Fehler; Swift/Kotlin wurden in dieser Linux-Umgebung nicht kompiliert, physische Geräte- und Cross-Platform-Tests stehen aus. Maßgeblich bleiben `README.md`, `protocol/messages.md`, `docs/ios-noise-core.md`, `docs/ios-share-sheet-file-transfer.md` und `docs/windows-noise-core.md`.

Ecosys v1 – Implementierungsplan (BLE-Dateitransfer)
Stand: 04. Dezember 2026 · Aufbau top-down: Ziel → Architektur → Protokoll → Plattformen → Meilensteine → Tests → Risiken

> **Wichtig – Ist-Stand hat Vorrang:** Dieses Dokument hält das ursprüngliche Zielbild und den
> geplanten Meilensteinablauf fest. Die folgende Übersicht beschreibt den tatsächlichen
> Repository-Stand am 04.12.2026 und ersetzt abweichende Aussagen im älteren Plan. Die Architektur
> wurde inzwischen konkretisiert: gemeinsamer Rust-Sicherheitskern, native Plattform-Shells,
> JNI auf Android sowie C-ABI/Swift und C-ABI/.NET auf Apple bzw. Windows.

## Aktueller Implementierungsstand (04.12.2026)

| Bereich | Tatsächlicher Stand | Noch offen |
|---|---|---|
| Rust-Core | Noise XX, SAS/Pairing/Trust, SecureSession, AEAD-Frames und begrenzter FrameDecoder implementiert; PR #96 gemerged | Fuzzing, unabhängiges Krypto-Review |
| Android | JNI, Keystore, Live-RFCOMM-Noise-XX/SAS, validierter Empfang, verschlüsselter Textversand und automatische Zustellbestätigungen | physische Interoperabilität, BLE, ausgehende Nutzdaten größerer Länge |
| iOS/iPadOS | Swift-C-ABI, Keychain, Live-CoreBluetooth-Noise-XX/SAS, validierter Empfang, verschlüsselter Textversand und automatische Zustellbestätigungen, iPhone-zu-iPhone-Share-Sheet-Dateiübertragung mit BLE-Fragmentierung und Live Activity (Quellcode/Unit-Tests) | Xcode/CI- und echte Gerätevalidierung, plattformübergreifende Dateiübertragung |
| Windows | C-ABI, .NET-Wrapper, DPAPI, Live-RFCOMM/BLE-Noise-XX/SAS, validierter Empfang, verschlüsselter Textversand und automatische Zustellbestätigungen, Dateiübertragung über RFCOMM und fragmentiertes BLE | physische Interoperabilität, plattformübergreifende Dateiübertragung mit iOS |
| Web Bluetooth | Discovery und lokale Datei-Vorschau | sicherer Handshake und verschlüsselte Übertragung |
| Text/Dateien | Sicherer Textversand und automatische Zustellbestätigungen; lokale Share-Staging-Flows vorhanden | Zwischenablage und sichere Dateiübertragung |

**Sicherheitsgrenze:** Eine Bluetooth-Verbindung, gespeicherte lokale Freigabe, erzeugte Identität
oder ein erfolgreicher Noise-Handshake allein öffnet keinen Datenkanal. Android RFCOMM, Windows RFCOMM/BLE GATT und iOS BLE verwenden nach beidseitiger Noise-Autorisierung die authentifizierte Rust-Frame-API. Empfangene `hello`-/`text`-/`receipt`-Nachrichten werden im Rust-Core validiert, an den Noise-Peer gebunden und gegen Replay geschützt. Textversand erfolgt nur nach expliziter Benutzeraktion und über den Noise-Kanal. Windows fragmentiert authentifizierte BLE-Anwendungsframes mit der gemeinsamen Rust-Transportfragmentierung, während Handshake-/Steuerungsnachrichten roh bleiben; iOS fragmentiert jede Noise-Nachricht mit `[flags:1][fragment index:2 BE][payload]` und weist zu kleine ATT-Limits fail-closed ab. Dateiübertragung ist auf Windows (RFCOMM/BLE) und Android (RFCOMM) sowie als iPhone-zu-iPhone-Share-Sheet-Ablauf auf iOS implementiert; plattformübergreifende Dateiübertragung mit iOS und Zwischenablage bleiben gesperrt.


1. Ziel und Abgrenzung
Ziel v1: Eine Datei von Gerät A zu Gerät B senden wie bei AirDrop, über Bluetooth Low Energy, zwischen iOS, Android, Windows, macOS und Linux (alle Richtungen), Ende-zu-Ende verschlüsselt, ohne Cloud und ohne Konto.
Nicht-Ziele v1: Empfang im iOS-Hintergrund, Wi-Fi-Beschleunigung (v2), Ordner und Mehrfachauswahl (v1.1), Gruppen, Internet-Relay.
Definition of Done v1:
• Alle 5 Plattformen senden und empfangen untereinander eine 10-MB-Datei fehlerfrei (Matrix in Abschnitt 8).
• Erstes Pairing nur mit bestätigtem Vergleichscode, spätere Transfers mit gepinntem Schlüssel.
• Abbruch, Verbindungsverlust und Wiederaufnahme sind getestet.
• Fuzzing der Parser läuft in der CI ohne Crash, die Krypto-Schicht hat ein strukturiertes Review hinter sich.
2. Architektur
2.1 Entscheidung ADR-001: gemeinsamer Core plus native BLE-Shells
Problem: Die BLE-Peripheral-Rolle (Advertising plus GATT-Server) bieten plattformübergreifende Bibliotheken kaum an. Jede Plattform braucht also ohnehin nativen BLE-Code.
Umgesetzte Entscheidung:
• Gemeinsamer core/-Rust-Crate: Noise XX, Pairing/Trust, SecureSession und Framing.
• Native Shells behalten Bluetooth, UI und plattformspezifischen Secret-Store.
• Android nutzt JNI; iOS und Windows nutzen schmale C-ABIs mit Swift- bzw. .NET-Ownership-Wrappern. Windows speichert Noise-Identität und Pins mit DPAPI CurrentUser.
• Linux/macOS sind noch nicht implementiert. Die ursprüngliche UniFFI-/C#-Core-Alternative ist nicht der aktuelle Architekturstand.
2.2 Schichtenmodell
Schicht
Aufgabe
Wo
L5 App/UI
Dateiauswahl, Geräteliste, Dialoge, Sichtbarkeitsmodus
Shell
L4 Transfer
Offer, Accept, Chunks, Resume, Hash-Prüfung
Core
L3 Sicherheit
Noise XX, Trust-Store, Vergleichscode (SAS)
Core
L2 Framing
Nachrichtentypen, Fragmentierung
Core
L1 Transport
Byte-Kanal: L2CAP oder GATT
Shell
L0 BLE
Advertising, Scan, GATT, L2CAP
Betriebssystem
2.3 Repository-Struktur
ecosys/
  core/            Rust-Crate: frame, noise, pairing, trust, transfer, session
    tests/  fuzz/
  bindings/        swift, kotlin, csharp
  apps/            android, ios, macos, windows, linux
  docs/            threat-model.md, protocol.md, adr/
  tools/           simulator, mitm-harness
2.4 Weitere Entscheidungen
• ADR-002: Kein OS-Bluetooth-Pairing. Die GATT-Characteristics verlangen keine BLE-Sicherheit, alles Schützende passiert in der App-Schicht. Das vermeidet Pairing-Dialoge und plattformabhängiges Verhalten.
• ADR-003: v1 nutzt immer Noise XX und prüft danach den entfernten Schlüssel gegen den Trust-Store. Noise IK (schneller, 1 Roundtrip) braucht einen Identitäts-Hinweis im Advert, der auf iOS nicht sauber möglich ist, und kommt deshalb erst in v1.1.
• ADR-004: Rollen. Wer empfangen will, ist Peripheral (advertist, GATT-Server). Wer sendet, ist Central (scannt, verbindet).
• ADR-005: Kryptobibliotheken nur geprüfte Standardimplementierungen (Rust: snow, chacha20poly1305, blake2). Keine eigenen Primitive.
3. Bedrohungsmodell (Kurzfassung)
Bedrohung
Gegenmaßnahme
Passives Mithören (BLE-Sniffer)
Noise-Verschlüsselung (ChaCha20-Poly1305), Gerätenamen erst im verschlüsselten Handshake
Aktiver Man-in-the-Middle
Vergleichscode beim ersten Pairing, danach Key-Pinning
Replay
AEAD mit Zähler-Nonce, frische Ephemeral-Schlüssel je Sitzung
Relay (BLE wird weitergeleitet)
Vergleichscode muss auf beiden Geräten gleich sein, Nutzer bestätigt Gegenüber
Spam und DoS
Sichtbarkeit nur zeitlich begrenzt, Rate-Limit, genau eine aktive Sitzung
Bösartige Datei
Explizite Annahme, Dateinamen bereinigen, Quarantäneordner, nie automatisch öffnen
Tracking
Kein Name und keine feste ID im Advert, Unsichtbarkeit außerhalb des Empfangsmodus
Gestohlenes Gerät
Schlüssel im Secret-Store der Plattform, Geräte aus Vertrauensliste entfernbar
4. Protokoll im Detail
4.1 GATT-Service
Einmalig eine eigene 128-Bit-UUID erzeugen (ECOSYS_SVC) und in docs/protocol.md festschreiben.
Characteristic
Eigenschaft
Inhalt
INFO
Read
Protokollversion (1 Byte), Flags (Bit 0: L2CAP verfügbar), PSM (2 Byte)
TX
Write Without Response
Frames vom Sender zum Empfänger
RX
Notify
Frames vom Empfänger zum Sender
4.2 Advertising und Scan
• Advert enthält nur Flags und die Service-UUID (21 Byte). Das funktioniert auf allen Plattformen, auch iOS.
• Advertising läuft nur im Empfangsmodus („Sichtbar“), Intervall 100 bis 250 ms, automatisches Ende nach 10 Minuten mit sichtbarem Banner.
• Der Sender scannt mit UUID-Filter. Namen stehen nicht im Advert, daher gibt es eine Resolve-Probe: Der Sender verbindet kurz mit den bis zu 5 stärksten Treffern, führt die Handshake-Nachrichten 1 und 2 aus, liest den Gerätenamen aus dem verschlüsselten Payload und trennt wieder. Die Liste zeigt dann „Moritz’ Laptop“ statt „Gerät in der Nähe“.
4.3 Verbindung und Transportwahl
1.  Central verbindet, fordert maximale MTU an (Ziel 247 bis 517) und, wo möglich, 2M-PHY.
2.  Central liest INFO.
3.  Tier A (L2CAP CoC): Beide Seiten unterstützen es, also Verbindung über den PSM. Kanal ist ein Byte-Stream, jede Nachricht bekommt ein 2-Byte-Längenpräfix (Big Endian).
4.  Tier B (GATT-Fallback): Frames über TX und RX, mit Fragmentierung (4.4).
5.  Zielwerte, in M2 zu messen: L2CAP mindestens 100 KB/s, GATT mindestens 20 KB/s.
4.4 Framing
GATT-Fragment: flags(1) | msgId(1) | fragIdx(2, BE) | payload
• flags: Bit 0 = START, Bit 1 = END.
• Payload-Größe je Fragment = ATT-MTU − 3 − 4.
• Wiederzusammensetzung strikt in Reihenfolge, maximale Nachrichtengröße 65 535 Byte (Noise-Limit), Timeout 10 s, bei Lücke oder Überlänge Verbindung abbrechen.
4.5 Noise-Handshake
• Muster: Noise_XX_25519_ChaChaPoly_BLAKE2s.
• Prologue: "ecosys/1" plus Service-UUID-Bytes. Das bindet den Handshake an dieses Protokoll.
• Nachricht 1 (Initiator): e.
• Nachricht 2 (Responder): e, ee, s, es; die aktuell implementierte Plattformintegration verwendet leere Handshake-Payloads.
• Nachricht 3 (Initiator): s, se; auch hier werden derzeit keine App-Daten im Handshake transportiert.
• Ein HELLO-Payload ist erst nach erfolgreicher Authentifizierung als verschlüsseltes App-Frame zulässig; die alte Planung eines HELLO-Payloads in der Noise-Aushandlung ist nicht der aktuelle Stand.
• Nach dem Handshake: zwei CipherStates, jede Nachricht ist AEAD-verschlüsselt, Nonce ist ein 64-Bit-Zähler. Rekey nach 2^32 Nachrichten oder bei Sitzungsende (de facto nie erreicht).
• Versionsabgleich: Bei unbekannter Hauptversion ABORT(VERSION_UNSUPPORTED).
4.6 Pairing und Trust-Store
• Nach Handshake-Ende vergleicht jede Seite den entfernten statischen Schlüssel mit dem Trust-Store.
• Bekannt: Weiter ohne Rückfrage, außer der Empfänger hat „immer fragen“ aktiviert.
• Unbekannt: Vergleichscode (SAS). Er entsteht aus HKDF-BLAKE2s(handshake_hash, info="ecosys/sas/1"), die ersten 4 Byte als Zahl, modulo 10^8, angezeigt als 8 Ziffern in zwei Vierergruppen. Beide Nutzer bestätigen „Stimmt überein“ oder „Stimmt nicht“. Erst nach beidseitiger Bestätigung (Nachricht CONFIRM_PAIR) wird der Schlüssel gespeichert.
• Warum 8 Ziffern: 6 Ziffern lassen sich bei Man-in-the-Middle eher durch Probieren treffen. Zusätzlich gelten Handshake-Timeout 15 s pro Schritt und höchstens 3 Pairing-Versuche pro 5 Minuten. Dieses Verfahren kommt in M8 in das Krypto-Review.
• Schlüssel geändert: Gleicher Gerätename, aber anderer Schlüssel führt zu einer deutlichen Warnung, nie zu stillem Überschreiben.
• Trust-Store-Eintrag: Schlüssel (32 Byte), Gerätename, Plattform, Zeitpunkt des Pairings, Flag „immer fragen“.
4.7 Nachrichtentypen (nach dem Handshake)
Typ
Name
Inhalt
0x02
CONFIRM_PAIR
leer
0x10
OFFER
file_id (16, zufällig), Name, Größe (8), MIME (optional)
0x11
ACCEPT
file_id, resume_offset (8)
0x12
REJECT
file_id, Fehlercode
0x20
CHUNK
transfer_id (4), offset (8), Daten
0x21
ACK
transfer_id, next_offset (8)
0x30
DONE
transfer_id, SHA-256 der Datei (32)
0x31
DONE_OK
transfer_id
0x3E
PING
leer, Keepalive alle 10 s bei Leerlauf
0x3F
ABORT
Fehlercode
Fehlercodes: 0x01 USER_DECLINED, 0x02 NO_SPACE, 0x03 TOO_LARGE, 0x04 HASH_MISMATCH, 0x05 PROTOCOL_ERROR, 0x06 TIMEOUT, 0x07 VERSION_UNSUPPORTED, 0x08 BUSY, 0x09 PAIRING_FAILED.
4.8 Ablauf einer Übertragung
1.  Empfänger: Sichtbar-Modus an (Peripheral, Advertising).
2.  Sender: Datei wählen, Scan, Resolve-Probe, Gerät antippen.
3.  Verbindung, Transportwahl, Handshake, bei Unbekannt Pairing mit SAS.
4.  Sender schickt OFFER. Empfänger prüft Größenlimit und freien Speicher und zeigt einen Dialog „X möchte Name (Größe) senden“.
5.  Annahme führt zu ACCEPT mit resume_offset (0, oder Offset einer vorhandenen .part-Datei des gleichen Senders und der gleichen file_id).
6.  Sender schickt CHUNKs (Standard 8 KiB Klartext, nach max_chunk verhandelt), Empfänger quittiert mit ACK alle 16 Chunks. Empfänger schreibt in eine .part-Datei im Quarantäneordner.
7.  Sender schickt DONE mit SHA-256. Empfänger berechnet den Hash der .part-Datei. Bei Übereinstimmung wird sie in den Zielordner verschoben (DONE_OK), sonst gelöscht (ABORT HASH_MISMATCH).
8.  Bei Verbindungsverlust bleibt die .part-Datei höchstens 24 Stunden erhalten, Wiederaufnahme über Schritt 5.
5. Plattformdetails
Plattform
Central
Peripheral
L2CAP CoC
Besonderheiten
Android
ja
ja (BluetoothLeAdvertiser, BluetoothGattServer)
ja ab API 29 (Insecure-Variante, da App-Verschlüsselung)
Berechtigungen BLUETOOTH_SCAN, BLUETOOTH_ADVERTISE, BLUETOOTH_CONNECT ab API 31. GATT-Fehler 133: Retry mit Backoff. requestMtu(517), 2M-PHY anfordern. Foreground-Service für Empfang.
iOS
ja
ja (CBPeripheralManager)
ja (publishL2CAPChannel, openL2CAPChannel)
Nur im Vordergrund zuverlässig. Advert kann nur Service-UUIDs und Local Name enthalten. Info.plist: NSBluetoothAlwaysUsageDescription.
macOS
ja
ja
ja
Wie iOS, dazu Sandbox-Entitlement com.apple.security.device.bluetooth.
Windows
ja (BluetoothLEAdvertisementWatcher) und RFCOMM
ja, mit GattServiceProvider plus Advertisement-Publisher
kein L2CAP-CoC-Pfad vorgesehen
Transport/Discovery implementiert. Rust Noise C ABI, .NET-Wrapper und DPAPI-Store sind vorhanden; Live-Handshake und verschlüsselte Frame-Integration fehlen noch.
Linux
ja
ja (BlueZ: LEAdvertisingManager1, GattManager1)
ja (L2CAP-Sockets)
Rust-Crate bluer. BlueZ ab 5.64 empfohlen. Nutzer in Gruppe bluetooth.
Folge für die Praxis: Jedes Paar mit Windows läuft über GATT (langsamer), alle anderen Paare über L2CAP.
6. Meilensteine
Aufwand als grobe Schätzung in Wochen bei Teilzeit, Gesamt etwa 24 Wochen. Die Reihenfolge hat Gründe: Windows ist deine bestehende Basis, Android hat die vollständigste BLE-API, Apple und Linux folgen, wenn das Protokoll steht.
M0 Fundament (1 Woche)
• Entscheidung ADR-001 (Rust oder C#), Repository, CI (Build, Tests, clippy, cargo-deny, cargo-audit).
• Service-UUID erzeugen, docs/protocol.md und docs/threat-model.md anlegen.
• Abnahme: CI grün, leere Crate baut für alle Zielplattformen.
M1 Core ohne Bluetooth (3 Wochen)
• Module frame, noise, pairing (SAS), trust (Trait für Speicher), transfer (Zustandsmaschine), session.
• In-Memory-Transport und ein TCP-Loopback-Transport für ein CLI-Demo (zwei Prozesse).
• Noise-Testvektoren, Property-Tests für Framing und Zustandsmaschine, Fuzz-Targets für Frame-Parser und Message-Decoder.
• Abnahme: 50-MB-Datei über simulierten Kanal mit zufälligen Disconnects und Resume, byteidentisch. Manipulierte Frames führen nie zu Panics.
M2 Erster echter Link: Android ↔ Windows (3 Wochen)
• GATT-Transport und Fragmentierung beidseitig, Peripheral-Rolle auf Windows, Central auf Android und umgekehrt.
• MTU- und PHY-Verhandlung, Echo-Test mit 100 KB, Durchsatzmessung.
• Spike: L2CAP CoC zwischen zwei Android-Geräten, Prüfung der Windows-L2CAP-Annahme.
• Abnahme: Echo fehlerfrei in beide Richtungen, Durchsatzwerte dokumentiert.
M3 Discovery und Sichtbarkeitsmodus (2 Wochen)
• Advertising nur im Empfangsmodus, 10-Minuten-Timer, Banner, Scan mit UUID-Filter, Resolve-Probe, Geräteliste mit Signalstärke.
• Abnahme: Gerät erscheint nur im Sichtbar-Modus und verschwindet nach Ablauf aus der Liste.
M4 Pairing, Trust-Store, Secret-Store (3 Wochen)
• SAS-Dialog auf beiden Seiten, CONFIRM_PAIR, Speichern des Schlüssels.
• Secret-Store-Wrapper: Android Keystore, DPAPI (und TPM-gestützt wo möglich), später Keychain und libsecret.
• Warnung bei geändertem Schlüssel, Gerät aus Vertrauensliste entfernen, Ratelimit.
• Abnahme: Gefälschte SAS-Abweichung bricht ab und speichert nichts. Zweiter Transfer läuft ohne erneute Abfrage.
M5 Transfer Ende-zu-Ende: Android ↔ Windows (3 Wochen)
• OFFER-Dialog, ACCEPT, Chunks, ACKs, Fortschritt und ETA, Abbrechen, Resume, Hash-Prüfung.
• Dateisystem-Sicherheit: Quarantäneordner, Dateinamen bereinigen, Speicherprüfung.
• Abnahme: Testfälle T1 bis T10 (Abschnitt 8) bestehen für dieses Paar.
M6 Apple: iOS und macOS (4 Wochen)
• CoreBluetooth-Shell mit L2CAP, Keychain-Anbindung, UI, Dateiauswahl (Share-Sheet, Files).
• Tests gegen Android und Windows in beide Richtungen.
• Abnahme: T1 bis T10 für alle Paare mit Apple-Beteiligung.
M7 Linux (2 Wochen)
• bluer-Shell (Peripheral, Central, L2CAP), libsecret, zuerst CLI, dann einfache GUI.
• Abnahme: T1 bis T10 für alle Paare mit Linux-Beteiligung.
M8 Härtung und Beta (3 Wochen)
• Fuzzing-Läufe verlängern, Krypto-Review (SAS-Verfahren, Nonce-Handhabung, Fehlerpfade), Stresstests.
• Randfälle: Bluetooth aus, Berechtigung verweigert, Akku niedrig, App im Hintergrund, zwei Sender gleichzeitig.
• Barrierefreiheit der Dialoge, Texte, Datenschutzhinweis (keine Daten verlassen das Gerät).
• Abnahme: Vollständige Matrix aus Abschnitt 8 grün, Definition of Done aus Abschnitt 1 erfüllt.
7. Sicherheits-Checkliste für die Implementierung
• Keine automatische Annahme von Dateien unbekannter Geräte, nie.
• Langzeitschlüssel nur im Secret-Store der Plattform, nie in Logs, nie im Klartext auf der Platte.
• Schlüsselmaterial nach Gebrauch mit zeroize überschreiben.
• Konstante Zeit bei Vergleichen von Schlüsseln und Hashes.
• Dateinamen: Pfadanteile entfernen, .. und Laufwerksangaben verwerfen, reservierte Windows-Namen (CON, NUL, COM1 und so weiter) umbenennen, Länge höchstens 255 Byte, Steuerzeichen entfernen, bei Kollision (1), (2) anhängen.
• Sofort ABORT bei jedem Protokollfehler, kein Weiterparsen.
• Genau eine aktive Sitzung, weitere Verbindungen erhalten BUSY.
• Größenlimit (Standard 100 MB, einstellbar) und Speicherprüfung vor ACCEPT.
• Logs ohne Dateinamen und Schlüssel, Debug-Logs standardmäßig aus.
• Abhängigkeiten pinnen, cargo-audit und Dependabot in der CI.
8. Testplan
Automatisiert (CI): Unit-Tests, Noise-Testvektoren, Property-Tests, Fuzzing (Frame-Parser, Message-Decoder, Dateinamen-Bereinigung), Simulator mit Disconnects, Verzögerungen und Umordnung auf GATT-Ebene.
Integrationsmatrix: 5 Plattformen, je Richtung, also 20 Paare. Pro Paar folgende Fälle:
• T1 Übertragung 10 MB, Hash identisch
• T2 Abbruch mitten in der Übertragung durch Nutzer
• T3 Verbindungsverlust und Resume
• T4 Bluetooth am Empfänger während der Übertragung ausgeschaltet
• T5 Vergleichscode unterschiedlich, Pairing wird abgebrochen
• T6 Geänderter Schlüssel löst die Warnung aus
• T7 Aufgezeichnete Sitzung wird erneut eingespielt und wird abgelehnt
• T8 Zwei Sender gleichzeitig, zweiter bekommt BUSY
• T9 Bösartige Dateinamen (..\..\x.exe, CON, 300 Zeichen)
• T10 Speicher voll auf dem Empfänger
Sicherheitstests: MITM-Harness im Simulator (zwei Handshakes mit Proxy), Manipulation einzelner Bytes im Chiffrat, abgeschnittene und überlange Frames.
9. Risiken
Risiko
Auswirkung
Gegenmaßnahme
Windows-Adapter ohne Peripheral-Rolle
Windows kann nicht empfangen
Erkennen, Hinweis anzeigen, Senden weiter möglich
iOS im Hintergrund
Empfang nur bei geöffneter App
Dokumentieren, in v1 akzeptieren
BLE-Durchsatz zu niedrig
Große Dateien dauern Minuten
ETA anzeigen, Limit-Warnung, Wi-Fi-Upgrade in v2
Android-GATT-Instabilität (Fehler 133)
Verbindungsabbrüche
Retry mit Backoff, Cache leeren, Verbindungs-Neuaufbau
SAS-Verfahren schwächer als gedacht
MITM beim Pairing möglich
8 Ziffern, Timeouts, Versuchslimit, Krypto-Review, QR-Variante in v1.1
Unterschiedliche MTU-Werte
Fragmentierungsfehler
Fuzzing und Simulator, konservative Defaults
Aufwand von fünf Plattformen
Verzögerung
Core zuerst, Plattformen nacheinander, Android und Windows als Referenz
10. Nach v1
• v1.1: Noise IK mit Identitäts-Hinweis, QR-Pairing, Mehrfachdateien, Ordner (Zip-Slip beachten), Zwischenablage.
• v2: Wi-Fi-Upgrade. BLE liefert Handshake und Schlüssel, der Datenkanal läuft über das lokale Netz oder Wi-Fi Direct mit einem aus dem Noise-Handshake abgeleiteten Schlüssel.
