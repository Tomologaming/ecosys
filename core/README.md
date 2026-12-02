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

The Android app now loads this crate through a narrow JNI bridge and persists its static Noise
identity wrapped by Android Keystore. Typed Kotlin handle owners can invoke handshake, pairing and
encrypted-session operations. The live RFCOMM handshake driver is not connected, so Android still
keeps application messages blocked. Windows, iOS and Web Bluetooth also remain transport-only.
A successful RFCOMM/GATT connection is only a transport state; it does not authorize HELLO,
clipboard, file, or other application data. The clients discard legacy payloads before application
parsing and reject legacy sends rather than downgrade to plaintext. The secure-session gates in the
native shells remain closed until the complete handshake and authenticated transport are integrated.

## Not implemented yet

- Windows CNG/DPAPI and Apple Keychain adapters. Android private-key wrapping and encrypted
  public-key pin persistence are implemented, but device-backed integration tests are still needed.
- BLE GATT/L2CAP transports, advertising, scanning, or platform bindings.
- Handshake timeouts, retry/rate limiting, full transfer state machine,
  chunk/ACK/resume, file hashing, and quarantine file handling.
- Persistent peer metadata and explicit changed-key warning UI.
- Fuzz targets, property tests, MITM harness, and independent cryptographic review.
- Live end-to-end handshake and authenticated RFCOMM framing in Android; native bindings and protected key storage for Windows, iOS and macOS.

Do not enable user-content sending in any client until the secure core is
integrated on both endpoints, platform secret storage is implemented, and the
negative security tests have passed. This crate is an initial implementation
slice, not a production security certification.
