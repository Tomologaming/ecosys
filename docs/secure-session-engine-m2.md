# Secure Session Engine — M2 core slice

**Status (4 December 2026):** Implemented in the shared Rust core and integrated into Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE. All three platforms decrypt and validate `ecosys/1` messages, enforce authenticated sender binding/replay protection and route validated hello/text/receipt messages to their UI.

## Scope delivered

- SecureSession owns optional Noise transport state and exposes an explicit active/closed state.
- Authenticated decrypt failures and malformed inbound encrypted frames permanently close the
  session and drop its Noise transport cipher states. Later reads/writes fail with SessionClosed.
- Session plaintext output buffers use Zeroizing<Vec<u8>> and are cleared after copying the
  authenticated result to the caller.
- encrypt_frame and decrypt_frame compose Noise AEAD with the two-byte big-endian bounded
  frame format.
- FrameDecoder incrementally accepts fragmented stream input and coalesced frames. It retains
  at most one bounded incomplete frame and returns opaque frame payloads only.
- One decoder feed is limited to 64 complete frames. Invalid/zero lengths and over-limit batches
  reset the decoder and fail closed.

## Platform bindings

- Android: JNI exposes identity generation, Noise XX, SAS, encrypted mutual pairing confirmation,
  pinned-key authorization and encrypted frame operations. Android Keystore protects identity and
  trust data. The live RFCOMM reader/writer invokes the Rust frame API and message validator before its synchronous UI callback.
- iOS/iPadOS: C ABI and Swift ownership wrappers expose the same operations. Device-only Keychain
  stores the static identity and remote pins. CoreBluetooth drives Noise XX/SAS pairing and authenticated frame read/write; the receive path validates and routes supported messages before returning.
- Windows: the Windows-named C ABI forwards to the same Rust FFI state machine. A typed .NET
  wrapper owns handshake/pending/session handles, and DPAPI CurrentUser protects identity and pins.
  The live RFCOMM/GATT transport calls this wrapper for authenticated frame read/write and message validation.

## Security boundary

The decoder does not parse application messages and does not make a peer trusted. Its output is
ciphertext only. The caller must pass each frame to an authorized SecureSession, and application
parsing must happen only after decrypt_frame succeeds.

The existing Noise XX handshake, SAS comparison, encrypted mutual CONFIRM_PAIR and trust-store
authorization remain prerequisites for constructing a SecureSession. A Bluetooth connection,
a frame boundary or a successful build is not authentication.

## Tests added

- Fragmented length-prefix and payload reassembly.
- Multiple coalesced frames in one input.
- Zero-length frame rejection and decoder reset.
- Bounded frame batch enforcement.
- Encrypted frame round-trip through Noise.
- Terminal session closure after ciphertext tampering.
- Terminal session closure after malformed inbound frame.

## Still out of scope

- Clipboard/file transfer, explicit per-peer consent and transfer resume.
- Physical-device interoperability validation, fuzzing and independent cryptographic review.

**Current status (30 December 2026):** User-initiated text sending and automatic delivery receipts are integrated on Android, Windows and iOS. The shared Rust session owns the bounded receipt ledger; a receipt only updates a known outgoing ID after the envelope has passed authentication, sender binding, schema validation and replay protection. Consent-gated file transfer is implemented on Android (RFCOMM) and Windows (RFCOMM/BLE) using the Rust file encoders and `FileTransferReceiver` with the `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow (no chunk ACK, cancel or resume). iOS implements the Share-Sheet flow (`file.offer`/`ack`/`finish`/`complete`, shared Rust BLE framing for every Noise message, Live Activity) in source; Windows shares that BLE framing and the ack/finish flow with iOS (Windows receiver sends `file.ack` and answers `file.finish`; the iOS receiver accepts the legacy Windows `file.complete`), while Android (RFCOMM only) has no common transport with iOS. Xcode/CI passed; physical validation remains pending. The Windows/iOS WLAN/LAN fast path (LocalSend-inspired, no LocalSend code; HTTP-style discovery and Noise-XX-authenticated TCP on port 53318) is implemented in source with green CI `build`/`build-ios` on commit `a11eb3a`; physical validation and speed measurement are pending. Clipboard remains disabled.
