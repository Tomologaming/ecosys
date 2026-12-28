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
| iOS/iPadOS | Swift C ABI + device-only Keychain | Live CoreBluetooth Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt/file routed to UI; iPhone-to-iPhone Share-Sheet file transfer with Swift BLE fragmentation, quarantine and SHA-256 verification (source/unit tests; Xcode/CI and device validation pending) |
| Windows | C ABI + .NET + DPAPI CurrentUser | Live RFCOMM and BLE GATT Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI; consent-gated file send/receive over RFCOMM and fragmented BLE with quarantine and SHA-256 verification |
| Web | None | Not implemented | Disabled |

Receive-side display, user-initiated encrypted text sending and automatic delivery receipts are implemented on Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE. Android (RFCOMM) and Windows (RFCOMM and fragmented BLE) send and receive files after explicit recipient consent using the shared Rust encoders and `FileTransferReceiver` with the `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow; Windows fragments authenticated BLE application frames with the shared Rust framing (`core/src/ble_fragment.rs`) while handshake/control messages stay raw. iOS implements a separate iPhone-to-iPhone Share-Sheet flow (`file.offer`/`ack`/`finish`/`complete`, Swift BLE framing for every Noise message, quarantine and SHA-256 verification) in source; the two flows and BLE framings are not yet unified, so mixed iOS-to-Windows/Android file transfer remains outstanding. Reject, malformed, unverifiable and interrupted transfers discard their partial quarantine file. The Windows/Android flow has no chunk ACK, cancel, resume or delivery confirmation; BLE file transfer is slow on Windows. Cross-platform physical file-transfer tests, clipboard sharing, fuzzing and independent cryptographic review remain open.

See `messages.md`, `security.md` and `versioning.md`.
