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

## Current integration boundary (4 December 2026)

| Platform | Rust binding and protected identity | Live Noise pairing | Authenticated application frames |
|---|---|---|---|
| Android | Implemented (JNI + Keystore) | Implemented over RFCOMM | Authenticated frames + `ecosys/1` validation, peer binding, replay protection and receive-side UI routing implemented |
| iOS/iPadOS | Implemented (C ABI + Keychain) | Implemented over CoreBluetooth | Authenticated frames + `ecosys/1` validation, peer binding, replay protection, encrypted text send and delivery receipts; physical validation pending |
| Windows | Implemented (C ABI + .NET + DPAPI) | Implemented over RFCOMM and BLE GATT | Authenticated frames + `ecosys/1` validation, peer binding, replay protection and receive-side UI routing implemented |
| Web | None | Not implemented | Disabled |

A transport connection never authenticates a peer. All three native transports now authenticate/decrypt frames through the shared Rust session, validate `ecosys/1`, bind sender IDs to the remote Noise static key and reject replayed message IDs before dispatch. Validated hello, text and receipt messages are routed to the native UI. User-initiated text is encoded by Rust and sent only through the authenticated Noise session; validated receipts update the session-scoped delivery ledger. Clipboard and file transfer remain disabled.

## Security state and release gate

The intended progression is:

disconnected → transport_connected → handshaking → pairing_pending → authorization_granted → authenticated

Only the final state may permit application data, and only through the Rust encrypted-frame API.
No platform may fall back to plaintext. Before enabling clipboard or files, implement explicit per-peer consent and their dedicated send paths, then validate disconnect/reconnect behavior and pass cross-platform negative/interoperability tests. Physical device validation,
fuzzing and independent cryptographic review remain release gates.
