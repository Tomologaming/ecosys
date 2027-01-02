# Ecosys CLI (macOS and Linux)

The `ecosys` command-line client receives and sends files without the app. It
uses the same Rust security core (`core/`) and the same WLAN/LAN transport as
the iOS and Windows clients: TCP port 53318, the `/ecosys/info` discovery probe
and two-byte big-endian Noise stream framing. It has no graphical dependencies.

## Build

Requirements: Rust stable (1.75 or newer) and a C toolchain (Xcode Command Line
Tools on macOS, `build-essential` on Linux).

```bash
git clone https://github.com/Tomologaming/ecosys.git
cd ecosys

# Tests
cargo test --manifest-path cli/Cargo.toml --all-targets

# Release binary: cli/target/release/ecosys
cargo build --manifest-path cli/Cargo.toml --release
```

The crate is standalone (`cli/Cargo.toml`) and depends on `ecosys-core` by path;
there is no root Cargo workspace, so `core/` builds as before. The "Build Ecosys
CLI" workflow (`.github/workflows/cli.yml`) tests and builds on Ubuntu and macOS
and uploads `ecosys-linux-x86_64` and `ecosys-macos-arm64` (binary, `.tar.gz` and
`SHA256SUMS`) as workflow artifacts.

Install with the helper script:

```bash
scripts/install-ecosys-cli.sh
# or install a downloaded workflow artifact:
scripts/install-ecosys-cli.sh --binary ./ecosys-macos-arm64
```

The script installs to `~/.local/bin/ecosys` by default (`--prefix` changes it).

## Usage

```text
ecosys receive [--dir <folder>] [--once] [--yes] [--port <port>] [--name <name>]
ecosys send [--host <ip>] [--pick <n>] [--yes] [--port <port>] [--name <name>] <file…>
```

Global options: `--lang de|en`, `--port` (default 53318), `--name` (display name
for discovery), `--yes`/`-y`, `--help`, `--version`.

### Receive

```bash
ecosys receive
ecosys receive --dir ~/Eingang --lang de
ecosys receive --dir /srv/inbox --yes --once   # script use
```

`ecosys receive` listens on TCP 53318 and answers discovery probes. When an
Ecosys device connects, it runs Noise XX and prints the peer name and the
eight-digit SAS code. Type `j`/`y` (or `ja`/`yes`) only when the code matches on
both devices. After both sides confirm, offered files are listed and need
confirmation (`--yes` accepts automatically, but the SAS is still shown).
Files are written to a private quarantine file in the target folder, checked
against the offered byte count and SHA-256, and only then renamed to a safe,
collision-free name. The default target folder is `~/Downloads` (or `$HOME` when
`Downloads` does not exist). Without `--once` the receiver waits for further
devices.

### Send

```bash
ecosys send foto.jpg bericht.pdf
ecosys send --host 192.168.1.20 --pick 1 --yes große-datei.iso
```

`ecosys send` probes the local IPv4 networks for Ecosys listeners, lists the
found devices and asks which one to use. It connects directly with `--host`,
and `--pick` selects a list entry for scripts. After Noise XX both sides must
confirm the displayed SAS code (`--yes` confirms automatically). Every file is
offered with name, size, chunk count and SHA-256; the receiver accepts or
declines it, each 32 KiB chunk is acknowledged, and success is reported only
after an authenticated `file.complete` with a matching checksum.

Maximum file size is 100 MiB (protocol v1). File names must not be hidden
(leading dot), contain path separators, colons or control characters.

## Security

- **Noise XX everywhere:** `Noise_XX_25519_ChaChaPoly_BLAKE2s` with the
  `ecosys/1` prologue, using the audited `snow` implementation from
  `ecosys-core`. Handshake messages carry empty payloads, like the apps.
- **SAS on both devices:** each connection shows the same eight-digit SAS and
  requires a local confirmation plus the encrypted `CONFIRM_PAIR` from the
  other side before any application frame is allowed. The CLI keeps trust
  in memory only, so every connection needs SAS confirmation (no silent
  reconnect, no known-device skip).
- **Receive is never silent:** the receiver must be started explicitly, every
  connection needs SAS confirmation and every file offer needs consent
  (`--yes` is an explicit opt-in for scripts).
- **Checksums and safe names:** the shared Rust `FileTransferReceiver` validates
  offers, chunk order and sizes, and hashes every accepted chunk. The CLI also
  re-hashes the file on disk before renaming it from quarantine. Peer-supplied
  names are treated as one path component only and can never leave the target
  folder; name collisions get a ` (1)` suffix.
- **Fail closed:** malformed frames, invalid envelopes, sender-ID mismatches,
  replays and authentication failures close the session. There is no plaintext
  fallback.
- **Identity:** the local Noise identity is created once in
  `$XDG_CONFIG_HOME/ecosys/cli-identity.json` (default `~/.config/ecosys/`,
  or set `ECOSYS_CONFIG_DIR` to another folder), with file mode 0600. A corrupt identity
  file fails closed and is not silently replaced.

Interoperability: the CLI implements the acknowledged file flow
(`file.offer`/`file.accept`/`file.ack`/`file.finish`/`file.complete`) used by
iOS and by Windows receivers, and it accepts the legacy streaming ending
(`file.start` + `file.chunk` + `file.complete`) from Windows/Android senders.
Discovery metadata is unauthenticated and only used to show a device name.

## Script use

- Exit codes: `0` success, `1` general/network error, `2` usage error,
  `3` no device found, `4` security/pairing (SAS rejected, invalid
  confirmation, protocol violation), `5` transfer/checksum/I/O/timeout error.
- Errors and prompts go to stderr/stdout with clear text; progress is printed
  as text without ANSI colors. On a terminal it updates one line per file; in a
  pipe it prints one line per 10 %.
- Language: `--lang de|en`, else `ECOSYS_LANG`, else `LC_ALL`/`LC_MESSAGES`/`LANG`,
  else English.
- Non-interactive example:

  ```bash
  ecosys receive --dir /srv/inbox --yes --once &
  # on the sending machine:
  ecosys send --host 192.168.1.20 --yes --pick 1 report.pdf
  ```

## Limits and not verified yet

- Only the local LAN path is implemented; Bluetooth is not available in the CLI.
- Both devices must be in the same network segment. Guest Wi-Fi with client
  isolation, VPNs and firewalls can block discovery or connections. Allow TCP
  53318 on private networks (macOS may ask for incoming connection permission).
- Linux and macOS are supported; Windows is not built by this crate (the app
  covers Windows).
- Tests cover the handshake, SAS rejection, encrypted messaging, the full
  multi-file transfer (including empty and multi-chunk files), declined offers,
  discovery parsing, strict Base64 and safe destination names over loopback.
  Real physical-device transfers against the iOS/Windows apps and macOS builds
  were not executed in the Linux development environment; the workflow and
  physical tests remain required.
