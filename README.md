# Ecosys

A direct connection between Windows, Android, iOS/iPadOS — and later macOS. Devices find each
other over Bluetooth and talk to each other; no cloud, no account, no relay server.

Current status: Windows, Android and iOS can discover and establish Bluetooth transport
connections, but all three native clients now fail closed on legacy application traffic. Plaintext
Hello, clipboard and other application messages are not sent or accepted. The shared Rust Noise XX
core exists, but is not integrated into any shipping client; no app-level transfer is available
until the secure handshake, protected identity storage, peer-key pinning, encrypted framing and
authenticated receive validation are wired end to end. Historical device approvals are local-only,
not cryptographic trust. The iOS Share Extension still imports text and images locally, with sending
disabled. The Web Bluetooth bridge can discover/connect and stage files locally, but its legacy
file transfer and message parsing are also disabled.

| Part | Path | State |
|------|------|-------|
| Windows client (.NET 8, WinForms) | [windows/](windows) | Bluetooth discovery/connection; app-data path fail-closed pending Noise integration |
| Android app (Kotlin, RFCOMM) | [android/](android) | Bluetooth discovery/connection; app-data path fail-closed pending Noise integration |
| iOS app (SwiftUI, BLE) | [ios/](ios) | BLE discovery/connection; legacy app messages fail-closed; Share Extension sending disabled |
| Web bridge (static, Web Bluetooth) | [website/](website) | BLE discovery/connection and local staging; file transfer fail-closed |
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
# Android (needs JDK 17 and the Android SDK 35)
cd android && gradle assembleDebug
cd android && gradle testDebugUnitTest
```

The iOS app is built by the `Build iOS` workflow on a macOS runner, which also runs its unit tests
on a simulator; local builds and tests need Xcode 15+.

```bash
xcodebuild test -project ios/Ecosys.xcodeproj -scheme EcosysTests \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Documentation

- [docs/architecture.md](docs/architecture.md) — layers and the first milestone
- [docs/adr/ADR-001-secure-core-noise-xx.md](docs/adr/ADR-001-secure-core-noise-xx.md) — shared Rust Noise XX core
- [docs/adr/ADR-002-fail-closed-legacy-transports.md](docs/adr/ADR-002-fail-closed-legacy-transports.md) — fail-closed migration and compatibility impact
- [docs/security-m2-fail-closed.md](docs/security-m2-fail-closed.md) — practical platform security status
- [docs/bluetooth-mvp.md](docs/bluetooth-mvp.md) — current Bluetooth transport-only limits
- [docs/bluetooth-mvp.md](docs/bluetooth-mvp.md) — what runs on which platform and how to test it
- [docs/windows-installer.md](docs/windows-installer.md) — installer layout, checksums, uninstall
- [docs/roadmap.md](docs/roadmap.md) — phase status
- [protocol/messages.md](protocol/messages.md) — envelope, messages, BLE framing

Current release action:
[![Safe Windows Release](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml/badge.svg?branch=main)](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml)


### iOS Share Extension

The iOS Share Extension presents a standalone, animated share surface for content selected in the system share sheet. It processes supported text and images inside its own extension sandbox and does not require an App Group entitlement. The panic action cancels the current share and removes temporary imported data. Device transmission remains disabled until authenticated encryption and pairing are implemented.
