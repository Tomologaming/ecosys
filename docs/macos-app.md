# Ecosys macOS app (file sender and receiver)

Status: implemented in source under [`macos/`](../macos) (2 January 2027).
The authoring environment had no macOS, Xcode or Swift toolchain, so the Swift
code, the Rust static-library link and the app bundle were **not** compiled or
run here. The `Build macOS Client` workflow (`.github/workflows/build-macos.yml`)
builds the universal Rust core, runs the Swift tests and packages the app; run
it and test on real Macs before relying on this client.

## Scope

The macOS app is a native SwiftUI client for **receiving and sending files over
the local network**. It uses the same LAN transport (`ecosys-lan`, TCP port
53318, HTTP-style discovery probe, two-byte length framing) and the same
`ecosys/1` file protocol as the iOS and Windows clients, so it interoperates
with both over the same Wi-Fi/LAN.

- **Receive:** the Mac listens on port 53318 and answers discovery probes with
  its display name, platform `macos` and port. An inbound Noise connection
  shows the SAS code; after both sides confirm, an incoming `file.offer` opens
  a sheet with sender, file name and size. Nothing is accepted silently and
  nothing is written before the user clicks “Accept”.
- **Send:** files are picked with the standard open panel (⌘O) or dragged into
  the window, a discovered device is selected in the sidebar, and “Send to …”
  connects (if needed), performs Noise XX/SAS and sends the files one after
  another with per-chunk acknowledgement.
- **Not included:** Bluetooth/BLE transport, text messages, clipboard sync,
  NFC, video/continuity camera, Known Devices UI and file resume. These were
  outside the scope of the macOS file client.

## Architecture

| Part | Path | Purpose |
|---|---|---|
| SwiftUI app | `macos/Sources/Ecosys/` | Menu bar commands, `NavigationSplitView` sidebar (receive status, devices, files), detail views, pairing sheet, incoming offer sheet, settings, drag and drop |
| Kit / model | `macos/Sources/EcosysKit/` | `NoiseCore` C-ABI wrapper and Keychain store, `LANTransport` (discovery, listener, framing), `FileTransferProtocol` (rules, schema parser, sender state machine, file safety, chunker), `QuarantineReceiver`, `AppModel`, `L10n` (German/English) |
| C module | `macos/Sources/CEcosysCore/` | Module map and header for the existing `ecosys_ios_*` C ABI exported by the shared Rust core |
| Rust core | `core/` | Unchanged. Noise XX, SAS, encrypted pairing confirmation, trust authorization, authenticated frames, `ecosys/1` validation, file encoder and consent-gated `FileTransferReceiver` |
| Bundle support | `macos/Support/Info.plist`, `macos/scripts/build-app.sh` | App bundle with `NSLocalNetworkUsageDescription`, app icon and ad-hoc signature for local test builds |
| Tests | `macos/Tests/EcosysKitTests/` | Chunking/name rules, wire parser, sender state machine, file safety, chunker, LAN framing/discovery parser, localisation tables, and Rust Noise FFI (handshake, SAS, confirmations, encrypted frame, sender binding, replay guard, tampered confirmation) |

The macOS app links `libecosys_core.a` statically (built from `core/` with the
existing `ecosys_ios_*` C ABI symbols, the same state machine used by iOS and
Windows) and calls it for all cryptography, trust pinning, envelope encoding
and validation and file receiver state. Swift never reimplements the protocol
or the file receiver state machine. `core/` itself was not modified; the macOS
app uses the existing C ABI.

## Protocol compatibility

The LAN transport matches the iOS `LANStreamCodec` and Windows
`RfcommNoiseFraming`:

- Discovery request: `GET /ecosys/info HTTP/1.0\r\nHost: ecosys.local\r\nUser-Agent: Ecosys-LAN/1\r\n\r\n`;
  response is an HTTP 1.0 200 JSON document
  `{"service":"ecosys-lan","version":1,"name":…,"platform":"macos","port":53318}`.
  Probing is limited to the local IPv4 `/24` (at most 254 hosts, 48 parallel
  probes, 0.45 s timeout).
- Connections starting with `'G'` are treated as discovery probes; any other
  connection is a Noise connection.
- Stream framing: outer two-byte big-endian length prefix around every Noise
  handshake message, pairing control message and complete Rust encrypted frame
  (the Rust frame itself carries its own two-byte length prefix, exactly as on
  iOS and Windows).
- Noise XX with empty handshake payloads, HKDF-BLAKE2s eight-digit SAS,
  encrypted mutual `CONFIRM_PAIR` / `REJECT_PAIR`, then `ecosys/1` envelopes:
  `file.offer`/`file.start`, `file.accept`, `file.reject`, `file.cancel`,
  `file.chunk`, `file.ack`, `file.finish`, `file.complete`, `file.error`.
- File limits from the shared core: 100 MiB per file, 32 KiB chunks, at most
  3200 chunks, valid file names only (no path separators, no leading dot, not
  `.`/`..`, control characters rejected).

Android uses RFCOMM only and has no LAN path; macOS therefore interoperates
with iOS and Windows over LAN, not Android.

## Security behaviour

