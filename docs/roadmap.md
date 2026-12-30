# Ecosys Roadmap

Status snapshot: 30 December 2026. A checked box means the repository contains that implementation
slice; it does not imply physical-device validation or production security certification.

## Shared security core

- [x] Noise XX Rust core and pairing/trust state machine
- [x] Encrypted SecureSession API with terminal failure closure
- [x] Encrypted frame helpers and bounded incremental stream decoder
- [x] Rust regression tests for tampering, malformed frames and decoder bounds
- [x] Bounded ecosys/1 envelope and payload validator for hello, ping/pong, text and receipts
- [x] Expose bounded message validation through Android JNI and iOS/Windows C ABIs; bind sender IDs to the authenticated Noise static key
- [x] Add bounded per-session replay protection for authenticated message IDs
- [x] Add bounded in-memory sender-side delivery-receipt tracking (Rust core)
- [x] Add shared Rust encoders for bounded `text` and `receipt` envelopes
- [x] Extend bounded ecosys/1 validation and encoders to all `file.*` messages (including the generic iOS encoder) and add the consent-gated Rust `FileTransferReceiver` state machine with duplicate last-chunk handling
- [x] Add shared Rust BLE transport fragmentation writer/reassembler (max frame 65535 bytes, packet kinds 0x01–0x04) and C ABI exports (used by Windows; iOS uses `BLEFragmentCodec`)
- [x] Route validated hello/text/receipts into Android, Windows and iOS UIs
- [x] Clipboard v1 (`clipboard.state`/`clipboard.set`): Rust validation/encoders, FFI/JNI exports and peer-ID derivation from the authenticated remote Noise key
- [x] Seeded fuzz corpus for valid/invalid envelopes, an 8 KiB frame and receipt-ledger capacity boundary
- [x] Fuzz sender binding, replay protection and bounded delivery-receipt ledger in addition to the message parser and frame decoder
- [x] Pull-request fuzz smoke tests plus weekly/manual 10-minute campaigns per target
- [ ] Multi-hour/multi-day fuzz campaigns and independent cryptographic review

## Android

