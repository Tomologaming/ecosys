# Android Rust Noise integration

## Delivered in this slice

- `core` builds as both a Rust library and an Android-loadable `cdylib`.
- `core/src/android_jni.rs` exposes a deliberately narrow JNI boundary for:
  - generating a static Noise identity;
  - creating and advancing Noise XX initiator/responder handshakes;
  - completing the handshake and reading the remote static key/SAS;
  - sending and receiving encrypted mutual `CONFIRM_PAIR`;
  - authorizing against an exact list of pinned remote Noise public keys;
  - encrypting and authenticating application messages.
- Kotlin `NativeNoise` wrappers own opaque native handles and consume/free them exactly once.
- Android wraps the 32-byte static Noise private key with an Android Keystore AES-256-GCM key. The encrypted envelope and public key are stored in app-private preferences. The remote static-key pin list is also AES-GCM authenticated.
- Private-key plaintext is only unwrapped on demand and zeroed after the caller's handshake operation. An incomplete/corrupt identity record is a hard error; the app never silently generates a replacement identity.
- Pull-request CI builds `libecosys_core.so` for `arm64-v8a`, `armeabi-v7a` and `x86_64`, runs host Rust tests, packages the native libraries and runs Android JVM tests.

## Deliberately not enabled yet

This is a binding and protected-identity milestone, **not an end-to-end secure connection**:

- `BluetoothTransport` still discards incoming bytes and exposes no plaintext send path.
- The new JNI handshake methods are not yet driven by the RFCOMM reader/writer.
- There is no authenticated length-prefixed frame reader/writer in the Android transport.
- The app does not yet show the SAS confirmation screen or promote a peer to `AUTHENTICATED`.
- No application payload (clipboard, file, text or image) is sent.
- Windows does not yet have a .NET binding or a protected Noise key store, so cross-platform handshakes cannot complete.
- iOS remains transport-only.

The Android gate must remain closed until the complete three-message Noise XX exchange, exact pinned-key comparison or explicit two-sided SAS confirmation, durable trust persistence, and authenticated transport framing are all wired together. A successful JNI call or a generated identity is not session authentication.

## Key handling and trust ordering

1. Generate the 32-byte static Noise keypair in Rust.
2. Wrap the private key using the non-exportable Android Keystore AES-GCM key.
3. Persist the public key and wrapped private-key envelope atomically using `commit()`.
4. For a handshake, unwrap only for the native constructor call, then clear the Kotlin byte array; the JNI boundary also zeroizes its copied key buffer.
5. For a new peer, require both encrypted pairing confirmations. Authorize the native pending session, read its authenticated remote static public key, persist that pin in the AES-GCM protected trust store, and only then may a future transport coordinator open the UI/data gate.
6. For a known peer, supply the stored pinned-key list to the Rust trust store. The Noise handshake must reveal the same remote static public key before the session is accepted.

If the Android Keystore wrapping key disappears while app-private records remain, decryption fails closed. Do not silently rotate or replace the Noise identity.
