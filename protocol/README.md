# Ecosys Protocol

The Ecosys protocol is transport-independent. Bluetooth is the first transport; Wi-Fi/LAN and USB
can be added later without changing application messages.

## Goals

- device-to-device communication without a mandatory cloud/server
- authenticated device identity
- encrypted sessions
- explicit protocol versioning
- small control messages and separate metadata for large payloads
- compatibility across Android, Windows, iOS/iPadOS and macOS

## Current implementation scope

The shared Rust core implements Noise XX, SAS derivation, mutual encrypted pairing confirmation, pinned-key authorization, authenticated sessions, bounded encrypted framing, bounded `ecosys/1` validation, sender binding to the authenticated remote static key, replay protection, bounded text/receipt/file encoders, the consent-gated `FileTransferReceiver` state machine and a bounded delivery-receipt ledger.

| Platform | Binding / key storage | Live Noise handshake | App-data receive path |
|---|---|---|---|
| Android | JNI + Android Keystore | Live RFCOMM Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI; consent-gated file send/receive over RFCOMM with quarantine and SHA-256 verification |
| iOS/iPadOS | Swift C ABI + device-only Keychain | Live CoreBluetooth Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI; consent-gated file send/receive over BLE with Rust BLE fragmentation, quarantine and SHA-256 verification |
| Windows | C ABI + .NET + DPAPI CurrentUser | Live RFCOMM and BLE GATT Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI; consent-gated file send/receive over RFCOMM and fragmented BLE with quarantine and SHA-256 verification |
| Web | None | Not implemented | Disabled |

Receive-side display, user-initiated encrypted text sending and automatic delivery receipts are implemented on Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE. All three native clients send and receive files after explicit recipient consent using the shared Rust encoders and `FileTransferReceiver`; reject, malformed, unverifiable and interrupted transfers discard their partial quarantine file. Authenticated application frames on BLE are split into ordered transport-only packets by the shared Rust BLE framing (`core/src/ble_fragment.rs`), so ~44 KiB chunk envelopes work on Windows and iOS BLE too (slow compared with RFCOMM); handshake/control messages stay raw. Protocol v1 has no chunk ACK, cancel, resume or delivery confirmation. Cross-platform physical file-transfer tests, clipboard sharing, fuzzing and independent cryptographic review remain open.

See `messages.md`, `security.md` and `versioning.md`.
