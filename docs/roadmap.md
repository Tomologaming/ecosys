# Ecosys Roadmap

## Phase 1 — Protocol foundation
- [x] Define transport-independent message envelope
- [x] Define initial control messages
- [x] Define protocol compatibility rules
- [x] Document core/transport/platform separation
- [x] Define file transfer messages and ECS1 BLE framing

## Phase 2 — Android foundation
- [x] Kotlin project
- [x] Bluetooth transport abstraction (RFCOMM)
- [x] Android Bluetooth discovery/connection
- [ ] Pairing/trust UI
- [ ] Background connection/event handling

## Phase 3 — Windows foundation
- [x] .NET client
- [x] Bluetooth transport implementation (RFCOMM client, BLE server and client)
- [x] Installer (online and offline)
- [ ] Pairing/trust UI
- [ ] Background/reconnect handling

## Phase 4 — Android ↔ Windows MVP
- [x] Discovery
- [x] hello / hello.ack (legacy control messages; disabled by fail-closed migration until Noise integration)
- [x] Bidirectional test message (legacy path now disabled; no plaintext compatibility)
- [x] Diagnostics/logging
- [x] Explicit peer confirmation (legacy local UI approval only; not cryptographic trust)
- [x] Fail-closed legacy plaintext message migration on Android, Windows, iOS and Web Bluetooth
- [x] Android Rust JNI bridge and Android Keystore-backed Noise identity/trust persistence
- [x] Rust core encrypted SecureSession API with terminal failure closure
- [x] Rust core encrypted frame helpers and bounded incremental stream decoder
- [ ] Live Android RFCOMM Noise XX handshake, SAS UI and authenticated framing
- [ ] Windows .NET binding and protected Noise identity/trust storage
- [ ] Secure session integrated into live platform transports

## Phase 5 — Useful features
- [x] File transfer message schema (BLE/base64 chunks; live transfer paths disabled until Noise integration)
- [ ] File receiver in the Android app
- [ ] Clipboard synchronization (Windows ↔ Android; legacy plaintext path disabled until secure sessions are integrated)
- [x] Connection history (all three native clients, capped)
- [x] Multiple locally approved devices (legacy UI list only; Noise key pinning not implemented)

## Phase 6 — More transports
- [ ] Wi-Fi/LAN transport
- [ ] USB transport

## Phase 7 — Apple platforms
- [x] iOS/iPadOS BLE client and server (transport only until Noise integration)
- [x] Connection history and local UI approval (not cryptographic trust or Noise key pinning)
- [x] iOS Rust C ABI and Swift facade for Noise XX, pairing and secure frames
- [x] iOS Keychain-backed Noise identity and remote static-key pin storage
- [ ] Verify Keychain persistence and trust-pin recovery on a signed physical iPad
- [ ] Validate iOS ↔ iOS live BLE Noise XX pairing on physical devices
- [x] Live iOS BLE Noise XX handshake, SAS UI and encrypted mutual pairing confirmation (physical device validation pending)
- [ ] Authenticated iOS application framing and secure message receive/send gate
- [ ] macOS client
- [ ] AltStore distribution where appropriate
