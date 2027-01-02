<p align="center">
  <img src="icon/ecosys.png" alt="Ecosys app icon" width="128" />
</p>

<h1 align="center">Ecosys</h1>

<p align="center">
  <strong>Your devices. Directly connected.</strong><br />
  Encrypted messages, files, clipboard text and pairing between Windows, Android and iOS — directly over Bluetooth or your local network, without a cloud, an account or a relay server.
</p>

<p align="center">
  <a href="https://tomologaming.github.io/ecosys/"><img alt="Website" src="https://img.shields.io/badge/website-tomologaming.github.io%2Fecosys-2f8f5a" /></a>
  <a href="https://ecosys.devs.surf/"><img alt="Documentation" src="https://img.shields.io/badge/docs-ecosys.devs.surf-0b4d33" /></a>
  <a href="LICENSE"><img alt="License: Ecosys Community License 1.0 (source-available)" src="https://img.shields.io/badge/license-Ecosys%20Community%201.0-b6ff7a" /></a>
  <a href="https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml"><img alt="Safe Windows Release" src="https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml/badge.svg?branch=main" /></a>
</p>

---

Ecosys is a source-available, serverless device-to-device ecosystem for **Windows**, **Android**, **iOS/iPadOS**, **macOS** and the **browser**. It is licensed under the [Ecosys Community License 1.0](LICENSE). Devices find each other over Bluetooth or the local network, authenticate each other with **Noise XX** and an eight-digit **SAS** security code, and then exchange end-to-end encrypted data over a direct connection.

There is no sign-up, no cloud sync, no telemetry and no relay. The shared cryptographic core is written in Rust and used by every native client. Ecosys fails closed: a Bluetooth connection, a Wi-Fi link or a successful build is never treated as authentication, and there is **no plaintext fallback**.

