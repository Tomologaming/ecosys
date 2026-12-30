# Ecosys Protocol

The Ecosys protocol is transport-independent. Bluetooth was the first transport; a LocalSend-inspired
Wi-Fi/LAN TCP transport (two-byte Noise message framing, port 53318) now carries the same messages
on iOS and Windows, and USB can be added later without changing application messages.

## Goals

- device-to-device communication without a mandatory cloud/server
- authenticated device identity
- encrypted sessions
- explicit protocol versioning
- small control messages and separate metadata for large payloads
- compatibility across Android, Windows, iOS/iPadOS and macOS

## Current implementation scope

The shared Rust core implements Noise XX, SAS derivation, mutual encrypted pairing confirmation, pinned-key authorization, authenticated sessions, bounded encrypted framing, bounded `ecosys/1` validation, sender binding to the authenticated remote static key, replay protection, bounded text/receipt/file encoders, `clipboard.state`/`clipboard.set` validation and encoders, peer-ID derivation from the remote Noise static key, the consent-gated `FileTransferReceiver` state machine and a bounded delivery-receipt ledger.

| Platform | Binding / key storage | Live Noise handshake | App-data receive path |
|---|---|---|---|
| Android | JNI + Android Keystore | Live RFCOMM Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI; consent-gated file send/receive over RFCOMM with quarantine and SHA-256 verification; per-peer consented text clipboard sharing (source implemented, not compiled or tested here) |
| iOS/iPadOS | Swift C ABI + device-only Keychain | Live CoreBluetooth Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt/file routed to UI; iPhone-to-iPhone and iOS-to-Windows BLE Share-Sheet file transfer with the shared Rust BLE framing, quarantine and SHA-256 verification (source/unit tests; Xcode/CI and device validation pending); per-peer consented text clipboard sharing (source implemented, not compiled or tested here) |
| Windows | C ABI + .NET + DPAPI CurrentUser | Live RFCOMM and BLE GATT Noise XX/SAS | Authenticated frames; Rust validation, peer binding and replay checks; validated hello/text/receipt routed to UI; consent-gated file send/receive over RFCOMM and fragmented BLE with quarantine and SHA-256 verification; per-peer consented text clipboard sharing with foreground polling and echo suppression (source implemented; Windows build passes, app/device validation pending) |
| Web | None | Not implemented | Disabled |

Receive-side display, user-initiated encrypted text sending and automatic delivery receipts are implemented on Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE. Android (RFCOMM) and Windows (RFCOMM and fragmented BLE) send and receive files after explicit recipient consent using the shared Rust encoders and `FileTransferReceiver` with the `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow. iOS implements the acknowledged Share-Sheet flow (`file.offer`/`file.ack`/`file.finish`/`file.complete`) in both directions. iOS and Windows share the same BLE framing for every Noise message (handshake and encrypted frames, `core/src/ble_fragment.rs`) and are compatible over BLE: the Windows receiver sends per-chunk `file.ack` and answers `file.finish` with `file.complete`, and the iOS receiver accepts the legacy Windows `file.complete` as completion. Android has no BLE transport, so Android-to-iOS file transfer is not possible. Reject, malformed, unverifiable and interrupted transfers discard their partial quarantine file. The legacy Windows/Android flow does not wait for chunk ACKs and has no resume; BLE file transfer is slower than RFCOMM/Wi-Fi. A LocalSend-inspired WLAN/LAN fast path on Windows and iOS (discovery probe plus Noise-XX-authenticated TCP on port 53318; no LocalSend code) reuses the same encrypted `file.*` flow and quarantine rules; physical validation is pending. Text clipboard sharing (`clipboard.state`/`clipboard.set`, `text/plain`, at most 65,536 Unicode code points and a 60 KiB envelope) is implemented in source on Windows, Android and iOS: it is gated on an authenticated Noise session, explicit per-peer consent keyed by the Noise-bound `noise-…` device ID, and the peer's announced `enabled: true`; clipboard text and hashes are never persisted or logged, and polling is active/foreground only. Rust core tests pass (74), Windows builds with zero warnings/errors, and Android/iOS compilation plus physical cross-platform clipboard tests remain open. Cross-platform physical file-transfer tests, fuzzing and independent cryptographic review also remain open.

See `messages.md`, `security.md` and `versioning.md`.
