# ecosys – statische Website

Dieser Ordner enthält die Website, die über GitHub Pages veröffentlicht wird
(`.github/workflows/static.yml`, Veröffentlichungsquelle: `./website`).

## Aufbau

- `index.html` – deutschsprachige Landingpage: Was ist ecosys, wie funktioniert es,
  Funktionen (mit ehrlichem Status), Sicherheit, Downloads, Verweise auf Doku und GitHub.
- `web/index.html` – die Web-App unter `/web`: lokale Dateiauswahl, Web-Bluetooth-
  Verbindung, authentifizierte Noise-XX-Sitzung mit SAS-Code sowie verschlüsselter
  Dateiversand und Dateiempfang im Browser mit Umschalter Senden/Empfangen.
- `web/app.js` – die UI- und Transportlogik der Web-App (Web Bluetooth, SAS-Dialog,
  Dateiversand, Annahme eingehender Angebote, Empfangsfortschritt, signierte
  Prüfsummenprüfung und Speichern per Browser-Download).
- `web/ecosys-noise.js` – gebündeltes lokales Browser-Modul für Noise XX, SAS,
  verschlüsselte Frames, BLE-Fragmentierung und `ecosys/1`-Envelopes. Quelle, Build
  und Tests liegen unter `web/tools/` (`npm install && npm run build && npm test`).
- `ecosys-logo.png` – das Ecosys-Logo aus `icon/ecosys-appicon-1024.png`, verwendet in Kopf- und Fußzeile sowie im Hero beider Seiten.
- `favicon.png` (64×64) und `apple-touch-icon.png` (180×180) – aus demselben App-Icon erzeugte Icons für beide Seiten.

Die Seiten sind eigenständige HTML-Dateien ohne externe Abhängigkeiten. Sie laden
keine Schriften oder Skripte von Drittanbietern und keine Inhalte aus dem Netz. Die
Web-App unter `/web` lädt zusätzlich nur lokale, mitgelieferte Skripte aus diesem
Ordner (die gebündelten Krypto-Bibliotheken für Noise XX). Alle Links sind relativ,
damit die Seite unter dem Projektpfad `/ecosys/` funktioniert.

## Funktionen und Status

Die Website beschreibt nur, was im Code vorhanden ist:

- Textnachrichten mit Zustellbestätigung, Noise-XX-Pairing mit SAS-Code und
  Dateiübertragung in den nativen Apps (mit den jeweiligen Plattformgrenzen).
- Zwischenablage: in Arbeit, in den Apps noch deaktiviert.
- NFC: geplant, noch nicht implementiert.
- `/web`: Dateiauswahl, BLE-Verbindung und verschlüsselter Dateiversand **und**
  Dateiempfang im Browser nach Noise-XX-Handshake und SAS-Bestätigung. Der Browser
  wählt zwischen Senden und Empfangen. Beide Richtungen nutzen den bestätigten
  Dateiablauf (`file.offer` → `file.accept` → `file.chunk`/`file.ack` →
  `file.finish` → `file.complete`) und signierte SHA-256-Prüfsummen. Eingehende
  Angebote werden nie still angenommen; nach der Prüfung speichert der Nutzer die
  Datei über den normalen Browser-Download. Die Windows- und iOS-App haben dafür
  einen getrennten Bereich „Browser“ mit Anleitung. Die physische Prüfung mit echten
  Geräten steht noch aus.

## Sicherheitszustand von `/web`

Web Bluetooth (Erkennung und GATT-Verbindung), die lokale Dateiauswahl sowie der
verschlüsselte Dateiversand und Dateiempfang sind verfügbar. Der Browser ist der
Noise-XX-Initiator (BLE-Central) und spricht mit einem Ecosys-BLE-Peripheral
(Windows- oder iOS-App) über dieselbe BLE-Fragmentierung wie die nativen Apps. Vor
jeder Anwendungsnachricht stehen der Noise-XX-Handshake, die Anzeige und lokale
Bestätigung des SAS-Codes auf beiden Seiten und die verschlüsselte gegenseitige
Bestätigung (`CONFIRM_PAIR`). Es gibt keinen Klartext-Fallback; Fehler in Handshake,
Entschlüsselung oder Fragmentierung schließen die Sitzung.

Der Browser hat keinen geschützten System-Schlüsselspeicher. Seine Noise-Identität
und sein Signaturschlüssel entstehen bei jedem Verbindungsaufbau neu im Arbeitsspeicher
und werden nicht gespeichert. Deshalb erscheint jede neue Browserverbindung beim
Gegenüber als neues Gerät und verlangt immer den SAS-Vergleich; vorhandene Pin-Einträge
der nativen Apps bleiben unverändert. Eingehende Dateiangebote zeigt `/web` mit
Annehmen/Ablehnen an und akzeptiert sie nie still. Nach dem Empfang prüft der Browser
die signierte SHA-256-Prüfsumme und den angekündigten Geräteschlüssel; gespeichert wird
erst über den Knopf „Speichern“ (normaler Browser-Download). Die native App muss dafür
geöffnet bleiben und bietet einen eigenen Bereich „Browser“. Details stehen in
`docs/web-browser-transfer.md`.

## Dokumentation

Die Mintlify-Dokumentation wird aus `docs.json`, `de/` und `en/` im Repository
veröffentlicht und ist öffentlich erreichbar unter https://ecosys.devs.surf/
(Deutsch: `/de`, Englisch: `/en`, Downloads: `/de/downloads`). Die Website verlinkt
auf diese Seiten.
