# Ecosys for Linux (GNOME / Adwaita)

Native GTK4/libadwaita sender and receiver for Ecosys secure local file
transfer. It talks to Ecosys on Windows and iOS over the same LAN path
(TCP port 53318, Noise XX handshake, SAS confirmation, encrypted `ecosys/1`
frames, `file.offer`/`accept`/`chunk`/`ack`/`finish`/`complete`).

The app is licensed under the Ecosys Community License 1.0 (`../LICENSE`).

## Features

- **Receive:** the device answers Ecosys LAN discovery and accepts incoming
  connections. The SAS code is always shown in a dialog and needs explicit
  confirmation before any application data is accepted. Incoming offers are
  shown with name, size and sender; nothing is saved until you accept.
- **Send:** search the local network, pick a device, compare the SAS code on
  both devices, then send files. Files can be dropped onto the window or picked
  with Ctrl+O.
- **Integrity:** every received file goes to a private quarantine file, every
  chunk is validated by the shared Rust core (`core/src/file_transfer.rs`),
  and the final SHA-256 digest is checked before the file is moved into the
  receive folder. Hash or size mismatches delete the partial file and show an
  error. Local file names are sanitized and never leave the destination folder.
- **GNOME style:** libadwaita `AdwApplicationWindow`, header bar, sidebar with
  devices, automatic light/dark system theme, toasts, keyboard shortcuts and
  drag and drop. Progress is shown with a progress bar plus a text percentage,
  so it works without color.
- **Languages:** German and English, selected with `--lang de|en` or from
  `LC_ALL`/`LC_MESSAGES`/`LANG`.

## Build dependencies

Rust 1.80 or newer and GTK 4.10 / libadwaita 1.5 development packages.

**Ubuntu 24.04 / Debian 13:**

```bash
sudo apt-get install build-essential pkg-config libgtk-4-dev libadwaita-1-dev
```

**Fedora 40 / 41:**

```bash
sudo dnf install gcc pkgconf-pkg-config gtk4-devel libadwaita-devel
```

**Arch Linux:**

```bash
sudo pacman -S --needed base-devel pkgconf gtk4 libadwaita
```

## Build and test

```bash
cd linux
cargo test --no-default-features      # protocol, transport, files, i18n (no GTK needed)
cargo build --release                 # GTK4/libadwaita app -> target/release/ecosys-linux
./target/release/ecosys-linux --lang de
```

The headless tests do not need GTK. `--no-default-features` disables the `gui`
feature so the crate builds on hosts without GTK development packages.

## Install

```bash
cd linux
sudo make install                     # or: make install PREFIX="$HOME/.local"
```

This installs:

- `bin/ecosys-linux`
- `share/applications/de.devs.ecosys.Ecosys.desktop`
- `share/metainfo/de.devs.ecosys.Ecosys.metainfo.xml`
- `share/icons/hicolor/scalable/apps/de.devs.ecosys.Ecosys.svg`

`make uninstall` removes them.

## Usage

1. Start Ecosys on both devices in the same Wi-Fi network.
2. On Linux, either search for a device in the sidebar (Ctrl+R) and connect, or
   let the other device connect. Compare the SAS code on both screens and
   confirm it on both.
3. Drop files onto the window or choose them with Ctrl+O, then press Ctrl+S
   (or the Senden/Send button).
4. On the receiving device, accept the file offer. The file is saved to
   `~/Downloads/Ecosys` by default (or the folder chosen under
   "Zielordner / Destination folder"). If `~/Downloads` is not standard, the
   `XDG_DOWNLOAD_DIR` user directory is used.

### Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| Ctrl+O | Choose files |
| Ctrl+R | Search devices |
| Ctrl+S | Send queued files |
| Ctrl+D | Disconnect |
| Ctrl+W | Close window |
| Ctrl+Q | Quit |

### Firewall

The app listens on TCP port **53318**. On Linux distributions with a firewall
enabled, allow inbound TCP 53318 on the local network (for example
`sudo ufw allow 53318/tcp` or open the port for the private/Wi-Fi zone in
firewalld).

## Data and security notes

- Identity and pinned peer keys are stored in
  `~/.local/share/ecosys-linux/identity.json` and `trusted_peers.json` with
  mode `0600`, directory mode `0700`. They are **not** hardware-protected (no
  TPM/Keyring integration yet). A corrupt identity file is reported and never
  silently regenerated.
- Discovery (`GET /ecosys/info`) is unauthenticated metadata by design, like on
  Windows and iOS. It only reveals a display name, platform and port.
- No plaintext fallback: all file data and control messages travel through the
  Noise XX session. An invalid frame or authentication failure closes the
  session.
- SAS confirmation is always required in the Linux UI, even for previously
  pinned peers. Other platforms may auto-confirm known peers; the Linux side
  still shows the code for comparison.
- File limits from the shared protocol: 100 MiB per file, 3200 chunks of
  32 KiB, 255-byte names, one active connection and one incoming plus one
  outgoing transfer at a time.
- Quarantine files are stored in `~/.local/share/ecosys-linux/quarantine` and
  deleted on reject, error, hash mismatch or disconnect.

## Interoperability and limits

- Interoperability is implemented against the Windows and iOS LAN path as
  documented in `docs/lan-transfer.md` and the Windows receiver/sender code.
  Physical cross-platform tests are still required.
- Only IPv4 `/24` subnets around the local interface are probed; multicast,
  Bonjour and IPv6 discovery are not implemented (same as Windows/iOS).
- Only one connection is handled at a time; a second incoming connection is
  closed.
- Bluetooth transports are not implemented on Linux; this app uses LAN only.

See `docs/linux-app.md` and the Mintlify docs for the full description and the
verification status.