- **Visible SAS and mutual confirmation:** every connection shows the
  eight-digit SAS in a modal sheet. The local user must confirm it; the app
  sends the encrypted `CONFIRM_PAIR` only then and authorizes the session only
  after the peer's encrypted confirmation arrives. The code is shown even for a
  previously pinned Noise key, and the app never skips the confirmation.
- **No silent receive:** an incoming `file.offer` opens an accept/decline
  sheet. The quarantine file and the Rust receiver are created only after
  “Accept”.
- **Checksums and integrity:** each chunk is validated by the Rust
  `FileTransferReceiver` before it is written to quarantine. `file.finish`
  must carry the offered SHA-256; the complete quarantined file is re-hashed on
  disk with SHA-256, its size and digest are compared with the offer, and only
  then is the file moved into the receive folder under a non-colliding name.
  Failures (hash mismatch, wrong chunk, size mismatch, disk error, timeout)
  delete the partial file and are shown in the UI and sent to the peer as
  `file.error` where possible.
- **Safe file names:** protocol validation plus a lexical containment check
  (`FileSafety`) guarantee that a received file is always a direct child of the
  chosen receive folder and never overwrites an existing file.
- **Encrypted transport:** Noise XX (`Noise_XX_25519_ChaChaPoly_BLAKE2s`), the
  `ecosys/1` prologue and all frames are handled by the Rust core. Malformed
  frames, failed authentication, replay or sender-binding violations or schema
  errors close the connection and discard partial transfers. There is no
  plaintext fallback.
- **Key storage:** the Noise identity and pinned remote static keys are stored
  in the macOS Keychain under `com.tomologaming.ecosys.macos.noise.identity.v1`
  and `com.tomologaming.ecosys.macos.noise.trust.v1`
  (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`). Private keys are copied to
  a temporary buffer only for the synchronous Rust handshake call and zeroed
  afterwards. A missing identity with existing pins fails closed instead of
  silently generating a new identity.
- **Rate limiting:** five pairing attempts per peer per ten minutes are allowed
  (transport identifier only, not an identity).

## Build

Requirements: macOS 14+, Xcode 15+ / Swift 5.9, Rust stable with
`aarch64-apple-darwin` and `x86_64-apple-darwin`.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
macos/scripts/build-app.sh              # host architecture
macos/scripts/build-app.sh --universal  # universal binary
open macos/dist/Ecosys.app
```

The script builds the Rust core into `macos/NativeCore/lib/libecosys_core.a`,
builds the Swift package and assembles `macos/dist/Ecosys.app` with
`Info.plist` and `AppIcon.icns` (from `icon/ecosys-appicon-1024.png`). It
ad-hoc signs the bundle for local testing only; it is not Developer ID signed
or notarized. No Xcode project is required.

Manual test/build:

```bash
export CARGO_TARGET_DIR="$PWD/target"
cargo build --manifest-path core/Cargo.toml --release --target aarch64-apple-darwin
mkdir -p macos/NativeCore/lib
cp target/aarch64-apple-darwin/release/libecosys_core.a macos/NativeCore/lib/libecosys_core.a

swift test --package-path macos --disable-sandbox -Xlinker -L"$PWD/macos/NativeCore/lib"
swift build --package-path macos -c release -Xlinker -L"$PWD/macos/NativeCore/lib"
```

CI: `.github/workflows/build-macos.yml` runs on `macos-latest` for changes in
`macos/`, `core/`, `icon/` and the workflow itself, builds a universal Rust
static library, runs `swift test`, builds and verifies the app bundle and
uploads an `Ecosys-macOS.zip` artifact. Existing workflows are unchanged.

## Verification status

- **Verified here:** static review of the Swift sources against the existing
  iOS/Windows LAN framing and file protocol; YAML/JSON/plist syntax checks;
  `core` unit tests remain the authoritative tests for the Rust core.
- **Not verified here:** Swift compilation, `swift test`, `xcodebuild`/app
  bundle build, Keychain access under a signed app, real TCP transfers, macOS
  local network permission prompt, firewall behaviour and cross-device
  interoperability with iOS and Windows. These require macOS and real devices.
- **Known limits:** discovery is limited to the local IPv4 `/24`; both devices
  must be reachable (no guest Wi-Fi client isolation, no VPN); receiving and
  sending require the app to stay open; files up to 100 MiB; no resume; the
  receive folder is stored as a plain path (no sandbox security-scoped
  bookmark, the app is built without App Sandbox); the bundle is unsigned for
  distribution.
- **Manual test plan:**
  1. Run `Build macOS Client` and install the artifact, or run
     `macos/scripts/build-app.sh` locally.
  2. Start Ecosys on a Mac and on an iPhone or Windows PC in the same Wi-Fi.
     Confirm both list each other; allow local network/firewall prompts.
  3. Send a file from iOS/Windows to the Mac. Confirm the SAS sheet shows the
     same code on both devices, confirm on both, check the accept sheet, then
     verify progress, saved file and matching SHA-256 (`shasum -a 256`).
  4. Send a file from the Mac (picker and drag and drop) to iOS/Windows; check
     SAS confirmation, progress, saved file and SHA-256 on the other device.
  5. Negative tests: reject the SAS on one side (both sides close), decline the
     offer, cancel during transfer, disconnect the network mid-transfer; no
     partial file may remain in the receive folder or quarantine.
  6. Test a file larger than 100 MiB and a dotfile: both must be refused with a
     clear message.
