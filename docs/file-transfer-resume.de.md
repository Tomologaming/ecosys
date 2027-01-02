# Abgebrochenen Dateiversand fortsetzen

Ecosys kann einen unterbrochenen Dateiversand fortsetzen, statt von vorne zu
beginnen. Der Ablauf auf dem Draht bleibt `file.offer` / `file.accept` /
`file.chunk` / `file.ack` / `file.finish` / `file.complete` innerhalb der
authentifizierten Noise-XX-Sitzung, mit der bestehenden SAS-Bestätigung und
Senderbindung. Größe und SHA-256 werden weiterhin über die ganze Datei geprüft,
bevor die Datei veröffentlicht wird.

## Was der Empfänger dauerhaft speichert

Nach ausdrücklicher Zustimmung speichert der Empfänger pro Transfer einen
dauerhaften Datensatz (JSON im App-Datenordner) und die private Teildatei
(`.part`) im Quarantäneordner.

Felder (camelCase-JSON, passend zu `TransferResumeRecord` in
`core/src/file_transfer.rs`):

| Feld | Bedeutung |
|---|---|
| `version` | Version des Datensatzes (`1`) |
| `transferId` | Transfer-ID des Angebots |
| `fileName` | Angezeigter Dateiname |
| `size` | Exakte Dateigröße in Bytes |
| `chunks` | Exakte Anzahl der 32-KiB-Blöcke |
| `sha256` | Angebotene SHA-256 der ganzen Datei (Kleinbuchstaben) |
| `receivedChunks` | Anzahl bereits angenommener und geschriebener Blöcke |
| `senderId` | Stabile `noise-…`-ID des gebundenen Absendergeräts |
| `partialPath` | Absoluter Pfad der `.part`-Datei in der Quarantäne |
| `updatedAtMs` | Zeitpunkt der letzten Aktualisierung (Unix-Millisekunden) |

Jeder angenommene Block aktualisiert den Datensatz atomar. Die Teildatei wird
erst nach erfolgreicher Prüfung von Größe und SHA-256 nach `Received Files`
bzw. `Downloads/Ecosys` verschoben.

## Ablauf der Wiederaufnahme

1. Nach Trennung, Standby, App-Schließen oder Neustart behält der Empfänger
   Teildatei und Datensatz (bis zur Aufbewahrungsfrist).
2. Der Absender sendet `file.offer` erneut mit **derselben** Transfer-ID und
   denselben Werten für `fileName`, `size`, `chunks` und `sha256` aus seinem
   gespeicherten Sendeauftrag.
3. Der Empfänger sucht seinen Datensatz und nimmt nur fort, wenn alles passt:
   authentifizierte Absender-ID, Transfer-ID, Dateiname, Größe, Blockanzahl,
   SHA-256 und die Teildatei in exakt erwarteter Länge vorhanden ist.
4. `file.accept` trägt das optionale Feld `offset`: die Anzahl bereits
   gespeicherter Blöcke. Bei einem frischen Empfang fehlt es oder ist `0`.
5. Der Empfänger spielt den gespeicherten Anfang ohne erneutes Schreiben durch
   den Rust-Empfänger (zum Neu-Hashen) und hängt neue Blöcke ab `offset` an.
6. Der Absender beginnt bei Block `offset` und sendet nur die fehlenden Blöcke.
7. `file.finish` / `file.complete` und die abschließende SHA-256-Prüfung über
   die ganze Datei bleiben gleich. Danach werden Datensatz und Teildatei
   gelöscht.

Ältere Gegenstellen kennen `offset` nicht und nehmen immer ab Block 0 an. Ein
neuer Absender ohne Offset beginnt ebenfalls bei Block 0; gemischte Versionen
übertragen Dateien daher weiterhin.

## Sicherheitsregeln

- Wiederaufnahme nur mit demselben gebundenen Geräteschlüssel (die Absender-ID
  wird aus dem authentifizierten Noise-Schlüssel abgeleitet) **und** derselben
  Transfer-ID.
- Ein fremdes Gerät mit derselben Transfer-ID sieht den alten Zwischenstand
  nicht und übernimmt ihn nicht; das Angebot gilt als neue Datei.
- Wenn Name, Größe, Blockanzahl oder SHA-256 nicht mehr passen, werden
  Datensatz und Teildatei gelöscht und der Nutzer wird mit einem normalen
  Angebot erneut gefragt.
- Scheitert die abschließende Größen-/SHA-256-Prüfung, werden Teildatei und
  Datensatz gelöscht; die Datei wird nie veröffentlicht.
- Doppelte Blöcke, Lücken, veraltete Indizes und ungültige Datensätze werden im
  Rust-Kern weiterhin abgelehnt (fail closed).
- Nur ausdrückliche Zustimmung legt eine Teildatei an. Wiederaufnahme öffnet
  die Datei nie automatisch; eine geprüfte Datei wird nur abgelegt, nicht
  geöffnet.
- Keine neuen Entitlements oder App Groups. iOS-Sideload mit kostenloser
  Apple-ID nutzt weiterhin den lokalen Application-Support-Speicher und den
  vorhandenen Dateischutz.

## Oberfläche

Windows (`windows/Ecosys.Windows`) und iOS (`ios/Ecosys`) zeigen abgebrochene
Übertragungen in einer Liste mit Dateiname, Fortschritt sowie **Fortsetzen**
und **Verwerfen** (englisch **Resume** / **Discard**). Wählt der Nutzer eine
Datei, zu der ein abgebrochener Sendeauftrag passt, bietet die App das
Fortsetzen mit derselben Transfer-ID an. Die neuen Bedienelemente sind auf
Deutsch und Englisch beschriftet.

## Aufräumen

- Abgeschlossene, verworfene, abgebrochene oder nicht mehr passende Transfers
  löschen Datensatz und Teildatei sofort.
- Datensätze älter als 7 Tage (`RESUME_MAX_AGE_MS`) werden beim Start und beim
  Aktualisieren der Liste entfernt; ihre Teildateien ebenfalls.
- Verwaiste `.part`-Dateien ohne gültigen Datensatz werden beim Start gelöscht.
- Der Nutzer kann jeden abgebrochenen Transfer jederzeit über die Liste
  verwerfen.

## Stand der Clients

- **Rust-Kern:** `TransferResumeRecord`, `encode_file_accept_offset`,
  Offset-Abfrage des Empfängers und FFI-Exporte sind umgesetzt und durch
  Rust-Tests abgedeckt.
- **Windows-Client:** im Quelltext umgesetzt und baubar (`dotnet build` mit
  `EnableWindowsTargeting`); WinForms-Oberfläche und Bluetooth-Ablauf müssen
  noch auf Windows 11 geprüft werden.
- **iOS-Client:** im Swift-Quelltext mit Unit-Tests umgesetzt; Xcode-Kompilierung
  und Gerätetest stehen aus (kein Xcode in der Build-Umgebung).
- **Android:** nicht Teil dieser Änderung.
- **CLI, Linux, macOS:** Diese Clients liegen nicht auf dem aktuellen
  `main`-Stand (sie gehören zu getrennten offenen Pull Requests). Sie nutzen
  die Wiederaufnahme noch nicht; die Rust-Kern-API steht für sie bereit.
