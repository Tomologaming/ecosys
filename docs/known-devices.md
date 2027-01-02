# Bekannte Geräte / Known devices

## Deutsch

Ecosys merkt sich Geräte, die einmal erfolgreich per Noise authentifiziert
wurden. Diese „bekannten Geräte“ erscheinen in der festen Geräteleiste oben auf
jeder Seite, auch wenn sie bei einer Suche gerade nicht gefunden werden. Ein
Tipp bzw. Enter verbindet direkt mit einem zuvor bestätigten Gerät.

### Was gespeichert wird

Der gemeinsame Rust-Kern (`core/src/known_devices.rs`) speichert pro
Benutzerprofil eine JSON-Datei mit ausschließlich öffentlichen Angaben:

| Feld | Bedeutung |
| --- | --- |
| `id` | Noise-gebundene Geräte-ID (`noise-…`, abgeleitet aus dem öffentlichen Schlüssel) |
| `name` | Anzeigename, von dir umbenennbar |
| `platform` | `windows`, `ios`, `android`, … |
| `publicKey` | bestätigter 32-Byte-Noise-Public-Key (Hex) |
| `lastAddress` | zuletzt verwendete Transportadresse, z. B. `lan:192.168.1.23:53318` oder `ble:<UUID>` |
| `lastConnectedAt` | Zeitpunkt der letzten erfolgreichen Verbindung (Millisekunden seit Epoche) |

Private Schlüssel werden hier nie gespeichert. Die vorhandenen
Vertrauensspeicher (Windows DPAPI, Apple Keychain, Android Keystore) bleiben
unverändert für die lokale Noise-Identität und die Schlüssel-Pins zuständig.
Die Datei liegt im Benutzerprofil und nie im Repository:

- Windows: `%LOCALAPPDATA%\Ecosys\known-devices.json`
- iOS: `Application Support/Ecosys/known-devices.json`
- Android: app-privates `filesDir/known-devices.json`

Schreibvorgänge sind atomar (Temporärdatei plus Umbenennung). Defekte Einträge
werden beim Lesen übersprungen, statt die ganze Liste zu verwerfen. Der Speicher
ist auf 64 Geräte begrenzt; bestätigte Geräte werden nicht still entfernt.

### Verbinden und Sicherheit

- Die direkte Verbindung wird nur für Geräte angeboten, die zuvor bestätigt und
  gespeichert wurden. Fremde Geräte müssen weiterhin ausdrücklich gesucht und
  über den SAS-Code bestätigt werden.
- Zuerst wird die gespeicherte Adresse versucht. Schlägt das fehl (z. B. weil
  sich die IP geändert hat), folgt eine kurze Suche über den passenden Weg
  (WLAN oder Bluetooth) und die Verbindung, sobald das Gerät gefunden wird. Ist
  das Gerät nicht erreichbar, zeigt die App eine klare Meldung.
- Jede Verbindung nutzt weiter den vorhandenen Noise-XX-Handshake. Der SAS-Code
  wird auf beiden Geräten angezeigt und muss auf beiden bestätigt werden, wie
  bisher gefordert. Es gibt keinen Klartext-Fallback und kein stilles Verbinden
  mit unbekannten Geräten.
- Legt ein bekanntes Gerät einen anderen öffentlichen Schlüssel vor, warnt die
  App deutlich („Sicherheitsschlüssel hat sich geändert“) und erzwingt einen
  neuen SAS-Vergleich auf beiden Geräten. Der neue Schlüssel wird erst nach
  dieser Bestätigung gespeichert; vorher bleibt der alte Eintrag unverändert.
- „Umbenennen“ ändert nur den Anzeigenamen. „Entfernen“/„Vergessen“ löscht den
  Eintrag aus der Geräteleiste und der Liste der bekannten Geräte. Auf iOS wird
  zusätzlich der alte Schlüssel-Pin entfernt; auf Windows bleibt der
  DPAPI-Schutzspeicher unverändert. Der SAS-Schutz bleibt in jedem Fall aktiv.
- Eine Einstellung „nur offizielle Clients zulassen“ gibt es im Repository
  nicht; die bestehende Pairing- und Pin-Policy bleibt unverändert.

### Plattformen

- **Windows:** `Security/KnownDeviceStore.cs` (C-ABI-Wrapper),
  `UI/KnownDevicesCard.cs`, Geräteleiste in `UI/DeviceBar.cs` und
  `UI/EcosysForm.cs`; Schlüsselwechsel-Warnung im `PairingDialog`.
