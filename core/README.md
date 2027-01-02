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
- Persistent known-device store (`known_devices.rs`): device ID, display name, platform, confirmed 32-byte Noise public key, last used address and last connection time. Writes a caller-chosen JSON file inside the user profile atomically, decodes tolerantly, is bounded to 64 entries, supports rename, forget, connection recording and key-change detection, and never stores private keys. Exposed through the iOS/Windows C ABI (`*_known_devices_*`) and Android JNI (`NativeKnownDevices`). See `docs/known-devices.md`.
- Authorized Noise transport encryption and authenticated decryption.
- Terminal `SecureSession` close behavior: malformed inbound frames or authentication failures drop transport cipher states; later operations return `SessionClosed`.
- Encrypted frame helpers that combine Noise AEAD with the bounded two-byte big-endian frame format.
- Incremental `FrameDecoder` for fragmented and coalesced byte-stream input. It buffers at most one incomplete frame and limits a feed to 64 completed frames.
- Encrypted HELLO payload codec for use inside the Noise handshake.

## Platform status

- Android: JNI + Keystore; live RFCOMM Noise XX/SAS and authenticated encrypted-frame read/write. Inbound envelopes are validated in Rust, sender-bound to the authenticated remote static key, replay-checked and synchronously routed to the Android UI.
- iOS/iPadOS: C ABI + device-only Keychain; live CoreBluetooth Noise XX/SAS and authenticated encrypted-frame read/write. Inbound envelopes are validated and routed to the SwiftUI surface.
- Windows: C ABI + .NET owner wrapper + DPAPI CurrentUser; live RFCOMM/BLE GATT Noise XX/SAS and authenticated encrypted-frame read/write with shared Rust BLE fragmentation. Inbound envelopes are validated and routed to the Windows UI. Windows implements consent-gated file send/receive over RFCOMM and fragmented BLE using the Rust file encoders and `FileTransferReceiver`.
- Android wires the Rust file encoders and `FileTransferReceiver` into its RFCOMM transport/UI. iOS uses the generic `ecosys_ios_encode_file_message`, `FileTransferReceiver` and Swift `BLEFragmentCodec` for the iPhone-to-iPhone Share-Sheet flow; `IOSNoiseCore.swift` and `IOSNoiseCoreTests` additionally cover the individual encoders and Rust BLE framing used by Windows.
- Web Bluetooth remains local discovery/staging only; it has no Noise binding or secure application-data path.

The Rust session owns schema validation, sender binding, bounded per-session replay protection and a bounded delivery-receipt ledger. Platform shells use Rust-provided text/receipt/file encoders and decode only already-validated JSON fields for presentation. Outgoing text IDs are registered only after the encrypted frame write succeeds; validated receipts mark known IDs delivered. The file encoders validate outbound offers and Base64-encode raw chunk bytes through the same validator used for inbound messages; the file receiver validates offers, requires explicit consent and verifies chunk order, sizes and SHA-256.

## Not implemented yet

- Clipboard sharing, file-transfer resume and an explicit file-cancel message.
- Physical-device and recovery validation for Android, iOS and Windows protected identity/trust storage.
- Per-peer retry/rate limiting and platform lifecycle orchestration.
- Cross-platform pairing UX improvements; platform UI validation for the new known-device store on real devices.
- File-transfer chunk acknowledgements, explicit cancel/resume and cross-platform physical file tests.
- Fuzz targets, property tests, MITM/interoperability harness and independent cryptographic review.

Text sending is enabled only through the authorized Noise session and Rust envelope encoder. File transfer is enabled only behind the authenticated Noise session, explicit recipient consent, Rust chunk validation and SHA-256 verification of the quarantined file; Android implements this over RFCOMM and Windows over RFCOMM and fragmented BLE with the shared v1 flow, while iOS implements the Share-Sheet flow over the same Rust BLE framing. iOS and Windows share the acknowledgement flow (`file.ack`, `file.finish` → `file.complete`; the iOS receiver accepts the legacy Windows `file.complete`), while Android↔iOS is not possible (no common transport). Clipboard sharing remains disabled until both endpoints complete the same authenticated Noise session, explicit consent is captured, and negative security tests pass. This core is not
a production security certification.
