# ecosys – statische Website

Dieser Ordner enthält die Website, die über GitHub Pages veröffentlicht wird
(`.github/workflows/static.yml`, Veröffentlichungsquelle: `./website`).

## Aufbau

- `index.html` – deutschsprachige Landingpage: Was ist ecosys, wie funktioniert es,
  Funktionen (mit ehrlichem Status), Sicherheit, Downloads, Verweise auf Doku und GitHub.
- `web/index.html` – die Web-App unter `/web`: lokale Dateiauswahl und Web-Bluetooth-
  Verbindung. Der verschlüsselte Dateitransfer im Browser ist gesperrt, bis eine
  authentifizierte Noise-XX-Sitzung im Browser integriert ist.
- `favicon.png`, `apple-touch-icon.png` – Icons für beide Seiten.

Beide Seiten sind eigenständige HTML-Dateien ohne externe Abhängigkeiten und ohne
externe Schriften oder Skripte. Alle Links sind relativ, damit die Seite unter dem
Projektpfad `/ecosys/` funktioniert.

## Funktionen und Status

Die Website beschreibt nur, was im Code vorhanden ist:

- Textnachrichten mit Zustellbestätigung, Noise-XX-Pairing mit SAS-Code und
  Dateiübertragung in den nativen Apps (mit den jeweiligen Plattformgrenzen).
- Zwischenablage: in Arbeit, in den Apps noch deaktiviert.
- NFC: geplant, noch nicht implementiert.
- `/web`: Dateiauswahl und BLE-Verbindung funktionieren; der sichere Transfer im
  Browser ist in Arbeit und bleibt fail-closed.

## Sicherheitszustand von `/web`

Web Bluetooth (Erkennung und GATT-Verbindung) und die lokale Dateiauswahl sind
verfügbar. Senden und Empfangen von App-Daten sind deaktiviert: Der alte
HELLO-/Dateitransfer ist gesperrt und eingehende BLE-Bytes werden vor jeder
Verarbeitung verworfen. Die Bridge darf bis zur Integration einer authentifizierten
Noise-XX-Sitzung nicht für Dateiübertragungen verwendet werden.

## Dokumentation

Die Mintlify-Dokumentation wird aus `docs.json`, `de/` und `en/` im Repository
veröffentlicht und ist unter https://ecosys.devs.surf/ erreichbar (Deutsch: `/de`,
Englisch: `/en`). Die Website und `/web` verlinken direkt darauf.