- **iOS:** `Ecosys/KnownDeviceStore.swift` und die Einbindung in
  `BluetoothManager.swift` / `ContentView.swift`. Keine kostenpflichtige
  Entitlement, keine App Group, kein Multicast/Bonjour.
- **Android:** `KnownDevices.kt` (Modell und toleranter Decoder),
  `NativeKnownDevices.kt` (JNI-Wrapper um denselben Rust-Speicher) und die
  Einbindung in `MainActivity.kt`. Android hat keinen BLE-Transport; `ble:`-
  Adressen führen wie nicht direkt erreichbar zur kurzen Suche.
- **Web:** unverändert. Der Browser-Client hat keinen Noise-Stack und speichert
  daher keine bekannten Geräte.

### Grenzen

Die physische Prüfung auf iPhone, Android und Windows steht aus. Auf iOS und
Windows wurden die Änderungen nur statisch bzw. per Build geprüft; die
Xcode-/NDK-Builds und Gerätetests müssen im CI bzw. auf echten Geräten folgen.
Der Windows-Client bietet noch kein Entfernen des alten DPAPI-Pins an.

## English

Ecosys remembers devices that completed a Noise-authenticated session once.
These "known devices" appear in the fixed device bar at the top of every page,
even when a search does not currently find them. A click or Enter reconnects
directly to a previously confirmed device.

### What is stored

The shared Rust core (`core/src/known_devices.rs`) stores one JSON file per user
profile with public metadata only: the Noise-bound device `id` (`noise-…`),
editable display `name`, `platform`, confirmed 32-byte `publicKey` (hex), last
used transport address (`lastAddress`, e.g. `lan:192.168.1.23:53318` or
`ble:<UUID>`) and `lastConnectedAt` in milliseconds since the epoch. Private
keys are never stored here; the existing trust stores (Windows DPAPI, Apple
Keychain, Android Keystore) keep handling the local Noise identity and key pins.
The file lives in the user profile, never in the repository:

- Windows: `%LOCALAPPDATA%\Ecosys\known-devices.json`
- iOS: `Application Support/Ecosys/known-devices.json`
- Android: app-private `filesDir/known-devices.json`

Writes are atomic (temporary file plus rename). Damaged entries are skipped on
read instead of dropping the whole list. The store is bounded to 64 devices;
confirmed devices are never silently pruned.

### Connecting and security

- Direct connect is offered only for devices that were confirmed and stored
  before. Unknown devices still need an explicit search and SAS confirmation.
- The stored address is tried first. If that fails (for example after an IP
  change), a short search runs on the matching path (WLAN or Bluetooth) and the
  app connects as soon as the device is found. If the device stays unreachable,
  the app shows a clear message.
- Every connection still uses the existing Noise XX handshake. The SAS code is
  shown on both devices and must be confirmed on both, as before. There is no
  plaintext fallback and no silent connect to unknown devices.
- If a known device presents a different public key, the app warns clearly
  ("security key changed") and forces a new SAS comparison on both devices. The
  new key is stored only after this confirmation; until then the old entry stays
  unchanged.
- "Rename" changes only the display name. "Remove"/"Forget" deletes the entry
  from the device bar and the known-device list. On iOS the old key pin is also
  removed; on Windows the DPAPI trust store stays unchanged. SAS protection
  stays active in every case.
- There is no "allow only official clients" setting in the repository; the
  existing pairing and pin policy is unchanged.

### Platforms

- **Windows:** `Security/KnownDeviceStore.cs` (C ABI wrapper),
  `UI/KnownDevicesCard.cs`, device bar in `UI/DeviceBar.cs` and
  `UI/EcosysForm.cs`; key-change warning in `PairingDialog`.
- **iOS:** `Ecosys/KnownDeviceStore.swift` wired into
  `BluetoothManager.swift` / `ContentView.swift`. No paid entitlement, no App
  Group, no multicast/Bonjour.
- **Android:** `KnownDevices.kt` (model and tolerant decoder),
  `NativeKnownDevices.kt` (JNI wrapper around the same Rust store) and the
  integration in `MainActivity.kt`. Android has no BLE transport, so `ble:`
  addresses are treated as not directly reachable and trigger the short search.
- **Web:** unchanged. The browser client has no Noise stack and therefore does
  not store known devices.

### Limits

Physical-device validation on iPhone, Android and Windows is still pending. iOS
and Windows changes were checked statically or by build only; Xcode/NDK builds
and device tests must follow in CI and on real devices. The Windows client does
not yet offer removal of the old DPAPI pin.
