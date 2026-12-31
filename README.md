# Ecosys

A direct connection between Windows, Android, iOS/iPadOS — and later macOS. Devices find each
other over Bluetooth or local WLAN and talk to each other; no cloud, no account, no relay server.

Current status (29 December 2026): all native clients discover/connect over Bluetooth and have authenticated encrypted-frame read/write paths on their supported native transports (Android RFCOMM, Windows RFCOMM/BLE GATT, iOS BLE). The shared Rust core contains a bounded `ecosys/1` envelope validator; platform FFI validation, authenticated-peer sender binding and UI dispatch for validated hello/text/receipt/file messages are integrated. User-initiated encrypted text sending and automatic delivery receipts are integrated on Android, Windows and iOS. Windows (RFCOMM and fragmented BLE) and Android (RFCOMM) implement consent-gated file transfer between each other using the shared Rust file encoders and receiver state machine with the v1 `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow: chunks go only to private quarantine, are verified by exact byte count and SHA-256, and are published under a safe non-colliding local name (Windows `Downloads\Ecosys`, Android app-specific `Download/Ecosys`); partial files are deleted on rejection, error, failed verification or disconnect. Windows BLE splits every Noise message (handshake and encrypted frames) with the shared Rust framing (`core/src/ble_fragment.rs`) and scans nearby unpaired advertisers through an active BLE advertisement watcher. iOS implements Share-Sheet file transfer in source without an App Group (a compact foreground transfer view inside the Share Extension, in-app file picking with a local outbox, file import from the Share Sheet app row / „Öffnen in“ via `CFBundleDocumentTypes` and `.onOpenURL`, and explicit „Jetzt teilen“ button, device selection/SAS with a 15-minute skip rule only for pinned Noise keys, authenticated `file.offer`/`file.ack`/`file.finish`/`file.complete`/`file.cancel`/`file.error` protocol, Rust quarantine validation, the shared Rust BLE framing for every Noise message, Write Without Response flow control, Live Activity/widget and background state restoration). iOS and Windows share that BLE framing and the acknowledgement flow (`file.ack` from the Windows receiver, `file.finish` → `file.complete`; the iOS receiver accepts the legacy Windows `file.complete`), so iOS↔Windows BLE file transfer is implemented in source. The iOS changes are pending Xcode/CI compilation and physical-device validation; no real iPhone-to-iPhone or iOS-to-Windows BLE transfer has been tested. In addition, iOS (app and Share Extension) and Windows implement a LocalSend-inspired WLAN/LAN fast path in source: an HTTP-style discovery probe and Noise-XX-authenticated TCP transfer on port 53318 with the same SAS/pins, quarantine and SHA-256 flow (no LocalSend code, no multicast/Bonjour entitlement; see `docs/lan-transfer.md`). Physical LAN validation is pending. Android has no BLE or LAN transport yet, so Android↔iOS file transfer remains impossible. The shared Rust Noise XX core provides the handshake, bounded per-session message-ID replay protection,
pairing/trust logic, encrypted sessions, bounded frame decoder and BLE fragment framing. Android has a JNI binding,
Android Keystore-protected identity/pins, a live RFCOMM Noise XX/SAS pairing flow, authenticated frame I/O and consent-gated file transfer. iOS has a
Swift C-ABI binding, device-only Keychain identity/pins and a live CoreBluetooth Noise XX/SAS
pairing flow with authenticated BLE frame I/O, plus Rust FFI coverage for BLE fragmentation and file encoding/receiving. Windows has a C ABI, a .NET owner wrapper and DPAPI CurrentUser-protected
identity/pins, live RFCOMM Noise XX pairing and BLE GATT central/peripheral Noise XX pairing with SAS approval, authenticated encrypted-frame I/O, BLE fragmentation and consent-gated file transfer. All native platforms authenticate and validate received application frames through the shared Rust Noise session; validated hello, text, receipt and file events are routed to their native UIs. No plaintext fallback is enabled. Text clipboard sharing with explicit per-peer consent is implemented in source on all three native clients; images remain disabled. Physical-device
pairing and cross-platform interoperability remain outstanding. Fuzz coverage now includes seeded valid/invalid envelopes, authenticated-peer sender binding, replay protection, frame decoding and receipt-ledger eviction. Relevant pull requests run short CI campaigns; weekly and manual runs execute 10-minute campaigns per target. These tests are not a security certification, and independent cryptographic review remains outstanding. Historical device approvals remain local UI history, not cryptographic trust. The
Web Bluetooth bridge remains local-only.

| Part | Path | State |
|------|------|-------|
| Windows client (.NET 8, WinForms) | [windows/](windows) | Rust Noise C ABI/.NET wrapper, DPAPI identity/trust, live RFCOMM and BLE GATT Noise XX/SAS pairing and authenticated encrypted-frame read/write with Rust BLE fragmentation; validated hello/text/receipt receive routing and encrypted text sending with automatic delivery receipts integrated; consent-gated file send/receive over RFCOMM and fragmented BLE with quarantine and SHA-256 verification; WLAN/LAN fast path (TCP port 53318, HTTP-style discovery, Noise-authenticated file transfer); text clipboard sharing with explicit per-peer consent, echo suppression and foreground-only polling (source implemented; physical validation pending) |
| Android app (Kotlin, RFCOMM) | [android/](android) | Rust JNI/Keystore identity, live RFCOMM Noise XX/SAS and authenticated encrypted frame read/write; validated hello/text/receipt receive routing and encrypted text sending with automatic delivery receipts integrated; consent-gated file send/receive over RFCOMM with quarantine and SHA-256 verification; text clipboard sharing with explicit per-peer consent, echo suppression and foreground-only polling (source implemented; not compiled or tested here) |
| iOS app (SwiftUI, BLE) | [ios/](ios) | Rust Noise C-ABI/Swift facade, Keychain identity/trust pins, live BLE Noise XX/SAS pairing and authenticated encrypted-frame read/write; validated hello/text/receipt receive routing and encrypted text sending with automatic delivery receipts integrated; iPhone-to-iPhone and iOS-to-Windows BLE Share-Sheet file transfer (shared Rust BLE framing, Write Without Response flow control, L2CAP fast path with GATT fallback for iOS↔iOS, fresh-subscription Noise state reset), WLAN/LAN fast path (subnet discovery and TCP port 53318 with Noise-XX/SAS; main app listens, Share Extension scans and connects), Live Activity and extension-free file import from the Share Sheet app row / „Öffnen in“ into the main app implemented (source/unit tests; Xcode/CI and physical-device validation pending) |
| Web bridge (static, Web Bluetooth) | [website/](website) | BLE discovery/connection and local staging; file transfer fail-closed |
| Shared Rust security core | [core/](core) | Noise XX, pairing/trust gate, encrypted session API, bounded stream framing and BLE fragment framing; authenticated frame I/O, bounded `ecosys/1` validation, peer binding, native UI routing and secure text/receipt send path integrated on Android, Windows and iOS; file encoders and receiver state machine integrated on Android, Windows and iOS; clipboard validators, encoders and peer-ID derivation implemented in Rust and FFI/JNI, text clipboard sharing integrated on all three clients (source; device validation pending) |
| Protocol specification | [protocol/](protocol) | envelope, messages, framing, security |

## Projekt-Checkliste

- [x] Gemeinsamer Rust-Noise-XX-Core, Secure Sessions und begrenztes Frame-Protokoll ([PR #96](https://github.com/Tomologaming/ecosys/pull/96))
- [x] Android-JNI-Anbindung und geschützte Geräteidentität im Android Keystore ([PR #95](https://github.com/Tomologaming/ecosys/pull/95))
- [x] iOS-Rust-Anbindung und Keychain-Identität ([PR #97](https://github.com/Tomologaming/ecosys/pull/97))
- [x] iOS-BLE-Handshake mit SAS-Bestätigung ([PR #98](https://github.com/Tomologaming/ecosys/pull/98))
- [x] Windows-Rust/.NET-Anbindung und DPAPI-Identität ([PR #99](https://github.com/Tomologaming/ecosys/pull/99))
- [x] Android-RFCOMM-Handshake, SAS-Freigabe und verschlüsselte gegenseitige Bestätigung ([PR #100](https://github.com/Tomologaming/ecosys/pull/100))
- [x] Windows-Noise-Handshake über RFCOMM und BLE GATT mit SAS-Bestätigung ([PR #101](https://github.com/Tomologaming/ecosys/pull/101))
- [x] Android-RFCOMM: authentifizierte Rust-Frame-Ein-/Ausgabe mit separatem Frame-Readiness-Gate (PR #102)
- [x] Windows-RFCOMM/BLE GATT und iOS-BLE: authentifizierte Frame-Ein-/Ausgabe (PR #103)
- [x] Gemeinsamer Rust-Validator für begrenzte `ecosys/1`-Nachrichten (Hello, Ping/Pong, Text, Zustellbestätigung)
- [x] Plattform-FFI, Bindung der Sender-ID an den authentifizierten Peer und Routing validierter Hello-/Text-/Receipt-Nachrichten in die Android-, Windows- und iOS-Oberflächen
- [ ] Physische Cross-Platform-Pairing- und Interoperabilitätstests
- [x] Sichere Textnachrichten mit automatischen Zustellbestätigungen über Noise-Frames
- [x] Zwischenablage mit expliziter Peer-Freigabe (nur Text, nur über authentifizierte Noise-Sitzungen, Freigabe je gekoppeltem Peer, Echo-Schutz; Quellcode auf Windows, Android und iOS umgesetzt; Gerätevalidierung ausstehend)
- [x] iOS-zu-iOS-Dateiübertragung über das Share Sheet (Filesheet-Ansicht ohne App Group, Dateiauswahl in der App, Dateiübernahme über „Teilen“ → „Ecosys“/„Öffnen in“ ohne Extension, 15-Minuten-Regel nur für gespeicherte Schlüssel, Quarantäne, Noise-XX/SAS, BLE-Fragmentierung, Live Activity; Quellcode und Unit-Tests, Xcode/CI- und physische Gerätevalidierung ausstehend)
- [x] Sichere Dateiübertragung unter Windows (RFCOMM und BLE) und Android (RFCOMM) mit Zustimmung, Quarantäne und SHA-256-Prüfung
- [x] WLAN/LAN-Schnellweg (LocalSend-inspiriert, ohne LocalSend-Code): HTTP-artige Gerätesuche im lokalen Subnetz und Noise-authentifizierte TCP-Übertragung auf Port 53318, für iOS (App und Share Extension) und Windows im Quellcode umgesetzt; physische Gerätevalidierung ausstehend
- [ ] Physische Gerätevalidierung der iOS↔Windows-BLE-Dateiübertragung (gemeinsame Rust-BLE-Fragmentierung und Bestätigungsablauf sind im Quellcode umgesetzt)
- [ ] Wiederaufnahme, explizite Abbruch-Nachricht und Chunk-ACK für die Windows/Android-Dateiübertragung
- [ ] Physische iOS-Interoperabilität (Xcode/CI- und Gerätevalidierung)
- [x] Seeded Fuzzing für Nachrichtenparser, Peer-Bindung, Replay-Schutz, Frame-Decoder und Receipt-Ledger mit PR-Smoke-Tests und wöchentlichen 10-Minuten-Kampagnen
- [ ] Multi-Stunden-/Multi-Tage-Fuzzing und unabhängige kryptografische Prüfung

### Design

- [ ] Einheitliches plattformübergreifendes Designsystem
- [x] iOS-Designupdate passend zum Windows-Client und zur Android-App: gemeinsame Design-Tokens in `ios/Ecosys/EcosysTheme.swift` (dunkles Grün/Mint, Glas-Karten, Mint-Primär- und Teal-Send-Buttons, semantische Warn-/Fehlerfarben, heller und dunkler Modus), Typografie mit Dynamic Type (`EcosysFont`), gemeinsame Komponenten (Abschnitts-Labels, Banner, Icon-Kacheln, Button-Stile), Übergänge und Animationen mit Rücksicht auf „Bewegung reduzieren“, VoiceOver-Labels und Mindest-Touchziele für App, Share Extension und Live Activity (Quellcode umgesetzt; Xcode-/CI-Build und Sichtprüfung ausstehend)
- [ ] Pairing-, Sicherheits- und Verbindungszustände visuell ausarbeiten
- [ ] Accessibility, Ladezustände und Fehlermeldungen prüfen

## Build

```powershell
# Windows client (build the native Rust DLL first)
cargo build --manifest-path core/Cargo.toml --release --target x86_64-pc-windows-msvc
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
- [docs/ios-share-sheet-file-transfer.md](docs/ios-share-sheet-file-transfer.md) — iOS Share-Sheet file handoff, protocol, security, background/Live Activity limits and tests
- [docs/lan-transfer.md](docs/lan-transfer.md) — LocalSend-inspired WLAN/LAN fast path: license, discovery, Noise framing, iOS/Windows integration, limits and test plan
- [docs/clipboard-sync.md](docs/clipboard-sync.md) — encrypted text clipboard sync: wire rules, per-peer consent, privacy, platform limits and test status
- [docs/windows-noise-core.md](docs/windows-noise-core.md) — Windows Rust C ABI, .NET ownership and DPAPI identity/trust storage
- [docs/bluetooth-mvp.md](docs/bluetooth-mvp.md) — current Bluetooth transport-only limits
- [docs/windows-installer.md](docs/windows-installer.md) — installer layout, checksums, uninstall
- [docs/roadmap.md](docs/roadmap.md) — phase status
- [docs/fuzzing.md](docs/fuzzing.md) — seeded Rust core fuzz targets, CI smoke tests and extended campaigns
- [protocol/messages.md](protocol/messages.md) — envelope, messages, BLE framing

