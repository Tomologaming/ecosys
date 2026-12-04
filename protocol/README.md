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

The shared Rust core implements Noise XX, SAS derivation, mutual encrypted pairing confirmation, pinned-key authorization, authenticated sessions, bounded encrypted framing, bounded `ecosys/1` validation, sender binding to the authenticated remote static key, replay protection, bounded text/receipt encoders and a bounded delivery-receipt ledger.

| Platform | Binding / key storage | Live Noise handshake | App-data receive path |
|---|---|---|---|
| Android | JNI + Android Keystore | Live RFCOMM Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI |
| iOS/iPadOS | Swift C ABI + device-only Keychain | Live CoreBluetooth Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI |
| Windows | C ABI + .NET + DPAPI CurrentUser | Live RFCOMM and BLE GATT Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI |
| Web | None | Not implemented | Disabled |

Receive-side display is implemented for hello, text and delivery receipts. User-initiated text sending, clipboard and file transfer remain disabled until outbound integration, explicit consent and end-to-end testing are complete. Physical-device interoperability, fuzzing and independent cryptographic review remain open.

See `messages.md`, `security.md` and `versioning.md`.
