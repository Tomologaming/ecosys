# ecosys-core

This crate is the transport-independent Rust foundation for the Ecosys v1
security protocol. It is shared by the native platform shells and does not
open Bluetooth sockets or access platform storage directly.

## Implemented core

- Noise_XX_25519_ChaChaPoly_BLAKE2s handshake via the pinned `snow` library.
- Persistent Noise identity key generation with in-memory zeroization on drop.
- Ecosys v1 prologue binding to the canonical service UUID bytes.
- HKDF-BLAKE2s eight-digit SAS derivation.
- Encrypted mutual `CONFIRM_PAIR`; unknown peers require both local and remote confirmation.
- `TrustStore` abstraction; the in-memory implementation is for tests only.
- Authorized Noise transport encryption and authenticated decryption.
- Terminal `SecureSession` close behavior: malformed inbound frames or authentication failures drop transport cipher states; later operations return `SessionClosed`.
- Encrypted frame helpers that combine Noise AEAD with the bounded two-byte big-endian frame format.
- Incremental `FrameDecoder` for fragmented and coalesced byte-stream input. It buffers at most one incomplete frame and limits a feed to 64 completed frames.
- Encrypted HELLO payload codec for use inside the Noise handshake.

## Platform status

Android loads this crate through JNI and persists its static Noise identity wrapped by
Android Keystore. The JNI surface can invoke handshake, pairing and encrypted-session
operations. The live RFCOMM handshake driver and the new framed session API are not
connected to the Android socket reader/writer.

Android loads this crate through JNI and Android Keystore. The iOS app now has a C ABI, Swift
ownership wrappers and device-only Keychain storage for its static Noise identity and remote-key
pins. Neither platform has connected the core to its live Bluetooth socket/reader yet.

Windows still needs a native binding and protected identity/trust storage.
All native and Web Bluetooth clients remain fail-closed: a Bluetooth connection is
only a transport state and does not authorize HELLO, clipboard, file or other
application data. No client send gate is opened by the core-only M2 work.

## Not implemented yet

- Live RFCOMM/GATT handshake and authenticated read/write loops on Android, Windows and iOS.
- Windows CNG/DPAPI identity/trust adapters; Android and iOS device-backed
  storage still needs physical-device and recovery tests.
- Handshake deadlines, per-peer retry/rate limiting, and platform lifecycle orchestration.
- Persistent peer metadata, changed-key warning UI and cross-platform pairing UX.
- Transfer state machine, chunk/ACK/resume, file hashing and quarantine handling.
- Fuzz targets, property tests, MITM/interoperability harness and independent cryptographic review.

Do not enable user-content sending until both endpoints complete the same authenticated
Noise session, platform secret/trust storage is integrated, authenticated framing is
used by the live transport loops, and negative security tests pass. This core is not
a production security certification.