Current release action:
[![Safe Windows Release](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml/badge.svg?branch=main)](https://github.com/Tomologaming/ecosys/actions/workflows/release-safe.yml)


### iOS Share Extension

The iOS Share Extension now contains a compact foreground transfer view (no App Group): it copies selected files, images, movies and text into its own temporary session directory with a validated manifest and SHA-256 hashes, scans for Ecosys iPhones, lets the user pick a device, runs Noise XX, shows the security code only for an unknown or not-recently-verified device (pinned Noise keys skip SAS only within 15 minutes after the last successful authorization), waits for the big „Jetzt teilen“ button and transfers with progress and a warning not to close the sheet. Closing the sheet aborts and cleans up. The Ecosys app itself can pick files with `.fileImporter` or receive them from other apps through the Share Sheet app row / „Öffnen in“ (`CFBundleDocumentTypes` for `public.data`/`public.content` plus `.onOpenURL`), stages them in `Application Support/Ecosys/OutgoingInbox`, and uses the same explicit „Jetzt teilen“ gate before sending; incoming files still require explicit acceptance, quarantine validation and SHA-256 verification before they are published to `Documents/Received Files`. No App Group entitlement or `ecosys://` URL scheme is used. Background and Live Activity behavior are best effort within iOS limits; see [docs/ios-share-sheet-file-transfer.md](docs/ios-share-sheet-file-transfer.md). Windows file transfer is not part of this iOS task.
