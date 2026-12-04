# Ecosys Roadmap

Status snapshot: 3 December 2026. A checked box means the repository contains that implementation
slice; it does not imply physical-device validation or production security certification.

## Shared security core

- [x] Noise XX Rust core and pairing/trust state machine
- [x] Encrypted SecureSession API with terminal failure closure
- [x] Encrypted frame helpers and bounded incremental stream decoder
- [x] Rust regression tests for tampering, malformed frames and decoder bounds
- [ ] Fuzzing and independent cryptographic review

## Android

- [x] Kotlin Bluetooth RFCOMM client/server and discovery
- [x] Rust JNI binding for identity, Noise XX, SAS, mutual confirmation and frame API
- [x] Android Keystore AES-256-GCM protection for identity and trust pins
- [x] Fail-closed transport and application-data gate
- [x] Drive Noise XX from the live RFCOMM reader/writer (PR #100)
- [x] Add Android SAS confirmation/rejection UI, encrypted mutual confirmation and pinned-key reconnect checks (PR #100)
- [x] Connect authenticated Rust frame reader/writer to Android RFCOMM with a separate readiness gate (PR #102)
- [ ] Validate and route `ecosys/1` application messages
- [ ] Connect authenticated frame reader/writer to Windows RFCOMM/GATT and iOS BLE
- [ ] Validate Android ↔ iOS and Android ↔ Windows pairing on physical devices

## Windows

- [x] .NET 8 client with RFCOMM and BLE GATT transport
- [x] Fail-closed application-data gate
- [x] Windows C ABI for the shared Rust Noise state machine
- [x] Managed .NET owners for handshake, pending pairing and secure-session handles
- [x] DPAPI CurrentUser protection for Noise identity and pinned remote static keys
- [x] Verify Windows CI build, Rust DLL packaging and native .NET/DPAPI self-test (PR #99; CI passed 2026-12-03)
- [x] Connect Noise XX to the live RFCOMM initiator and BLE GATT central/peripheral paths (PR #101)
- [x] Add Windows SAS confirmation/rejection UI and encrypted mutual pairing confirmation (PR #101)
- [x] Integrate authenticated Rust frame read/write into RFCOMM and BLE GATT paths (PR #103)
- [ ] Validate and route `ecosys/1` application messages

## iOS / iPadOS

- [x] CoreBluetooth central and peripheral discovery/transport
- [x] Rust C ABI and Swift ownership facade
- [x] Device-only Keychain Noise identity and remote static-key pins
- [x] Live CoreBluetooth Noise XX handshake and SAS pairing UI
- [x] Mutual encrypted CONFIRM_PAIR, reconnect key-pin verification and bounded timeouts
- [ ] Verify Keychain persistence and trust-pin recovery on signed physical devices
- [ ] Validate iOS ↔ iOS and cross-platform pairing on physical devices
- [x] Connect authenticated Rust frame read/write to CoreBluetooth central/peripheral paths (PR #103)
- [ ] Validate and route `ecosys/1` application messages
- [ ] Enable Share Extension sending only after the app-data gate is end-to-end verified

## App features and other transports

- [x] File-transfer message schema and local Share Extension staging
- [ ] Secure text/clipboard transfer
- [ ] Secure file offer/accept/chunk/ack/done flow and resume
- [ ] Web Bluetooth secure-session integration
- [ ] macOS client
- [ ] Wi-Fi/LAN transport
- [ ] USB transport

## Current hard gate

All native transports now have authenticated encrypted-frame read/write paths. Clipboard, text UI, images and files remain disabled until the `ecosys/1` application-message validator/router, consent controls and end-to-end tests are complete. A successful build, a
Bluetooth connection, local history approval, a generated identity or completion of a Noise
handshake by itself does not authorize application data. The Rust session must be authorized and
the encrypted frame API must be used on both live endpoints before any send gate is opened.
