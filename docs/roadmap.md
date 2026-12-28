# Ecosys Roadmap

Status snapshot: 28 December 2026. A checked box means the repository contains that implementation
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
- [x] Extend bounded ecosys/1 validation and encoders to the five file-transfer messages and add the consent-gated Rust `FileTransferReceiver` state machine
- [x] Add shared Rust BLE transport fragmentation writer/reassembler (max frame 65535 bytes, packet kinds 0x01–0x04) and C ABI exports
- [x] Route validated hello/text/receipts into Android, Windows and iOS UIs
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
- [ ] Validate Android ↔ iOS and Android ↔ Windows pairing on physical devices

## Windows

- [x] .NET 8 client with RFCOMM and BLE GATT transport
- [x] Windows C ABI and DPAPI CurrentUser-protected identity/trust pins
- [x] Live RFCOMM/BLE GATT Noise XX pairing and authenticated frame read/write (PRs #99, #101, #103)
- [x] Validate inbound RFCOMM/BLE envelopes and bind sender to the authenticated Noise peer
- [x] Route validated hello/text/receipts into UI
- [x] Consent-gated file send/receive over RFCOMM and BLE using Rust file encoders and `FileTransferReceiver` (quarantine, SHA-256 verification, cleanup on failure or disconnect); BLE application frames fragmented/reassembled with the shared Rust framing

## iOS / iPadOS

- [x] CoreBluetooth central and peripheral discovery/transport
- [x] Rust C ABI and Swift ownership facade
- [x] Device-only Keychain Noise identity and remote static-key pins
- [x] Live BLE Noise XX pairing and authenticated frame read/write (PRs #97, #98, #103)
- [x] Integrate shared message validation and route hello/text/receipts into UI
- [x] BLE application-frame fragmentation/reassembly via the shared Rust framing and consent-gated file send/receive using the Rust file encoders and `FileTransferReceiver` (quarantine, SHA-256 verification, cleanup on failure or disconnect)
- [ ] Enable Share Extension sending only after the app-data gate is end-to-end verified

## App features and other transports

- [x] File-transfer message schema and local Share Extension staging
- [x] Secure text messaging and automatic delivery receipts over authenticated Noise frames
- [ ] Clipboard sharing with explicit per-peer consent and loop prevention
- [x] Secure file offer/accept/reject/chunk/complete flow with integrity checks on Android (RFCOMM), Windows (RFCOMM/BLE) and iOS (BLE with shared Rust fragmentation); no chunk ACK, cancel or resume in protocol v1
- [ ] Add explicit cancel, resume and chunk ACK (protocol v2); run cross-platform physical file tests
- [ ] Web Bluetooth secure-session integration
- [ ] macOS client
- [ ] Wi-Fi/LAN transport
- [ ] USB transport

## Current hard gate

The native Bluetooth transports authenticate encrypted frames on Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE. The shared Rust core validates the first ecosys/1 message types; Android JNI and iOS/Windows C ABIs enforce authenticated sender binding and replay protection, and each native UI now receives validated hello/text/receipt events. User-initiated text sending and automatic delivery receipts are implemented over authenticated Noise frames on all three native platforms. All three native clients send and receive files after explicit consent, with quarantine-only writes, Rust-validated sequential 32 KiB chunks, SHA-256 verification and cleanup on failure or disconnect. Windows and iOS split authenticated BLE application frames into ordered ATT-sized packets using the shared Rust fragmenter and reassemble them before decryption; handshake/control messages stay raw. BLE file transfer works but is slow. Protocol v1 has no chunk ACK, cancel, resume or receiver confirmation after file.complete. Clipboard sharing remains disabled everywhere. Physical-device interoperability and real BLE MTU validation remain outstanding. Seeded fuzz corpora cover valid/invalid envelopes, a large framed payload and the receipt-ledger eviction boundary. CI runs 45-second per-target smoke tests on relevant pull requests and pushes, plus weekly/manual 10-minute campaigns. Multi-hour/multi-day campaigns and independent cryptographic review remain outstanding.
