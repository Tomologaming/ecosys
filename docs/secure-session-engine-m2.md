# Secure Session Engine — M2 core slice

**Status:** Implemented in the shared Rust core; not yet connected to a live platform transport.

## Scope delivered

- `SecureSession` now owns optional Noise transport state and exposes an explicit active/closed state.
- Authenticated decrypt failures and malformed inbound encrypted frames permanently close the session and drop its Noise transport cipher states. Later reads/writes fail with `SessionClosed`.
- Session plaintext output buffers use `Zeroizing<Vec<u8>>` and are cleared after copying the authenticated result to the caller.
- `encrypt_frame` and `decrypt_frame` compose Noise AEAD with the two-byte big-endian bounded frame format.
- `FrameDecoder` incrementally accepts fragmented stream input and coalesced frames. It retains at most one bounded incomplete frame and returns opaque frame payloads only.
- One decoder feed is limited to 64 complete frames. Invalid/zero lengths and over-limit batches reset the decoder and fail closed.

## Security boundary

The decoder does not parse application messages and does not make a peer trusted. Its output is ciphertext only. The caller must pass each frame to an authorized `SecureSession`, and application parsing must happen only after `decrypt` succeeds.

The existing Noise XX handshake, SAS comparison, encrypted mutual `CONFIRM_PAIR`, and trust-store authorization remain prerequisites for constructing a `SecureSession`. A Bluetooth connection, a frame boundary, or a successful build is not authentication.

## Tests added

- Fragmented length-prefix and payload reassembly.
- Multiple coalesced frames in one input.
- Zero-length frame rejection and decoder reset.
- Bounded frame batch enforcement.
- Encrypted frame round-trip through Noise.
- Terminal session closure after ciphertext tampering.
- Terminal session closure after malformed inbound frame.

## Still out of scope

- Live RFCOMM/GATT read/write integration on Android, Windows or iOS.
- Platform handshake timeout and retry/rate-limit orchestration.
- Cross-platform handshake/interoperability tests and physical-device validation.
- Persistent Keychain and Windows protected identity/trust adapters.
- Application payload routing, clipboard/file transfer, transfer resume, fuzzing and independent cryptographic review.

**No client send gate is opened by this change.** Application data remains disabled until both endpoints complete the same authenticated Noise session and their transport adapters enforce this API end to end.
