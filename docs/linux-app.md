# Ecosys Linux App (GNOME / Adwaita)

Status: first implementation (2 January 2027). The headless protocol, transport,
file and i18n code passes `cargo test --no-default-features` in the build
sandbox (18 tests, including a loopback pairing and a multi-chunk file transfer
between two engine instances). The GTK4/libadwaita UI type-checks with
`cargo check` against real crate sources, but it could not be linked or run in
the sandbox because the GTK system libraries were unavailable. Physical-device
and Windows/iOS interoperability tests are still pending.

## Scope

The Linux app lives in `linux/` and is independent of the CLI and macOS work.
It links the shared Rust core (`core/`) directly; no core protocol code was
duplicated or changed.

- **Receiver:** LAN listener on TCP `53318` that answers `GET /ecosys/info`
  probes and accepts incoming Noise connections as responder.
- **Sender:** IPv4 `/24` subnet probe, device list, initiator connection.
- **Pairing:** Noise XX (`Noise_XX_25519_ChaChaPoly_BLAKE2s`) with the core
  prologue; SAS from the handshake hash; explicit confirmation dialog on every
  connection (incoming and outgoing); encrypted mutual `CONFIRM_PAIR`; pinned
  keys stored in `trusted_peers.json`.
- **Files:** offer dialog with name, size and sender; accept/reject; chunk
  validation via `FileTransferReceiver`; private quarantine; SHA-256 and byte
  count check; atomic publish with safe non-colliding local names. Sends
  `file.ack` per chunk and answers `file.finish` with `file.complete`.
  Incoming legacy `file.complete` is also accepted.
- **UI:** `AdwApplicationWindow`, `AdwToolbarView` + `AdwHeaderBar`,
  `AdwNavigationSplitView` with a devices sidebar and a files page,
  `AdwMessageDialog` for SAS and file offers, `AdwToastOverlay`, system
  light/dark theme, drag and drop of files, keyboard shortcuts
  (Ctrl+O, Ctrl+R, Ctrl+S, Ctrl+D, Ctrl+W, Ctrl+Q).
- **Languages:** German and English via `--lang de|en` or the system locale.

## Wire format

Matches the existing Windows/iOS LAN path (`docs/lan-transfer.md`):

- Discovery probe: `GET /ecosys/info HTTP/1.0\r\nHost: ecosys.local\r\nUser-Agent: Ecosys-LAN/1\r\n\r\n`,
  answered with HTTP/1.0 `200 OK` and JSON
  `{"service":"ecosys-lan","version":1,"name":"…","platform":"linux","port":53318}`.
- Stream framing: two-byte big-endian length prefix for every Noise message,
  using the core `FrameDecoder` for reassembly.
- Handshake payloads: empty. Pairing confirmations: raw Noise control
  ciphertext inside the transport frame.
- Application frames: `SecureSession::encrypt_frame` output (ciphertext with its
  own two-byte frame) inside the outer transport frame, identical to the
  Windows/iOS transport code. The Linux engine verifies the decrypted
  `ecosys/1` envelope with `SecureSession::validate_message`, so sender
  binding, schema validation and replay protection come from the core.
- File flow: `file.offer` (`file.start` accepted) → `file.accept`/`file.reject`
  → `file.chunk` (Base64) with `file.ack` → `file.finish`
  → receiver verifies and publishes → `file.complete`. `file.cancel` and
  `file.error` are sent on failure. A chunk arriving before consent is a
  protocol violation and is rejected.

## Security properties and limits

- No silent receive: offers are only accepted by explicit user action; the
  receiver discards the quarantine file on reject, error, hash mismatch or
  disconnect.
- File names from peers are validated by the core and additionally sanitized
  for publishing (separators, controls, reserved characters, leading dots,
  length). The result is joined to the receive folder only; `..` cannot appear
  as a path component.
- Discovery is unauthenticated metadata, exactly like Windows/iOS. It never
  authorizes a transfer.
- Identity and peer pins are stored as JSON files with mode `0600` in
  `~/.local/share/ecosys-linux`. Unlike Android Keystore, iOS Keychain or
  Windows DPAPI, this is **not** hardware- or OS-protected. A corrupt identity
  file fails startup instead of generating a new key.
- The Linux UI always asks for SAS confirmation. Known peers on Windows or iOS
  may confirm automatically; Linux still displays the code.
- Referenced document `docs/client-integrity.md` is not present on the current
  `main` branch at the time of writing. The integrity behavior implemented here
  follows `core/src/file_transfer.rs`, `core/src/message.rs` and the Windows
  receiver (`windows/Ecosys.Windows/Sync/FileTransfer.cs`): core chunk
  validation, quarantine only, SHA-256 and exact byte count verification before
  publish, strict canonical Base64 decoding.

## Build and packaging

- Cargo manifest: `linux/Cargo.toml` (`ecosys-linux` binary, `gui` feature
  enabled by default; gtk4 0.9 with `v4_10`, libadwaita 0.7 with `v1_5`).
- Packaging files: `linux/data/de.devs.ecosys.Ecosys.desktop`,
  `linux/data/de.devs.ecosys.Ecosys.metainfo.xml`,
  `linux/icons/hicolor/scalable/apps/de.devs.ecosys.Ecosys.svg`,
  `linux/Makefile` (build, test, install, uninstall).
- CI: `.github/workflows/build-linux.yml` installs
  `libgtk-4-dev libadwaita-1-dev` on Ubuntu 24.04, runs the core tests, the
  headless Linux tests, the release build and uploads a `.tar.gz` artifact with
  binary, desktop file, metainfo and icon. Existing workflows are unchanged.
- Build dependencies: Ubuntu/Debian `build-essential pkg-config libgtk-4-dev
  libadwaita-1-dev`; Fedora `gcc pkgconf-pkg-config gtk4-devel libadwaita-devel`;
  Arch `base-devel pkgconf gtk4 libadwaita`. Rust 1.80+.

## Verification

Verified in the sandbox (2 January 2027):

- `cargo test --manifest-path linux/Cargo.toml --no-default-features`: 18 tests
  pass (`identity`, `discovery`, `files`, `i18n`, `engine`). The engine tests
  start a real TCP listener on loopback, run Noise XX, compare both SAS codes,
  require both confirmations before authentication, transfer a >100 KiB file
  in chunks, verify SHA-256 and publish it, and cover SAS rejection.
- `cargo check --manifest-path linux/Cargo.toml` (default `gui` feature)
  type-checks all GTK4/libadwaita UI code. This used pkg-config metadata only;
  the GTK libraries were not installed in the sandbox.
- Existing core tests are unaffected (`core/` was not modified).

Not verified:

- Linking and running the GTK app (GTK4/libadwaita system libraries were not
  available; use the workflow or a desktop with the packages above).
- Real window rendering, drag and drop, file dialogs and dark/light switching
  on a desktop.
- Interoperability with a physical Windows or iOS device on the LAN.
- Firewall behavior on typical desktop distributions.
