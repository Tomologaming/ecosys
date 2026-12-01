# ecosys-core

This crate is the transport-independent Rust foundation for the Ecosys v1
security protocol. It is designed to be shared by the native platform shells.

## Implemented in this initial M1 slice

- Noise_XX_25519_ChaChaPoly_BLAKE2s handshake via the snow library.
- Persistent Noise identity key generation with in-memory zeroization on drop; callers must store private keys in the platform secret store.
- Protocol prologue binding to the Ecosys v1 label and canonical BLE service UUID.
- Pairing-code derivation using HKDF-BLAKE2s and the specified eight-digit format.
- Encrypted CONFIRM_PAIR exchange; unknown peers cannot become trusted until
  both local and remote confirmation have been received.
- TrustStore interface and an in-memory implementation for tests only.
- Noise transport encryption/decryption after authorization.
- Bounded two-byte big-endian stream framing.
- HELLO payload codec for encrypted handshake payloads.

## Current platform status

The Android and Windows clients, the iOS BLE client and the Web Bluetooth bridge intentionally
keep application messages blocked until both peers use this crate over their live transports.
A successful RFCOMM/GATT connection is only a transport state; it does not authorize HELLO,
clipboard, file, or other application data. The clients discard legacy payloads before application
parsing and reject legacy sends rather than downgrade to plaintext. The secure-session gates in the
native shells are guardrails only; no native FFI binding or live Noise handshake driver exists yet.

## Not implemented yet

- Native Keychain, Android Keystore, Windows CNG/DPAPI, or Linux secret-store
  adapters. The in-memory trust store is not suitable for production.
- BLE GATT/L2CAP transports, advertising, scanning, or platform bindings.
- Handshake timeouts, retry/rate limiting, full transfer state machine,
  chunk/ACK/resume, file hashing, and quarantine file handling.
- Persistent peer metadata and explicit changed-key warning UI.
- Fuzz targets, property tests, MITM harness, and independent cryptographic review.
- End-to-end integration with Android, Windows, iOS, macOS, or Linux apps.

Do not enable user-content sending in any client until the secure core is
integrated on both endpoints, platform secret storage is implemented, and the
negative security tests have passed. This crate is an initial implementation
slice, not a production security certification.
