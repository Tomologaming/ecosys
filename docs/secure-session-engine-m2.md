# Secure Session Engine — M2 core slice

**Status:** Implemented in the shared Rust core. JNI, iOS C ABI and Windows C ABI bindings exist.
Only iOS currently drives a live platform Noise XX pairing handshake. No native platform's live
application-data path is connected to the authenticated frame API yet.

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
  trust data. The live RFCOMM reader/writer does not yet invoke these methods.
- iOS/iPadOS: C ABI and Swift ownership wrappers expose the same operations. Device-only Keychain
  stores the static identity and remote pins. CoreBluetooth drives Noise XX/SAS pairing, but its
  authenticated frame methods are not connected to the app-data receive/send path.
- Windows: the Windows-named C ABI forwards to the same Rust FFI state machine. A typed .NET
  wrapper owns handshake/pending/session handles, and DPAPI CurrentUser protects identity and pins.
  The live RFCOMM/GATT transport does not yet call this wrapper.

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

- Live Android RFCOMM Noise orchestration, SAS UI and authenticated framing.
- Live Windows RFCOMM/GATT Noise orchestration, SAS UI and authenticated framing.
- Authenticated application message routing, clipboard/file transfer and transfer resume.
- Physical-device interoperability validation, fuzzing and independent cryptographic review.

**No client send gate is opened by this change.** Application data remains disabled until both
endpoints complete the same authenticated Noise session and their transport adapters enforce
this API end to end.
