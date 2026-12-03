# Ecosys

A direct connection between Windows, Android, iOS/iPadOS — and later macOS. Devices find each
other over Bluetooth and talk to each other; no cloud, no account, no relay server.

Current status: Windows, Android and iOS can discover and establish Bluetooth transport
connections, but all three native clients now fail closed on legacy application traffic. Plaintext
Hello, clipboard and other application messages are not sent or accepted. The shared Rust Noise XX core is now loaded by Android through a narrow JNI boundary. Android
creates and persists its static Noise identity using an Android Keystore AES-GCM wrapping key.
The Rust core now also exposes framed authenticated sessions and a bounded incremental stream
decoder that closes a session on malformed or unauthenticated input. iOS now has a Swift C-ABI
facade and stores its static Noise identity and remote-key pins in the device-only Apple Keychain.
The iOS CoreBluetooth central/peripheral callbacks now drive the three-message Noise XX handshake, SAS comparison and encrypted mutual pairing confirmation using the Rust core. Physical iPad validation and cross-platform Android/Windows interoperability are still pending; authenticated application framing and all app-level transfers remain disabled. Historical device approvals are local-only,
not cryptographic trust. The iOS Share Extension still imports text and images locally, with sending
disabled. The Web Bluetooth bridge can discover/connect and stage files locally, but its legacy
file transfer and message parsing are also disabled.

| Part | Path | State |
|------|------|-------|
| Windows client (.NET 8, WinForms) | [windows/](windows) | Rust Noise C ABI/.NET wrapper and DPAPI identity/trust store; live Bluetooth handshake and frame integration still disabled |
| Android app (Kotlin, RFCOMM) | [android/](android) | Rust JNI bridge and Keystore-backed Noise identity/trust; live RFCOMM handshake and app-data path still fail-closed |
| iOS app (SwiftUI, BLE) | [ios/](ios) | Rust Noise C-ABI/Swift facade, Keychain identity/trust pins, live BLE Noise XX/SAS pairing; authenticated app framing and Share Extension sending disabled |
| Web bridge (static, Web Bluetooth) | [website/](website) | BLE discovery/connection and local staging; file transfer fail-closed |
| Shared Rust security core | [core/](core) | Noise XX, pairing/trust gate, encrypted session API and bounded stream framing; platform transports not yet integrated |
| Protocol specification | [protocol/](protocol) | envelope, messages, framing, security |

## Build

```powershell
# Windows client
dotnet build windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release
dotnet run --project windows/Ecosys.SelfTest/Ecosys.SelfTest.csproj -c Release
dotnet publish windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release -r win-x64 --self-contained true -o dist/publish

# Installer (Inno Setup 7)
& "$env:LOCALAPPDATA\Programs\Inno Setup 7\ISCC.exe" /DOfflineMode /FEcosys-Offline-Setup installer/Ecosys.iss
& "$env:LOCALAPPDATA\Programs\Inno Setup 7\ISCC.exe" installer/Ecosys.iss
```

```bash
# Android (JDK 17, Android SDK 35, NDK 27.2 and Rust stable)
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo install cargo-ndk
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.2.12479018"
cargo test --manifest-path core/Cargo.toml

cd core
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 \
  -o ../android/app/src/main/jniLibs \
  build --release
cd ..

cd android && gradle assembleDebug
cd android && gradle testDebugUnitTest
```

The Windows client uses the shared Rust cdylib; build it before .NET so MSBuild can copy
ecosys_core.dll beside the application:

~~~powershell
cargo build --manifest-path core/Cargo.toml --release --target x86_64-pc-windows-msvc
dotnet build windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release
~~~

The iOS app is built by the Build iOS workflow on a macOS runner. The workflow tests the Rust
core, builds device and simulator static libraries, runs Swift unit tests, and packages an unsigned
IPA for Sideloadly. Local builds need Xcode 15+ and Rust stable with the Apple targets
`aarch64-apple-ios`, `aarch64-apple-ios-sim` and `x86_64-apple-ios`.

```bash
xcodebuild test -project ios/Ecosys.xcodeproj -scheme EcosysTests \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Documentation

- [docs/architecture.md](docs/architecture.md) — layers and the first milestone
- [docs/adr/ADR-001-secure-core-noise-xx.md](docs/adr/ADR-001-secure-core-noise-xx.md) — shared Rust Noise XX core
- [docs/adr/ADR-002-fail-closed-legacy-transports.md](docs/adr/ADR-002-fail-closed-legacy-transports.md) — fail-closed migration and compatibility impact
- [docs/security-m2-fail-closed.md](docs/security-m2-fail-closed.md) — practical platform security status
- [docs/secure-session-engine-m2.md](docs/secure-session-engine-m2.md) — Rust secure-session and bounded framing implementation
- [docs/android-noise-jni.md](docs/android-noise-jni.md) — Android Rust/JNI integration and remaining gates
- [docs/ios-noise-core.md](docs/ios-noise-core.md) — iOS Rust C ABI, Swift ownership and Keychain identity/trust storage
- [docs/bluetooth-mvp.md](docs/bluetooth-mvp.md) — current Bluetooth transport-only limits
- [docs/windows-installer.md](docs/windows-installer.md) — installer layout, checksums, uninstall
- [docs/roadmap.md](docs/roadmap.md) — phase status
- [protocol/messages.md](protocol/messages.md) — envelope, messages, BLE framing

Current release action:
[![Safe Windows Release](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml/badge.svg?branch=main)](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml)


### iOS Share Extension

The iOS Share Extension presents a standalone, animated share surface for content selected in the system share sheet. It processes supported text and images inside its own extension sandbox and does not require an App Group entitlement. The panic action cancels the current share and removes temporary imported data. Device transmission remains disabled until authenticated application framing is wired into both
platform receive/send loops and verified end to end.