- [x] Kotlin Bluetooth RFCOMM client/server and discovery
- [x] Rust JNI binding for identity, Noise XX, SAS, mutual confirmation and frame API
- [x] Android Keystore AES-256-GCM protection for identity and trust pins
- [x] Live RFCOMM Noise XX pairing and authenticated Rust frame read/write (PRs #100, #102)
- [x] Validate inbound RFCOMM envelopes and bind sender to the authenticated Noise peer
- [x] Route validated hello/text/receipts into UI
- [x] Consent-gated file send/receive over RFCOMM using Rust file encoders and `FileTransferReceiver` (quarantine, SHA-256 verification, cleanup on failure or disconnect)
- [x] Per-peer consented text clipboard sharing in source (Noise-bound peer allowlist, echo suppression, foreground-only listener; not compiled or tested here)
- [ ] Validate Android ↔ iOS and Android ↔ Windows pairing and clipboard sync on physical devices

## Windows

- [x] .NET 8 client with RFCOMM and BLE GATT transport
- [x] Windows C ABI and DPAPI CurrentUser-protected identity/trust pins
- [x] Live RFCOMM/BLE GATT Noise XX pairing and authenticated frame read/write (PRs #99, #101, #103)
- [x] Validate inbound RFCOMM/BLE envelopes and bind sender to the authenticated Noise peer
- [x] Route validated hello/text/receipts into UI
- [x] Consent-gated file send/receive over RFCOMM and BLE using Rust file encoders and `FileTransferReceiver` (quarantine, SHA-256 verification, cleanup on failure or disconnect); BLE application frames fragmented/reassembled with the shared Rust framing
- [x] WLAN/LAN fast path (LocalSend-inspired): HTTP-style discovery probe plus Noise-XX-authenticated TCP stream on port 53318 with the existing file protocol, active listener and subnet scan (source implemented; physical/firewall validation pending)
- [x] Per-peer consented text clipboard sharing in source (Noise-bound peer allowlist, foreground UI-thread polling; Windows build passes, app/device validation pending)

## iOS / iPadOS

- [x] CoreBluetooth central and peripheral discovery/transport
- [x] Rust C ABI and Swift ownership facade
- [x] Device-only Keychain Noise identity and remote static-key pins
- [x] Live BLE Noise XX pairing and authenticated frame read/write (PRs #97, #98, #103)
- [x] Integrate shared message validation and route hello/text/receipts into UI
- [x] Swift BLE fragmentation for every Noise message, Share Extension foreground transfer view without App Group, in-app file picker (`.fileImporter`), file import from the Share Sheet app row / „Öffnen in“ (`CFBundleDocumentTypes` + `.onOpenURL`, no extension), explicit „Jetzt teilen“ button, consent-gated file protocol (`file.offer`/`ack`/`finish`/`complete`), Rust quarantine receiver, Live Activity/widget and unit tests implemented in source
- [x] WLAN/LAN fast path (LocalSend-inspired): subnet discovery and TCP port 53318 with the same Noise XX/SAS and file protocol; main app listens, Share Extension and app scan/connect (CI build and unit tests passed; physical validation pending)
- [x] Per-peer consented text clipboard sharing in source (Noise-bound peer allowlist, main-app-only active polling, possible system paste prompt; Xcode build/tests and device validation pending)
- [ ] Xcode/CI build, Swift tests and physical iPhone-to-iPhone / iOS-to-Windows validation (background BLE, ATT limits, Live Activity); Android-to-iOS file transfer is not possible (no common transport)

## App features and other transports

- [x] File-transfer message schema and local Share Extension staging
- [x] Secure text messaging and automatic delivery receipts over authenticated Noise frames
- [x] Clipboard sharing with explicit per-peer consent and loop prevention (text-only v1 implemented in source on all three clients; Rust tests and Windows build pass, Android/iOS build and physical-device validation pending)
- [x] Secure file offer/accept/reject/chunk/complete flow with integrity checks on Android (RFCOMM) and Windows (RFCOMM/BLE); no chunk ACK, cancel or resume in that flow
- [x] iPhone-to-iPhone Share-Sheet file flow with bounded acknowledgements, retries, cancel/error messages and digest confirmation (iOS source/tests; Xcode/CI and device validation pending)
- [ ] Unify iOS and Windows/Android BLE framing and file protocol; add explicit cancel, resume and chunk ACK (protocol v2) for Windows/Android; run cross-platform physical file tests
- [ ] Web Bluetooth secure-session integration
- [ ] macOS client
- [x] Wi-Fi/LAN transport (LocalSend-inspired, Windows and iOS; source implemented, physical-device validation pending; Android not yet included)
- [ ] USB transport

## Current hard gate

The native Bluetooth transports authenticate encrypted frames on Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE. The shared Rust core validates ecosys/1 messages including bounded file-transfer envelopes; Android JNI and iOS/Windows C ABIs enforce authenticated sender binding and replay protection, and each native UI receives validated hello/text/receipt/file events. User-initiated text sending and automatic delivery receipts are implemented over authenticated Noise frames on all three native platforms. Windows (RFCOMM and fragmented BLE) and Android (RFCOMM) send and receive files after explicit consent, with quarantine-only writes, Rust-validated sequential 32 KiB chunks, SHA-256 verification and cleanup on failure or disconnect. iOS implements the Share-Sheet file flow using `file.offer`/`ack`/`finish`/`complete` (source/unit tests; Xcode/CI and device validation pending). iOS and Windows share the same BLE framing (`core/src/ble_fragment.rs`) for every Noise message (handshake and encrypted frames), and Windows is compatible with the iOS flow (receiver sends `file.ack` per persisted chunk and answers `file.finish` with `file.complete`; the iOS receiver accepts the legacy Windows `file.complete`), so iOS↔Windows BLE file transfer is implemented in source. Android has no BLE transport, so Android↔iOS file transfer is not possible. Windows discovers nearby unpaired devices with an active BLE advertisement watcher. BLE file transfer is slower than RFCOMM/Wi-Fi. A WLAN/LAN fast path (LocalSend-inspired, no LocalSend code) is implemented in source for Windows and iOS: an HTTP-style discovery probe and a Noise-XX-authenticated TCP stream on port 53318 carry the same encrypted `file.*` flow (explicit consent, quarantine, SHA-256); physical WLAN validation, firewall and local-network permission checks remain outstanding. Text clipboard sharing (`text/plain`) is implemented in source on all three clients with explicit per-peer consent stored as a Noise-bound device ID allowlist, peer `clipboard.state` gating, Rust validation/encoding and echo suppression; clipboard content and hashes are never persisted or logged, and polling is active/foreground only. Android/iOS compilation and physical cross-platform clipboard validation remain outstanding. Physical-device interoperability and real BLE MTU validation also remain outstanding. Seeded fuzz corpora cover valid/invalid envelopes, a large framed payload and the receipt-ledger eviction boundary. CI runs 45-second per-target smoke tests on relevant pull requests and pushes, plus weekly/manual 10-minute campaigns. Multi-hour/multi-day campaigns and independent cryptographic review remain outstanding.
