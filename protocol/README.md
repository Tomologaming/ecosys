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

The shared Rust core implements Noise XX, SAS derivation, mutual encrypted pairing confirmation,
pinned-key authorization, an authenticated session API and bounded encrypted framing. Its platform
bindings currently are:

| Platform | Binding / key storage | Live Noise handshake | App-data frames |
|---|---|---|---|
| Android | JNI + Android Keystore | Not yet wired to RFCOMM | Disabled |
| iOS/iPadOS | Swift C ABI + device-only Keychain | Live CoreBluetooth Noise XX/SAS pairing | Disabled |
| Windows | C ABI + .NET + DPAPI CurrentUser (integration branch) | Not yet wired to RFCOMM/GATT | Disabled |
| Web | None | Not implemented | Disabled |

The envelope, message schemas, file-transfer message schema and ECS1 BLE transport framing remain
specified for the eventual application layer. The older plaintext HELLO/clipboard/file-transfer
paths are deliberately disabled. No client currently sends or accepts application data over the
live transport through the authenticated encrypted-frame API.

See `messages.md`, `security.md` and `versioning.md`.
