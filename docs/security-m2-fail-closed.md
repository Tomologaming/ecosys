# M2 security migration: fail-closed transports and platform bindings

**Status snapshot (30 December 2026):** Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE use the shared Rust Noise frame API in both directions. Each platform validates decrypted `ecosys/1` envelopes, binds sender IDs to the authenticated remote static key, applies per-session replay protection and routes validated hello/text/receipt/file messages to its UI. User-initiated text messaging, automatic delivery receipts and consent-gated file transfer are integrated: Android RFCOMM and Windows RFCOMM/BLE use the shared `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow (no chunk ACK wait, cancel, resume or delivery confirmation), while iOS implements the Share-Sheet flow (`file.offer`/`ack`/`finish`/`complete`) in source (Xcode/CI passed, physical validation pending). A Windows/iOS WLAN/LAN fast path over Noise-XX-authenticated TCP on port 53318 carries the same `file.*` flow; CI passed on `a11eb3a`, physical validation and speed measurement are pending. iOS and Windows share the same BLE framing for every Noise message and are compatible over BLE (the Windows receiver sends `file.ack` and answers `file.finish` with `file.complete`; the iOS receiver accepts the legacy Windows `file.complete`), while Android has no BLE transport; clipboard remains disabled.

**Decision:** See [ADR-002](adr/ADR-002-fail-closed-legacy-transports.md).

## Result

Native clients and the browser bridge distinguish Bluetooth transport from an authenticated
Ecosys session. A successful RFCOMM socket, GATT subscription or BLE connection is not a trusted
peer and does not permit application messages. There is no plaintext fallback.

| Platform | Discovery / connection | Noise binding and key storage | Live Noise handshake | App data |
|---|---|---|---|---|
| Android | RFCOMM | JNI + Android Keystore | Implemented | Validated receive routing plus encrypted text send and automatic delivery receipts; clipboard/files disabled |
| Windows | RFCOMM + BLE GATT | C ABI + .NET wrapper + DPAPI CurrentUser | Implemented | Validated receive routing plus encrypted text send and automatic delivery receipts; clipboard/files disabled |
| iOS/iPadOS | CoreBluetooth central/peripheral | Swift C ABI + device-only Keychain | Implemented | Validated hello/text/receipt/file routing; encrypted text, automatic receipts and iPhone-to-iPhone Share-Sheet file transfer implemented in source (Xcode/CI passed, physical validation pending); WLAN/LAN fast path in source (physical validation and speed measurement pending) |
| Web | Web Bluetooth GATT | None | Not implemented | Blocked |

The Windows P-256 DeviceIdentity remains legacy display identity material. It is not the Noise
static key, does not authenticate peers and must not be used by the new session coordinator.

## Security state model

The intended state progression is:

disconnected → transport_connected → handshaking → pairing_pending → authorization_granted → authenticated

The authenticated Noise state alone does not open the app-data gate: each client must also mark both encrypted frame directions ready. The native clients do so only after authorization and then pass application frames through Rust decrypt/validate operations before UI dispatch. User-initiated text sending, automatic receipts and consent-gated file transfer are implemented as described below; clipboard remains disabled.

The state gate is a guardrail, not a cryptographic primitive. Local connection history and legacy
approval flags do not replace a Noise static-key pin. For a known peer, the remote Noise key must
match the stored pin. For a new peer, both sides must explicitly approve the same SAS and complete
encrypted mutual CONFIRM_PAIR.

## Platform binding boundaries

- Android: JNI owns the Rust handles; Android Keystore wraps the long-term X25519 private key and
  authenticates the trust-pin record. The RFCOMM driver exchanges bounded two-byte-length-prefixed
  Noise messages, displays the SAS for new peers and requires encrypted mutual confirmation.
  The retained secure session drives authenticated RFCOMM frame I/O, validated message routing
  and consent-gated file transfer.
- iOS: Swift owns the C-ABI handles; Keychain stores the static keypair and device-only remote
  pins. The implementation does not claim Secure Enclave non-exportability. The BLE path uses
  authenticated frame I/O, `BLEFragmentCodec` transport framing and the Share-Sheet file
  coordinator.
- Windows: the Windows C ABI forwards to the same Rust FFI implementation; .NET owns each opaque
  handle, and DPAPI CurrentUser protects the identity and trust-pin records. The Windows Bluetooth transport now drives the Rust binding through RFCOMM and BLE GATT. The app-frame reader/writer validates and routes supported messages; outbound text and receipt frames use the same Rust Noise session.

## Removed insecure assumptions

- A Bluetooth name, address, service UUID or transport connection is not peer identity.
- A previous local “trust” / confirmation toggle is not a Noise public-key pin.
- Clipboard consent is not a substitute for confidentiality or integrity.
- ECS1 framing is transport framing, not encryption.
- A plaintext HELLO is not permitted as a compatibility handshake.
- No platform should automatically fall back to plaintext if the secure session fails.

## Remaining integration and validation gates

1. Validate Android's RFCOMM Noise XX/SAS flow on physical devices and against the other native platforms.
2. Validate Windows RFCOMM and BLE GATT Noise pairing on physical devices and against Android/iOS.
3. Add cross-platform text/receipt interoperability tests, negative tests, reconnect tests and physical-device pairing validation for iOS, Android and Windows.
4. Add explicit per-peer consent and end-to-end verification before enabling clipboard/file or Web/Share Extension sending.

## Validation status

PR #96's Rust session/framing core passed CI. PR #97's iOS Rust/Swift/Keychain integration passed
the iOS, Android and Windows build workflows at that revision. PR #98's corrected iOS build passed pull-request CI. PR #99's Windows CI passed the Rust tests,
native DLL build/package, .NET build, real ABI/DPAPI pairing self-test and publish checks; Android
and iOS workflows also passed for that PR head. PR #100's Android workflow passed on implementation commit `adc4dcd`: Rust core tests, Android native builds for all configured ABIs, debug APK build, JVM tests and native-library packaging all succeeded. PR #101's Windows CI passed on commit `9a1d7df`: all 20 Rust core tests, the Windows Rust DLL build, .NET application build, native ABI/DPAPI pairing self-test, publish verification and ZIP artifact upload succeeded. The iOS workflow for this PR is queued; no iOS application code is changed.

This is an implementation foundation, not a production security certification. Physical hardware
tests, fuzzing, independent cryptographic review and the full cross-platform interoperability matrix
remain mandatory before release.
