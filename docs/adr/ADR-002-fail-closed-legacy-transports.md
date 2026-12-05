# ADR-002: Fail-closed migration for legacy Bluetooth transports and the web bridge

- **Status:** Accepted; platform integrations are progressing under the same fail-closed gate
- **Date:** 2026-12-01
- **Decision owners:** Ecosys project
- **Related:** ADR-001, `protocol/security.md`

## Context

ADR-001 selected one shared Rust implementation of
`Noise_XX_25519_ChaChaPoly_BLAKE2s`. The core now contains Noise XX, pairing/trust logic,
authorized encrypted sessions and bounded framing. Native bindings and protected identity stores
have since been added, and iOS now runs a live CoreBluetooth handshake. Android and Windows still
lack live transport orchestration; no platform has connected authenticated application frames to
its live app-data path.

A partially integrated cryptographic implementation is more dangerous than an unavailable
feature: it can imply protection where none exists, or silently downgrade to the old protocol.

## Decision

Until a platform has completed the same authenticated Noise session on both communicating
endpoints **and** routes application bytes only through the Rust encrypted-frame API, every
native client and the Web Bluetooth bridge operates in fail-closed mode:

1. Bluetooth discovery and transport connection may proceed.
2. A transport connection does not identify or authorize the peer.
3. Legacy plaintext JSON application sends are blocked.
4. Incoming legacy payloads are discarded before application parsing or acting on them.
5. No plaintext fallback is allowed when a secure session is unavailable.
6. User-content features (clipboard, files, shared text/images) remain unavailable.
7. Existing local peer approval flags are retained only as historical UI preferences. They are
   not Noise static-key pins and cannot authorize app-data exchange.
8. The share sheet may stage selected content locally, but it cannot transmit it.

## Platform consequences

### Android

- RFCOMM discovery and sockets remain available.
- Rust JNI and Android Keystore identity/trust persistence exist.
- The live RFCOMM reader/writer does not yet invoke the JNI Noise handshake methods.
- Incoming newline-delimited legacy bytes are consumed and discarded with a bounded line counter.
- The legacy `send(EcosysMessage)` API always rejects sending.

### Windows

- RFCOMM and BLE discovery/connect remain available.
- The shared Rust Noise core now has a Windows C ABI and .NET handle wrappers; DPAPI CurrentUser
  protects the static identity and peer pins in the Windows integration branch.
- The Windows application initializes the protected Noise identity at startup.
- BluetoothTransport does not yet invoke the .NET Noise binding. Incoming RFCOMM/GATT bytes remain
  discarded and plaintext sends return a failed task.

### iOS

- BLE discovery, GATT connect and peripheral advertising remain available.
- CoreBluetooth central/peripheral callbacks now drive the three Noise XX handshake messages.
- First-time pairing displays the Noise-derived SAS and requires local approval plus encrypted
  mutual CONFIRM_PAIR. Known static-key pins are checked on reconnect.
- Handshake/pairing timeouts and disconnect/rejection state cleanup are present.
- The authenticated Rust SecureSession is not connected to the live application-frame reader or
  writer; all clipboard, text, image and file transfer remains disabled.

### Web Bluetooth bridge

- The browser can still request a BLE device and establish the GATT connection.
- Local file selection and preview remain available.
- The send button stays disabled; its send handler returns before any file chunk is read or written.
- The HELLO write was removed, and incoming bytes are discarded before ECS1 reassembly or JSON parsing.
- iOS system-share staging remains a local handoff; the native Share Extension does not transmit
  the selected content.

## Compatibility

This is an intentional compatibility break. A client on this branch cannot exchange application
messages with older Ecosys clients. Do not restore legacy interoperability by adding an automatic
plaintext fallback. When secure sessions ship, both peers must negotiate the defined security
version and use the encrypted transport framing.

## Still required

- Connect Android JNI and Windows .NET bindings to their live RFCOMM/GATT byte streams.
- Implement bounded transport framing and integrate the Rust FrameDecoder on live transports.
- Parse application messages only after authenticated decryption.
- Complete SAS UI, deadlines, cancellation, retry/rate limits and disconnect cleanup on Android
  and Windows.
- Add cross-platform test vectors and negative tests for unknown/key-changed peers, tampering,
  truncation, replay, disconnects, malformed frames and downgrade attempts.
- Complete fuzzing, independent cryptographic review and physical-device interoperability testing.

Until these tasks pass validation on both sides of a connection, no native client may enable a
send action based only on discovery, Bluetooth connectivity or a local approval flag.
