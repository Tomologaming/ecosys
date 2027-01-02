# Ecosys for macOS

Native macOS client for Ecosys, built with SwiftUI and the shared Rust
security core (`core/`). It receives and sends files over the local network
(TCP port 53318, same `ecosys/1` LAN protocol as the iOS and Windows clients)
with Noise XX pairing, a visible SAS code that must be confirmed on both sides,
quarantine-only receiving and SHA-256 verification before a file is saved.

Full documentation: [`docs/macos-app.md`](../docs/macos-app.md) and the
[Mintlify docs](https://ecosys.devs.surf) (`de/macos`, `en/macos`).

## Features

- **Receive:** the Mac is discoverable in the local network. Incoming offers
  show sender, file name and size and are never accepted silently. You choose a
  receive folder (default: Downloads) and see progress per file.
- **Send:** add files with the file picker (⌘O), drag and drop them into the
  window, pick a device in the sidebar and confirm the SAS code on both sides.
- **Security:** Noise XX (`Noise_XX_25519_ChaChaPoly_BLAKE2s`), eight-digit SAS
  confirmed on both sides for every connection (even for pinned peers), encrypted
  `ecosys/1` envelopes validated by Rust, private quarantine, byte-count and
  SHA-256 verification, safe non-colliding file names inside the receive folder.
- **macOS look:** SwiftUI `NavigationSplitView` with a sidebar for devices and
  files, menu bar commands with keyboard shortcuts, light and dark appearance,
  system colours, German and English UI (system language, overridable in
  Settings).

## Requirements

- macOS 14 (Sonoma) or newer
- Xcode 15 or newer / Swift 5.9 toolchain (`xcode-select --install` is enough
  for the Swift package)
- Rust stable with `aarch64-apple-darwin` and `x86_64-apple-darwin`
  (`rustup target add aarch64-apple-darwin x86_64-apple-darwin`)
- Both devices on the same Wi-Fi/LAN; allow local network access when macOS
  asks and allow incoming connections for `Ecosys` if the firewall asks

## Build and run

```bash
# From the repository root
macos/scripts/build-app.sh            # host architecture
macos/scripts/build-app.sh --universal # Intel + Apple Silicon

open macos/dist/Ecosys.app
```

The script builds the shared Rust core into `macos/NativeCore/lib/libecosys_core.a`,
runs `swift build` with the linker search path, and assembles
`macos/dist/Ecosys.app` with `Info.plist` and the app icon. The bundle is
ad-hoc signed for local test builds only (not Developer ID, not notarized).

Manual commands:

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
export CARGO_TARGET_DIR="$PWD/target"
cargo build --manifest-path core/Cargo.toml --release --target aarch64-apple-darwin # or x86_64-apple-darwin
mkdir -p macos/NativeCore/lib
cp target/aarch64-apple-darwin/release/libecosys_core.a macos/NativeCore/lib/libecosys_core.a

swift test --package-path macos --disable-sandbox -Xlinker -L"$PWD/macos/NativeCore/lib"
swift build --package-path macos -c release -Xlinker -L"$PWD/macos/NativeCore/lib"
```

CI workflow: [`.github/workflows/build-macos.yml`](../.github/workflows/build-macos.yml)
builds a universal Rust library, runs the Swift tests and uploads an
`Ecosys-macOS.zip` artifact.

## Using the app

1. Start Ecosys on the Mac and on the other Ecosys device (iOS or Windows in
   the same network). Both are listed automatically; press ⌘R to scan again.
2. **Receive:** an incoming offer opens a sheet. Accept or decline. Accepted
   files are written to private quarantine and moved to the receive folder only
   after SHA-256 and byte-count verification.
3. **Send:** drag files into the window or press ⌘O. Select the device in the
   sidebar and press “Send to …”. Compare the SAS code shown on both screens and
   confirm on both. Files are sent in 32 KiB chunks with per-chunk
   acknowledgement and a final `file.complete` confirmation.
4. Cancel an active transfer in the Files view or disconnect with ⌘.

## Security notes

- The Noise identity and pinned device keys live in the macOS Keychain
  (`com.tomologaming.ecosys.macos.noise.*`, this Mac only).
- A device discovery probe is unauthenticated metadata by design. It never
  authorizes a transfer.
- Every connection shows the SAS code and requires local confirmation plus the
  peer's encrypted confirmation before any file message is accepted.
- Partial files are deleted on rejection, error or disconnect. There is no
  resume in protocol v1.
- This is an implementation in source. It was written without access to macOS
  or Xcode in the authoring environment; run the CI workflow and test on real
  Macs and across devices before relying on it.

## License

Ecosys Community License 1.0 (see [`LICENSE`](../LICENSE)).
