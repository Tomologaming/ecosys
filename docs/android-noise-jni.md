# Android Rust Noise integration

## Delivered

- core builds as both a Rust library and an Android-loadable cdylib.
- core/src/android_jni.rs exposes a narrow JNI boundary for:
  - generating a static Noise identity;
  - creating and advancing Noise XX initiator/responder handshakes;
  - completing the handshake and reading the remote static key/SAS;
  - sending and receiving encrypted mutual CONFIRM_PAIR;
  - authorizing against pinned remote Noise public keys;
  - encrypting and authenticating application frames through Rust `encrypt_frame`/`decrypt_frame` JNI calls;
  - encoding file-transfer messages and driving the consent-gated Rust `FileTransferReceiver` state machine.
- Kotlin NativeNoise wrappers own opaque native handles and consume/free them exactly once.
- Android wraps the 32-byte static Noise private key with an Android Keystore AES-256-GCM key.
  The remote static-key pin list is also AES-GCM authenticated.
- Private-key plaintext is unwrapped only for the native operation and cleared afterward. Incomplete
  or corrupt records are hard errors; the app never silently generates a replacement identity.
- Pull-request CI builds libecosys_core.so for arm64-v8a, armeabi-v7a and x86_64, runs Rust tests,
  packages the native libraries and runs Android JVM tests.

## Live transport status

The Rust/JNI calls are now driven by the live RFCOMM connection. The initiator/responder exchange
uses the three Noise XX messages with empty handshake payloads and a bounded two-byte big-endian
length envelope. First-time peers display the Rust-derived SAS and require explicit local approval;
both peers then exchange encrypted mutual `CONFIRM_PAIR`. Reconnects require the remote static key
to match a stored pin and complete encrypted mutual confirmation. Handshake timeout, rejection,
malformed lengths and disconnects close the in-memory handshake/session state.

The live Android RFCOMM path now uses the shared Rust frame API in both directions. Each encrypted Rust frame is wrapped in a bounded outer two-byte RFCOMM stream envelope; the reader authenticates/decrypts with `decrypt_frame` before invoking the plaintext callback, and the writer uses `encrypt_frame` before sending. The app-data gate has a second readiness condition and opens only after the authorized session and both RFCOMM directions are installed. Legacy `EcosysMessage` sends remain rejected. The reader now validates the `ecosys/1` envelope in Rust, binds the sender to the authenticated remote Noise key, applies replay protection and routes validated hello/text/receipt/file events into the Android UI. Outbound text and consent-gated file sending are implemented; clipboard and images remain disabled.

The Android RFCOMM encrypted-frame channel is available for opaque protocol payloads. Receive-side text display and file offers/chunks are implemented after Rust validation and authenticated sender binding. Outbound text and consent-gated file transfer are implemented: text uses the Rust encoder and receipt ledger; file transfer uses `FileTransferManager` (SAF picker, consent dialog, private quarantine, Rust chunk validation, SHA-256/byte-count verification and publication under the app-specific `Download/Ecosys` folder). Clipboard and images remain disabled.

## Other platform status

- iOS has moved beyond the earlier transport-only stage: the Swift C-ABI/Keychain integration,
  live CoreBluetooth Noise XX/SAS pairing, authenticated frame I/O, text/receipt handling and
  iPhone-to-iPhone Share-Sheet file transfer and a Windows/iOS WLAN/LAN fast path are implemented
  in source. Xcode/CI passed (including `build-ios` on commit `a11eb3a`); physical iPhone/iPad
  validation and WLAN speed measurement remain pending; mixed iOS-to-Android/Windows file
  transfer is not yet unified.
- Windows now has a Rust C ABI, a .NET owner wrapper and DPAPI CurrentUser identity/trust storage.
  Its live RFCOMM/GATT handshake and authenticated frame/message receive path are connected; validated events are routed to the Windows UI.
- Web Bluetooth remains local discovery/staging only.

## Required Android integration order

1. Load or create the Noise identity through NoiseIdentityStore; never reuse the legacy P-256
   display identity as a Noise identity.
2. Start the Rust Noise initiator/responder according to the RFCOMM connection role.
3. Exchange exactly the three Noise XX handshake messages over a bounded byte-stream protocol.
   Handshake payloads remain empty; do not put a plaintext HELLO or app message in them.
4. For a first pairing, compare the Rust-derived SAS locally and require explicit approval on both
   devices, followed by encrypted mutual CONFIRM_PAIR. For a known peer, require the exact
   pinned static key and proof of possession.
5. Persist a newly authorized remote static key in the Keystore-protected trust store before
   promoting the UI/data gate.
6. Only after transport framing and authenticated frame read/write loops are connected may app
   messages be parsed. Malformed lengths, authentication failures, timeouts and disconnects must
   close the in-memory session and keep the gate closed.

A generated identity, JNI method call, Bluetooth socket or successful CI build is not peer
authentication.
