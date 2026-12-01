# ADR-002: Fail-closed migration for legacy Bluetooth transports and the web bridge

- **Status:** Accepted for the security migration
- **Date:** 2026-12-01
- **Decision owners:** Ecosys project
- **Related:** ADR-001, `protocol/security.md`

## Context

ADR-001 selected one shared Rust implementation of `Noise_XX_25519_ChaChaPoly_BLAKE2s`.
The Rust M1 core now exists, but it is not bound to the native clients. Android, Windows and
iOS still had legacy JSON application paths which treated a Bluetooth connection as sufficient
to send or parse HELLO and other application messages. The Web Bluetooth bridge also sent
plaintext HELLO and file-transfer JSON and parsed incoming data. Android and Windows exposed
clipboard-sharing controls using plaintext messages.

A partially integrated cryptographic implementation is more dangerous than an unavailable
feature: it can imply protection where none exists, or silently downgrade to the old protocol.

## Decision

Until a platform has completed the same authenticated Noise session on both communicating
endpoints, every native client and the Web Bluetooth bridge operates in **transport-only mode**:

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
- The transport no longer constructs JSON readers/writers or invokes the legacy message callback.
- Incoming newline-delimited bytes are consumed and discarded with a bounded line counter.
- The legacy `send(EcosysMessage)` API always returns false.
- Hello and clipboard controls remain disabled.

### Windows

- RFCOMM and BLE discovery/connect remain available.
- Incoming RFCOMM/GATT bytes are dropped before the old frame assembler or message event can
  parse them as application JSON.
- `SendAsync` returns a failed task until the encrypted writer is integrated; it contains no
  plaintext fallback.
- Hello and clipboard controls remain disabled.

### iOS

- BLE discovery, GATT connect and peripheral advertising remain available.
- The legacy Hello action no longer writes JSON.
- Incoming bytes are discarded before ECS1 reassembly and JSON parsing.
- The test action is disabled. Share Extension transmission remains disabled.

### Web Bluetooth bridge

- The browser can still request a BLE device and establish the GATT connection.
- Local file selection and preview remain available.
- The send button stays disabled; its send handler returns before any file chunk is read or written.
- The HELLO write was removed, and incoming bytes are discarded before ECS1 reassembly or JSON parsing.
- iOS system-share staging remains a local handoff; the native Share Extension does not transmit the selected content.

## Compatibility

This is an intentional compatibility break. A client on this branch cannot exchange application
messages with older Ecosys clients. Do not restore legacy interoperability by adding an automatic
plaintext fallback. When secure sessions ship, both peers must negotiate the defined security
version and use the encrypted transport framing.

## Not part of this decision

This change does **not** complete secure-session integration. Still required:

- Bind the Rust core into Android, Windows, iOS and the Web Bluetooth bridge (where a compatible secure runtime is available).
- Implement protected long-term Noise key storage (Android Keystore, Windows protected CNG/DPAPI
  design, and Apple Keychain).
- Pin Noise static public keys in a persistent trust store.
- Run the full Noise XX handshake through each live transport, enforce pairing/SAS and mutual
  encrypted confirmation, and expose an authenticated session state only after those checks.
- Add an encrypted frame writer and authenticated receive decoder on each platform.
- Enforce handshake deadlines, retry/rate limits and message-size limits at the platform boundary.
- Add cross-platform test vectors and negative tests for unknown/key-changed peers, tampering,
  truncation, replay, disconnects, malformed frames and downgrade attempts.
- Complete fuzzing, independent cryptographic review and physical-device interoperability testing.

Until these tasks pass validation on both sides of a connection, no native client may enable a
send action based only on discovery, Bluetooth connectivity or a local approval flag.
