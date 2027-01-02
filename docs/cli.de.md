# Ecosys-CLI (macOS und Linux)

Der Kommandozeilen-Client `ecosys` empfängt und sendet Dateien ohne App. Er
nutzt denselben Rust-Sicherheitskern (`core/`) und denselben WLAN/LAN-Transport
wie die iOS- und Windows-Clients: TCP-Port 53318, die Gerätesuche über
`/ecosys/info` und Noise-Stream-Framing mit zwei Byte Längenfeld. Er hat keine
grafischen Abhängigkeiten.

## Bauen

Voraussetzungen: Rust stable (1.75 oder neuer) und eine C-Toolchain (Xcode
Command Line Tools unter macOS, `build-essential` unter Linux).

```bash
git clone https://github.com/Tomologaming/ecosys.git
cd ecosys

# Tests
cargo test --manifest-path cli/Cargo.toml --all-targets

# Release-Binary: cli/target/release/ecosys
cargo build --manifest-path cli/Cargo.toml --release
```

Das Crate ist eigenständig (`cli/Cargo.toml`) und hängt über den Pfad von
`ecosys-core` ab; es gibt keinen Root-Cargo-Workspace, `core/` baut also wie
zuvor. Der Workflow „Build Ecosys CLI“ (`.github/workflows/cli.yml`) testet und
baut auf Ubuntu und macOS und lädt `ecosys-linux-x86_64` und
`ecosys-macos-arm64` (Binary, `.tar.gz`, `SHA256SUMS`) als Workflow-Artefakte
hoch.

Installation mit dem Skript:

```bash
scripts/install-ecosys-cli.sh
# oder ein heruntergeladenes Workflow-Artefakt installieren:
scripts/install-ecosys-cli.sh --binary ./ecosys-macos-arm64
```

Das Skript installiert standardmäßig nach `~/.local/bin/ecosys` (`--prefix`
ändert den Pfad).

## Aufruf

```text
ecosys receive [--dir <ordner>] [--once] [--yes] [--port <port>] [--name <name>]
ecosys send [--host <ip>] [--pick <nr>] [--yes] [--port <port>] [--name <name>] <datei…>
```

Globale Optionen: `--lang de|en`, `--port` (Standard 53318), `--name`
(Anzeigename in der Suche), `--yes`/`-y`, `--help`, `--version`.

### Empfangen

```bash
ecosys receive
ecosys receive --dir ~/Eingang --lang de
ecosys receive --dir /srv/inbox --yes --once   # für Skripte
```

`ecosys receive` lauscht auf TCP 53318 und beantwortet Suchanfragen. Sobald
sich ein Ecosys-Gerät verbindet, läuft Noise XX; das Terminal zeigt den
Gerätenamen und den achtstelligen SAS-Code. Erst `j`/`ja` (oder `y`/`yes`)
eingeben, wenn der Code auf beiden Geräten gleich ist. Nach der Bestätigung auf
beiden Seiten werden Dateiangebote angezeigt und müssen angenommen werden
(`--yes` nimmt automatisch an, zeigt den SAS-Code aber weiter an). Dateien
landen in einer privaten Quarantänedatei im Zielordner, werden gegen die
angekündigte Bytezahl und SHA-256 geprüft und erst dann unter einem sicheren,
kollisionsfreien Namen umbenannt. Standard-Zielordner ist `~/Downloads` (oder
`$HOME`, wenn `Downloads` fehlt). Ohne `--once` wartet der Empfänger auf weitere
Geräte.

### Senden

```bash
ecosys send foto.jpg bericht.pdf
ecosys send --host 192.168.1.20 --pick 1 --yes große-datei.iso
```

`ecosys send` sucht Ecosys-Geräte im lokalen IPv4-Netz, listet sie auf und
fragt nach der Auswahl. Mit `--host` verbindet es direkt, `--pick` wählt einen
Listeneintrag für Skripte. Nach Noise XX müssen beide Seiten den angezeigten
SAS-Code bestätigen (`--yes` bestätigt automatisch). Jede Datei wird mit Name,
Größe, Chunk-Anzahl und SHA-256 angeboten; der Empfänger nimmt an oder lehnt
ab, jeder 32-KiB-Chunk wird bestätigt, und Erfolg wird erst nach einem
authentifizierten `file.complete` mit passender Prüfsumme gemeldet.

Maximale Dateigröße ist 100 MiB (Protokoll v1). Dateinamen dürfen nicht
versteckt sein (führender Punkt), keine Pfadtrenner, Doppelpunkte oder
Steuerzeichen enthalten.

## Sicherheit

- **Noise XX überall:** `Noise_XX_25519_ChaChaPoly_BLAKE2s` mit dem
  `ecosys/1`-Prolog über die geprüfte `snow`-Implementierung aus
  `ecosys-core`. Handshake-Nachrichten tragen wie in den Apps leere Nutzdaten.