> **Project status:** Ecosys is under active development and has no stable release yet. The features below are implemented in source and pass the automated build and test pipelines where tooling is available. Physical-device pairing and cross-platform interoperability tests, some iOS and Android builds, real NFC hardware tests and an independent cryptographic review are still open. See [Project status and limits](#project-status-and-limits) for the honest state of each feature.

## Contents

- [Features](#features)
- [Preview](#preview)
- [How it works](#how-it-works)
- [Installation and downloads](#installation-and-downloads)
- [Project status and limits](#project-status-and-limits)
- [Security](#security)
- [Documentation](#documentation)
- [Repository layout](#repository-layout)
- [Development](#development)
- [Contributing](#contributing)
- [License](#license)

## Features

| | Feature | What it does |
|---|---|---|
| 🔐 | **Encrypted messaging** | Send text messages over an authenticated Noise XX session. Validated delivery receipts update the sender's session-scoped ledger. Available on Windows, Android and iOS. |
| 📁 | **End-to-end encrypted file transfer** | Send files with explicit recipient consent, private quarantine and SHA-256 verification before a file is published. Works over Bluetooth RFCOMM, BLE GATT and a local Wi-Fi/LAN fast path depending on the platform pair. |
| 🤝 | **Noise XX pairing with SAS** | Both devices run `Noise_XX_25519_ChaChaPoly_BLAKE2s`, derive the same eight-digit SAS from the handshake hash and require local confirmation on both sides. Known peers are pinned by their Noise static key. |
| 📋 | **Clipboard sync (text only)** | Copy text on one device and paste it on another with explicit per-peer consent, echo suppression and foreground-only polling. Text and hashes are kept in memory only. |
| 📡 | **NFC pairing and send trigger** | Tap an Android phone against another Android phone, an iPhone or a Windows PC with a PC/SC reader to confirm the SAS or to trigger a file transfer. NFC never carries file bytes. |
| 🔍 | **Device discovery over Bluetooth and network** | Ecosys searches Bluetooth (RFCOMM/BLE) and the local network separately. The network path uses a LocalSend-inspired HTTP-style probe on TCP port 53318 and then runs the same Noise XX session over the TCP stream. |
| 🌐 | **Send files from the browser** | The `/web` page selects files locally, connects to a Windows or iOS device with Web Bluetooth, runs Noise XX with an SAS comparison and sends encrypted files in 32 KiB chunks. The browser is sender-only. |
| 🖥️ | **Native clients for every platform** | Windows (.NET 8 / WinForms), Android (Kotlin) and iOS/iPadOS (SwiftUI) with a shared Rust core, platform-protected identities and a consistent dark emerald design. |
| 🍎 | **Native macOS file client** | SwiftUI app under [`macos/`](macos) for sending and receiving files over the local network: device sidebar, drag and drop, SAS confirmation on both sides, quarantine and SHA-256 verification, German and English UI (source implemented; macOS CI build and device validation pending). |

### Platform support at a glance

| Platform | Discovery and transport | Identity storage | Encrypted text | File transfer | Clipboard (text) | NFC |
|---|---|---|---|---|---|---|
| **Windows** | RFCOMM, BLE GATT, WLAN/LAN TCP port 53318 | Windows DPAPI CurrentUser | Yes | RFCOMM, fragmented BLE, LAN | Yes (source, device validation pending) | Reader only (PC/SC) |
| **Android** | Classic Bluetooth RFCOMM, WLAN/LAN TCP port 53318 | Android Keystore AES-256-GCM | Yes | RFCOMM, LAN | Yes (source, device validation pending) | Reader + card emulation (HCE) |
| **iOS / iPadOS** | CoreBluetooth BLE, WLAN/LAN TCP port 53318 | Device-only Apple Keychain | Yes | BLE (iPhone↔iPhone, iOS↔Windows), LAN | Yes (source, device validation pending) | Reader only (Core NFC) |
| **macOS** | WLAN/LAN TCP port 53318 | macOS Keychain (this Mac only) | No | LAN (source implemented; CI build and device validation pending) | No | No |
| **Browser (`/web`)** | Web Bluetooth (Chromium, HTTPS) | Memory only, not persisted | No | Sender-only to Windows or iOS | No | No |

Feature status details, protocol notes and remaining device-validation gates are documented in [docs/](docs) and on the [documentation site](https://ecosys.devs.surf/).

## Preview

> **These are UI mockups, not screenshots.** The native Windows, Android and iOS apps cannot be built or started in this Linux workspace, so the images below were drawn from the current source code (layout, colors, labels and default idle states). Real builds can differ in font rendering, spacing, platform chrome and content. Real device screenshots are welcome — see [Contributing](#contributing).

![Windows client dashboard (UI mockup drawn from source)](docs/assets/windows-dashboard.png)

*Windows client dashboard: sidebar navigation, hero card, connection metrics and the idle connection card.*

<p align="center">
  <img src="docs/assets/ios-home.png" alt="iOS app home screen (UI mockup drawn from source)" width="300" />
  &nbsp;&nbsp;&nbsp;&nbsp;
  <img src="docs/assets/android-home.png" alt="Android app home screen (UI mockup drawn from source)" width="300" />
</p>

<p align="center"><em>iOS/iPadOS home (left) and Android home (right): hero, local identity, device search over Bluetooth and network, file sending and clipboard sharing.</em></p>

## How it works

1. **Find each other.** Open Ecosys on both devices. Search over Bluetooth and/or the local network. Ecosys keeps the two scan paths separate, so you always know which route you picked.
2. **Authenticate.** On connection, the devices run the Noise XX handshake through the shared Rust core. Both screens show the same eight-digit SAS code. Compare it, confirm it on both devices and optionally authenticate with NFC on Android.
3. **Exchange data.** Text messages, delivery receipts, files and clipboard text travel only through the authenticated Noise session as bounded `ecosys/1` envelopes. Sender IDs are bound to the authenticated remote Noise key, replay protection is per session, and malformed frames close the session.
4. **Verify before saving.** Incoming files are accepted only with explicit consent, written to private quarantine, checked against the offered byte count and SHA-256, and published under a safe local name. Partial files are deleted on rejection, error or disconnect.

The transport is intentionally replaceable: RFCOMM, BLE GATT, WLAN/LAN TCP and Web Bluetooth all carry the same encrypted protocol. Several native-to-native pairs have no common transport, so check the platform matrix above and the [documentation](https://ecosys.devs.surf/) for supported combinations.

## Installation and downloads

Ecosys is distributed through GitHub Releases, CI artifacts and source builds. There are no App Store or Play Store releases yet.

### Windows

Download from [GitHub Releases](https://github.com/Tomologaming/ecosys/releases):

- **`Ecosys-Setup.exe`** — small online installer. It downloads the latest Safe build, verifies its SHA-256 checksum and extracts it.
- **`Ecosys-Offline-Setup.exe`** — self-contained offline installer with the exact release payload.
- **`Ecosys-windows-safe.zip`** and **`Ecosys-windows-safe.zip.sha256`** — portable application archive and checksum.

The installer installs per user into `%LOCALAPPDATA%\Programs\Ecosys`, needs no administrator rights, and uninstalls cleanly. It is not code-signed yet, so Windows SmartScreen can warn on first launch. You can also download the ZIP artifact from the [Build Windows Client](https://github.com/Tomologaming/ecosys/actions/workflows/build-windows.yml) workflow.

Development builds require Windows, .NET SDK 8.0.425 and Rust stable with the `x86_64-pc-windows-msvc` target. See [CONTRIBUTING.md](CONTRIBUTING.md#windows) for build and installer commands.

### Android

There is no Play Store release yet. Build a debug APK with the [Build Android APK](https://github.com/Tomologaming/ecosys/actions/workflows/build-android.yml) workflow (manual run produces an `Ecosys-debug.apk` artifact) or build locally:

```bash
# Requirements: JDK 17, Android SDK 35, NDK 27.2.12479018, Rust stable, cargo-ndk
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo install cargo-ndk --locked
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.2.12479018"

cd core
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 \
  -o ../android/app/src/main/jniLibs \
  build --release
cd ..

cd android
gradle assembleDebug
gradle testDebugUnitTest
```

The APK is written to `android/app/build/outputs/apk/debug/app-debug.apk`. Android needs Bluetooth permissions and, for the network path, both devices on the same Wi-Fi. NFC is optional and only required for NFC pairing or sending.

### iOS and iPadOS

There is no App Store release. The [Build iOS](https://github.com/Tomologaming/ecosys/actions/workflows/build-ios.yml) workflow tests the Rust core and Swift code, then uploads an unsigned `Ecosys-sideloadly.ipa` artifact that can be installed with Sideloadly on a device signed for your Apple account. Local builds need macOS, Xcode 15 or newer and Rust stable with the Apple targets `aarch64-apple-ios`, `aarch64-apple-ios-sim` and `x86_64-apple-ios`:

```bash
xcodebuild test -project ios/Ecosys.xcodeproj -scheme EcosysTests \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

The iOS app includes a Share Extension for file handoff and a Live Activity/widget for transfer progress. iOS cannot emulate an NFC card; NFC on iPhone is reader-only and needs an Android phone in NFC mode.

### macOS

The native macOS file client lives in [`macos/`](macos) (SwiftUI, Swift Package and the shared Rust core). It interoperates with iOS and Windows over the local network (TCP port 53318). Local builds need macOS 14 or newer, Xcode 15 or newer and Rust stable with `aarch64-apple-darwin` and `x86_64-apple-darwin`:

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
macos/scripts/build-app.sh --universal
open macos/dist/Ecosys.app
```

The [Build macOS Client](https://github.com/Tomologaming/ecosys/actions/workflows/build-macos.yml) workflow runs the Swift tests and uploads an unsigned `Ecosys-macOS.zip` app bundle. See [docs/macos-app.md](docs/macos-app.md) for details.

### Browser (`/web`)

Open the hosted web app at [tomologaming.github.io/ecosys/web](https://tomologaming.github.io/ecosys/web/) (or run the static site from `website/`). Web Bluetooth requires a secure context (HTTPS or localhost) and a Chromium-based browser. Safari and Firefox do not offer Web Bluetooth. The page never uploads files to a server.

### Website and documentation

- Website: [https://tomologaming.github.io/ecosys/](https://tomologaming.github.io/ecosys/)
- Documentation: [https://ecosys.devs.surf/](https://ecosys.devs.surf/)

## Project status and limits

Ecosys is an early-stage security-focused project. The following summary is intentionally conservative:

| Area | Status | Remaining work |
|---|---|---|
| Shared Rust core | Noise XX, SAS, pairing gate, encrypted sessions, bounded framing, `ecosys/1` validation, sender binding, replay protection, file and clipboard codecs; unit tests and seeded fuzz targets in CI | Independent cryptographic review, extended fuzzing campaigns |
| Windows client | Live RFCOMM and fragmented BLE GATT Noise XX/SAS pairing, text, receipts, file transfer, LAN path, text clipboard and NFC reader implemented; build and self-test pass in CI | Physical-device pairing, file, clipboard and NFC tests on Windows hardware |
| Android client | Live RFCOMM Noise XX/SAS pairing, text, receipts, file transfer, LAN path, text clipboard and NFC reader/HCE implemented; JVM unit tests in CI | Physical-device pairing, file, clipboard and NFC tests; cross-platform interoperability |
| iOS/iPadOS client | Live BLE Noise XX/SAS pairing, text, receipts, Share-Sheet and in-app file transfer, LAN path, text clipboard and NFC reader implemented; Swift unit tests in CI | Physical-device validation of pairing, files, clipboard and NFC; Xcode signing with NFC entitlement |
| macOS client | Native SwiftUI file sender/receiver over the LAN protocol (`ecosys-lan`, Noise XX, SAS on both sides, Keychain identity, quarantine and SHA-256); Swift unit tests and the `Build macOS Client` workflow added | macOS CI build/tests, Mac ↔ iOS/Windows physical transfers, local network/firewall prompts |
| Browser `/web` | Web Bluetooth discovery, Noise XX, SAS, encrypted acknowledged file sending to Windows/iOS peers; Node and simulated browser tests pass | Physical browser ↔ Windows/iOS pairing and transfer tests; security review of the browser bundle |
| Cross-platform pairs | Windows↔Android file transfer over RFCOMM; Windows↔iOS and iOS↔iOS over BLE and LAN; browser→Windows/iOS over BLE | Android↔iOS has no common transport; reconnect/resume, chunk ACK for legacy Windows/Android flow and real BLE MTU testing |

**Ecosys is not a formal security certification.** Passing builds, unit tests and fuzzing smoke campaigns do not replace an independent audit, a production security certification or physical-device validation. Local "known devices" approvals and clipboard allowlists are UI/consent state, not cryptographic proof of trust.

## Security

Ecosys takes a fail-closed approach:

- **Noise XX everywhere.** Sessions use `Noise_XX_25519_ChaChaPoly_BLAKE2s` with the `ecosys/1` prologue. The Rust core owns handshake, SAS derivation, encrypted frames, bounded decoding, envelope validation and replay protection. Native clients do not reimplement the protocol.
- **SAS and pinned keys.** A new peer requires both sides to compare and confirm the same eight-digit SAS and complete encrypted mutual `CONFIRM_PAIR`. Known peers are pinned by their Noise static public key. A Bluetooth name, address or service UUID is never identity.
- **Protected local keys.** Android wraps the Noise private key with an Android Keystore AES-256-GCM key; iOS stores device-only Keychain records (Secure Enclave non-exportability is not claimed); Windows protects identity and pins with DPAPI CurrentUser. The browser has no protected key store: its identity is memory-only, so every browser connection is a new peer and always needs SAS confirmation.
- **Consent and quarantine.** Files need explicit recipient approval and SHA-256 verification before publication. Clipboard sharing needs explicit per-peer consent, supports `text/plain` only, and never stores or logs clipboard text or hashes. NFC is a proximity proof and trigger with MAC-checked, replay-protected tokens; it never carries file bytes.
- **No plaintext fallback.** Handshake, authentication, framing or validation failures close the session. Malformed input never falls back to plaintext.

**Reporting a vulnerability:** please report security issues privately through [GitHub Security Advisories](https://github.com/Tomologaming/ecosys/security/advisories/new). Do not open a public issue. See [SECURITY.md](SECURITY.md) for supported versions, scope, response targets and the coordinated disclosure process. Technical details and limits are in [docs/security-m2-fail-closed.md](docs/security-m2-fail-closed.md), [docs/secure-session-engine-m2.md](docs/secure-session-engine-m2.md), [docs/nfc-pairing.md](docs/nfc-pairing.md), [docs/clipboard-sync.md](docs/clipboard-sync.md) and [docs/web-browser-transfer.md](docs/web-browser-transfer.md).

## Documentation

- [Documentation website (EN/DE)](https://ecosys.devs.surf/)
- [Product website](https://tomologaming.github.io/ecosys/)
- [Architecture](docs/architecture.md) and [ADR-001: Noise XX core](docs/adr/ADR-001-secure-core-noise-xx.md) / [ADR-002: fail-closed transports](docs/adr/ADR-002-fail-closed-legacy-transports.md)
- [Security status (M2)](docs/security-m2-fail-closed.md) and [secure session engine](docs/secure-session-engine-m2.md)
- [Windows client core](docs/windows-noise-core.md) and [Windows installer](docs/windows-installer.md)
- [Android Noise/JNI](docs/android-noise-jni.md), [iOS Noise core](docs/ios-noise-core.md) and [iOS Share-Sheet file transfer](docs/ios-share-sheet-file-transfer.md)
- [LAN/WLAN fast path](docs/lan-transfer.md), [macOS app](docs/macos-app.md), [Bluetooth MVP limits](docs/bluetooth-mvp.md), [NFC pairing](docs/nfc-pairing.md), [Clipboard sync](docs/clipboard-sync.md), [Web browser transfer](docs/web-browser-transfer.md)
- [Protocol specification](protocol/README.md), [messages](protocol/messages.md) and [versioning](protocol/versioning.md)
- [Roadmap](docs/roadmap.md), [fuzzing](docs/fuzzing.md) and [CHANGELOG](CHANGELOG.md)

## Repository layout

| Part | Path | Technology |
|---|---|---|
| Shared Rust security core | [`core/`](core) | Rust, Noise XX, JNI/C ABI/FFI, fuzz targets |
| Windows client | [`windows/`](windows) | .NET 8, WinForms, Rust C ABI, DPAPI |
| Android app | [`android/`](android) | Kotlin, Bluetooth RFCOMM, Rust JNI, Keystore |
| iOS/iPadOS app | [`ios/`](ios) | SwiftUI, CoreBluetooth, Share Extension, widgets, Rust C ABI, Keychain |
| macOS app | [`macos/`](macos) | SwiftUI, Swift Package, Network.framework LAN transport, Rust C ABI, Keychain |
| Static website and `/web` app | [`website/`](website) | HTML/CSS/JS, Web Bluetooth, local Noise bundle |
| Installer | [`installer/`](installer) | Inno Setup 7, PowerShell artwork generator |
| Protocol and docs | [`protocol/`](protocol), [`docs/`](docs), [`en/`](en), [`de/`](de) | Markdown/MDX, Mintlify docs |
| CI workflows | [`.github/workflows/`](.github/workflows) | GitHub Actions (Windows, Android, iOS, Rust, fuzzing, Pages, Safe release) |

## Development

Quick checks for the main parts:

```bash
# Shared Rust core
cargo test --manifest-path core/Cargo.toml --all-targets

# macOS app (macOS only; builds the Rust core, runs Swift tests, creates Ecosys.app)
macos/scripts/build-app.sh
swift test --package-path macos --disable-sandbox -Xlinker -L"$PWD/macos/NativeCore/lib"

# Website /web Noise module
cd website/web/tools
npm install
npm run build
npm test
```

Platform-specific build steps (Windows/.NET, Android/Gradle/NDK, iOS/Xcode) are documented in [CONTRIBUTING.md](CONTRIBUTING.md) and in the [documentation](https://ecosys.devs.surf/). CI runs short test campaigns on relevant pull requests, and weekly/manual fuzzing runs execute longer campaigns for the shared core.

## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) for branch and commit conventions, build commands, checks before opening a pull request and security expectations. Use the issue templates for bug reports and feature requests. All participants must follow the [Code of Conduct](CODE_OF_CONDUCT.md).

- 🐛 [Report a bug](https://github.com/Tomologaming/ecosys/issues/new?template=bug_report.yml)
- 💡 [Request a feature](https://github.com/Tomologaming/ecosys/issues/new?template=feature_request.yml)
- 🔒 [Report a security vulnerability privately](https://github.com/Tomologaming/ecosys/security/advisories/new)

## License

Ecosys is licensed under the [Ecosys Community License 1.0](LICENSE). This is a **source-available** license with conditions, not an OSI-approved open-source license. The shared Rust core declares `license-file = "../LICENSE"` in [`core/Cargo.toml`](core/Cargo.toml).

In short:

| User | Can use Ecosys? |
|---|---|
| Individual, private use | Yes, free of charge |
| Non-Profit Organization | Yes, free of charge |
| Small commercial entity | Yes, if it has **fewer than 10 employees** and **annual gross revenue of at most EUR 1,000,000** (with all affiliates) |
| Large commercial entity | Only with prior written permission from Momo |

- **Forks and modifications** are allowed for permitted users. Modified versions must stay under the same license and may not be relicensed.
- **Selling** Ecosys, a modified version or a product or service based substantially on it is not allowed.
- **Donations** are allowed only to cover documented, actual costs, without profit. Example: the USD 99 annual Apple Developer Program fee.
- **Permission requests** for larger commercial use go to the maintainer Momo by email at **tomolo.gaming@outlook.de** or through the [GitHub repository](https://github.com/Tomologaming/ecosys).

The two size thresholds are defined in Section 1.7 of [LICENSE](LICENSE). Change them there if the policy changes. Third-party components bundled with Ecosys (for example the MIT-licensed Noble libraries in `website/web`) remain under their own licenses.

By contributing, you agree that your contributions are licensed under the same terms.
