# M2 security migration: fail-closed transports and platform bindings

**Status snapshot:** The Rust M2 Secure Session Engine, Android JNI/Keystore binding and live Android RFCOMM Noise XX/SAS
pairing flow, iOS Swift/Keychain binding and live iOS CoreBluetooth Noise XX/SAS handshake are
merged or proposed in the current integration PR. The Windows Rust C ABI/.NET binding and DPAPI identity/trust store are merged. The Windows live
RFCOMM and BLE GATT Noise pairing integration is implemented in PR #101; authenticated application
frame integration on every platform remains outstanding.

**Decision:** See [ADR-002](adr/ADR-002-fail-closed-legacy-transports.md).

## Result

Native clients and the browser bridge distinguish Bluetooth transport from an authenticated
Ecosys session. A successful RFCOMM socket, GATT subscription or BLE connection is not a trusted
peer and does not permit application messages. There is no plaintext fallback.

| Platform | Discovery / connection | Noise binding and key storage | Live Noise handshake | App data |
|---|---|---|---|---|
| Android | RFCOMM | JNI + Android Keystore | Implemented; physical validation pending | Blocked |
| Windows | RFCOMM + BLE GATT | C ABI + .NET wrapper + DPAPI CurrentUser | Implemented in PR #101; physical validation pending | Blocked |
| iOS/iPadOS | CoreBluetooth central/peripheral | Swift C ABI + device-only Keychain | Implemented; physical validation pending | Blocked |
| Web | Web Bluetooth GATT | None | Not implemented | Blocked |

The Windows P-256 DeviceIdentity remains legacy display identity material. It is not the Noise
static key, does not authenticate peers and must not be used by the new session coordinator.

## Security state model

The intended state progression is:

disconnected → transport_connected → handshaking → pairing_pending → authorization_granted → authenticated

The authenticated Noise state alone does not open the app-data gate: each client must also mark
both encrypted frame directions ready. Only then may app data flow, and only through the Rust
SecureSession encrypted-frame API. Android can complete Noise XX, first-time SAS approval, encrypted mutual confirmation and pinned-key reconnect checks over RFCOMM; it deliberately remains at authorization_granted until encrypted app-frame loops are connected. Windows now drives Noise XX, SAS approval, encrypted mutual confirmation and pinned-key reconnect checks through its RFCOMM client and BLE GATT central/peripheral paths. It retains the authenticated Rust session but keeps `CanExchangeApplicationData` false until both encrypted frame directions are connected. iOS can
complete Noise XX, SAS and encrypted mutual pairing confirmation through its live CoreBluetooth
callbacks, but the authenticated session is not yet used by the BLE app-data read/write path.

The state gate is a guardrail, not a cryptographic primitive. Local connection history and legacy
approval flags do not replace a Noise static-key pin. For a known peer, the remote Noise key must
match the stored pin. For a new peer, both sides must explicitly approve the same SAS and complete
encrypted mutual CONFIRM_PAIR.

## Platform binding boundaries

- Android: JNI owns the Rust handles; Android Keystore wraps the long-term X25519 private key and
  authenticates the trust-pin record. The RFCOMM driver exchanges bounded two-byte-length-prefixed
  Noise messages, displays the SAS for new peers and requires encrypted mutual confirmation. The
  retained secure session is not yet connected to an application-frame reader/writer.
- iOS: Swift owns the C-ABI handles; Keychain stores the static keypair and device-only remote
  pins. The implementation does not claim Secure Enclave non-exportability.
- Windows: the Windows C ABI forwards to the same Rust FFI implementation; .NET owns each opaque
  handle, and DPAPI CurrentUser protects the identity and trust-pin records. The Windows Bluetooth transport now drives the Rust binding through RFCOMM and BLE GATT. The app-frame reader/writer remains intentionally disconnected.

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
3. Add a bounded transport frame reader/writer on every platform and feed only complete frames to
   the Rust encrypted-frame API.
4. Parse application messages only after authenticated decryption succeeds.
5. Add cross-platform test vectors, negative tests, reconnect tests and physical-device pairing
   validation for iOS, Android and Windows.
6. Enable text/clipboard/file sending and Web/Share Extension sending only after the authenticated
   frame API is used by both endpoints and the full send/receive gate is covered by tests.

## Validation status

PR #96's Rust session/framing core passed CI. PR #97's iOS Rust/Swift/Keychain integration passed
the iOS, Android and Windows build workflows at that revision. PR #98's corrected iOS build passed pull-request CI. PR #99's Windows CI passed the Rust tests,
native DLL build/package, .NET build, real ABI/DPAPI pairing self-test and publish checks; Android
and iOS workflows also passed for that PR head. PR #100's Android workflow passed on implementation commit `adc4dcd`: Rust core tests, Android native builds for all configured ABIs, debug APK build, JVM tests and native-library packaging all succeeded. PR #101's Windows CI passed on commit `9a1d7df`: all 20 Rust core tests, the Windows Rust DLL build, .NET application build, native ABI/DPAPI pairing self-test, publish verification and ZIP artifact upload succeeded. The iOS workflow for this PR is queued; no iOS application code is changed.

This is an implementation foundation, not a production security certification. Physical hardware
tests, fuzzing, independent cryptographic review and the full cross-platform interoperability matrix
remain mandatory before release.
