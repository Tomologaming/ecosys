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
- Bounded BLE fragment encoder/reassembler for already-encrypted frames, with out-of-order assembly, duplicate handling, strict size/count limits and explicit reset on session teardown. Native BLE adapters are not wired to this primitive yet.
- Encrypted HELLO payload codec for use inside the Noise handshake.

## Platform status

- Android: JNI + Keystore; live RFCOMM Noise XX/SAS and authenticated encrypted-frame read/write. Inbound envelopes are validated in Rust, sender-bound to the authenticated remote static key, replay-checked and synchronously routed to the Android UI.
- iOS/iPadOS: C ABI + device-only Keychain; live CoreBluetooth Noise XX/SAS and authenticated encrypted-frame read/write. Inbound envelopes are validated and routed to the SwiftUI surface.
- Windows: C ABI + .NET owner wrapper + DPAPI CurrentUser; live RFCOMM/BLE GATT Noise XX/SAS and authenticated encrypted-frame read/write. Inbound envelopes are validated and routed to the Windows UI.
- Web Bluetooth remains local discovery/staging only; it has no Noise binding or secure application-data path.

The Rust session owns schema validation, sender binding, bounded per-session replay protection and a bounded delivery-receipt ledger. Platform shells use Rust-provided text/receipt encoders and decode only already-validated JSON fields for presentation. Outgoing text IDs are registered only after the encrypted frame write succeeds; validated receipts mark known IDs delivered.

## Not implemented yet

- Clipboard/file transfer, explicit per-peer consent and transfer resume.
- Physical-device and recovery validation for Android, iOS and Windows protected identity/trust storage.
- Per-peer retry/rate limiting and platform lifecycle orchestration.
- Persistent peer metadata and cross-platform pairing UX improvements.
- Transfer state machine, chunk/ACK/resume, file hashing and quarantine handling.
- Fuzz targets, property tests, MITM/interoperability harness and independent cryptographic review.

Text sending is enabled only through the authorized Noise session and Rust envelope encoder. Do not enable clipboard or file sharing until both endpoints complete the same authenticated Noise session, explicit consent is captured, and negative security tests pass. This core is not
a production security certification.