- **SAS auf beiden Geräten:** Jede Verbindung zeigt denselben achtstelligen
  SAS-Code und verlangt eine lokale Bestätigung sowie die verschlüsselte
  `CONFIRM_PAIR`-Nachricht des Gegenübers, bevor Anwendungsdaten erlaubt sind.
  Die CLI hält Vertrauen nur im Speicher: Jede Verbindung braucht eine
  SAS-Bestätigung (kein stilles Wiederverbinden, kein Überspringen).
- **Empfang nie still:** Der Empfänger muss ausdrücklich gestartet werden, jede
  Verbindung braucht eine SAS-Bestätigung und jedes Dateiangebot eine Zustimmung
  (`--yes` ist eine bewusste Option für Skripte).
- **Prüfsummen und sichere Namen:** Der gemeinsame Rust-`FileTransferReceiver`
  prüft Angebot, Chunk-Reihenfolge und Größen und hasht jeden angenommenen
  Chunk. Die CLI hasht die Datei auf dem Datenträger zusätzlich erneut, bevor
  sie aus der Quarantäne umbenannt wird. Vom Gegenüber gelieferte Namen gelten
  nur als ein Pfadsegment und können den Zielordner nie verlassen; bei
  Kollisionen wird ` (1)` angehängt.
- **Fail closed:** Ungültige Frames, ungültige Envelopes, falsche Absender-IDs,
  Replays und Authentifizierungsfehler schließen die Sitzung. Es gibt keinen
  Klartext-Rückfallweg.
- **Identität:** Die lokale Noise-Identität wird einmalig in
  `$XDG_CONFIG_HOME/ecosys/cli-identity.json` (Standard `~/.config/ecosys/`,
  überschreibbar mit `ECOSYS_CONFIG_DIR` als Ordner) mit Dateimodus 0600 angelegt. Eine
  beschädigte Identitätsdatei führt zu einem Fehler und wird nicht still
  ersetzt.

Interoperabilität: Die CLI nutzt den bestätigten Datei-Ablauf
(`file.offer`/`file.accept`/`file.ack`/`file.finish`/`file.complete`) von iOS
und Windows-Empfängern und akzeptiert das ältere Streaming-Ende
(`file.start` + `file.chunk` + `file.complete`) von Windows-/Android-Sendern.
Suchinformationen sind nicht authentifiziert und dienen nur der Anzeige des
Gerätenamens.

## Nutzung in Skripten

- Exit-Codes: `0` Erfolg, `1` allgemeiner/Netzwerkfehler, `2` Aufruffehler,
  `3` kein Gerät gefunden, `4` Sicherheit/Paarung (SAS abgelehnt, ungültige
  Bestätigung, Protokollverstoß), `5` Übertragungs-/Prüfsummen-/E/A-/Zeitfehler.
- Fehler und Abfragen erscheinen als klarer Text; Fortschritt wird ohne
  ANSI-Farben ausgegeben. Im Terminal aktualisiert eine Zeile pro Datei, in
  einer Pipe erscheint eine Zeile je 10 %.
- Sprache: `--lang de|en`, sonst `ECOSYS_LANG`, sonst
  `LC_ALL`/`LC_MESSAGES`/`LANG`, sonst Englisch.
- Nicht-interaktives Beispiel:

  ```bash
  ecosys receive --dir /srv/inbox --yes --once &
  # auf dem sendenden Rechner:
  ecosys send --host 192.168.1.20 --yes --pick 1 bericht.pdf
  ```

## Grenzen und noch nicht geprüft

- Nur der LAN-Pfad ist umgesetzt; Bluetooth steht in der CLI nicht zur Verfügung.
- Beide Geräte müssen im selben Netzsegment sein. Gäste-WLAN mit
  Client-Isolation, VPNs und Firewalls können Suche oder Verbindung blockieren.
  TCP 53318 in privaten Netzen erlauben (macOS kann nach eingehenden
  Verbindungen fragen).
- Unterstützt werden Linux und macOS; Windows baut dieses Crate nicht (dafür
  gibt es die App).
- Tests decken Handshake, SAS-Ablehnung, verschlüsselte Nachrichten, den
  kompletten Mehrdatei-Transfer (inklusive leerer und mehrteiliger Dateien),
  abgelehnte Angebote, Suchantwort-Parsing, strenges Base64 und sichere
  Zielnamen über Loopback ab. Echte Gerätetransfers gegen die iOS-/Windows-Apps
  und macOS-Builds wurden in der Linux-Entwicklungsumgebung nicht ausgeführt;
  Workflow und physische Tests stehen noch aus.
