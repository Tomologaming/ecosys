# Ecosys Architecture

Ecosys is a direct, serverless device-to-device application. Bluetooth discovery and connection
are platform-specific; the shared Rust crate owns the Noise XX security state machine, trust
authorization, encrypted sessions and bounded framing.

## Layers

### Shared Rust security core

- Noise_XX_25519_ChaChaPoly_BLAKE2s handshake and static device identities.
- SAS derivation, mutual encrypted pairing confirmation and pinned-key authorization.
- Encrypted session/frame operations with terminal closure on malformed or unauthenticated input.
- Bounded incremental frame decoding. It returns opaque frame payloads; application parsing is
  intentionally outside this layer.

The core is exposed through JNI on Android and C ABIs on iOS and Windows. Each native shell owns
its platform storage and user interface; platform code must not reimplement the cryptographic
protocol.

### Platform security storage

- Android: non-exportable Android Keystore AES-256-GCM wrapping key protects the Noise private
  key and authenticated trust-pin record.
- iOS/iPadOS: device-only Apple Keychain records store the Noise keypair and remote static-key
  pins. X25519 private-key use still requires a brief in-process copy; Secure Enclave
  non-exportability is not claimed.
- Windows: DPAPI CurrentUser protects the Noise identity record and remote static-key pin list.
  The identity record is atomically written and is never silently regenerated when a saved record
  is corrupt or missing its protected key material.

### Transport shells

- Android: Classic Bluetooth RFCOMM client/server.
- iOS/iPadOS: CoreBluetooth central and peripheral.
- Windows: RFCOMM plus BLE GATT client/server.
- Web: Web Bluetooth local discovery/staging only.

## Current integration boundary (3 December 2026)

| Platform | Rust binding and protected identity | Live Noise pairing | Authenticated application frames |
|---|---|---|---|
| Android | Implemented (JNI + Keystore) | Not connected to RFCOMM | Disabled |
| iOS/iPadOS | Implemented (C ABI + Keychain) | Implemented over CoreBluetooth; physical-device validation pending | Disabled |
| Windows | Implemented (C ABI + .NET + DPAPI) | Not connected to RFCOMM/GATT | Disabled |
| Web | None | Not implemented | Disabled |

A transport connection never authenticates a peer. On Android and Windows the transport code
continues to discard inbound application bytes and reject plaintext sends. iOS accepts only Noise
handshake/control messages on its live pairing path; after authentication it still discards
application bytes because the secure frame decoder and app protocol are not wired into that path.

## Security state and release gate

The intended progression is:

disconnected → transport_connected → handshaking → pairing_pending → authorization_granted → authenticated

Only the final state may permit application data, and only through the Rust encrypted-frame API.
No platform may fall back to plaintext. Before enabling text or files, connect each platform's
bounded read loop to Noise, persist pins before opening the gate, validate disconnect/reconnect
behavior, and pass cross-platform negative/interoperability tests. Physical device validation,
fuzzing and independent cryptographic review remain release gates.
