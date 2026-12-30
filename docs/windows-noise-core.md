# Windows Rust Noise integration

**Current status (30 December 2026):** Windows RFCOMM and BLE GATT use the live Rust Noise frame API in both directions, with shared Rust BLE fragmentation for authenticated application frames. A LocalSend-inspired WLAN/LAN fast path (no LocalSend code) runs a TCP listener on port 53318, an HTTP-style discovery probe and a Noise-XX-authenticated TCP stream with the same file protocol; WLAN entries are listed first with a WLAN icon, Settings has a `WLAN-Einstellungen` button, physical adapters are preferred for subnet discovery, and the `DeviceRow.PositionButton` crash on the first scan result is fixed. CI `build` passed on commit `a11eb3a`; physical LAN validation and speed measurement are pending. The coordinator validates `ecosys/1`, binds sender IDs to the authenticated remote static key and applies replay protection before forwarding validated hello/text/receipt/file messages to the UI. User-initiated encrypted text sending and automatic delivery receipts are integrated. Consent-gated file transfer is implemented in both directions over RFCOMM and fragmented BLE (see below); clipboard sharing remains disabled.

## Delivered in this branch

- core/src/windows_ffi.rs exposes a Windows-named C ABI that forwards into the same Rust Noise
  state machine and ownership implementation as the iOS C ABI. The protocol is not reimplemented
  in C#.
- windows/Ecosys.Windows/Security/NativeNoise.cs provides typed managed owners for Noise
  handshake, pending pairing and authenticated session handles. Buffers returned by Rust are
  copied and always released through the Rust zeroizing buffer-free function.
- windows/Ecosys.Windows/Security/NoiseIdentityStore.cs protects the 32-byte X25519 Noise
  private key and the remote static-key pin list with DPAPI CurrentUser. The private key is
  unprotected only for the synchronous native handshake-construction callback and the temporary
  byte array is zeroized afterward.
- The identity file is written atomically. A companion presence marker detects deletion of the
  identity record while the marker remains; corrupt or missing protected records fail closed
  rather than silently rotating the key.
- The Windows application initializes the Rust ABI and protected identity at startup, then configures a shared Noise pairing coordinator for the live Bluetooth transports.
- PR #99 Windows CI passed on 3 December 2026: all 20 Rust core tests passed, the Windows
  ecosys_core.dll built and was copied beside the .NET app, the .NET application compiled, and
  the native ABI/DPAPI self-test passed. The workflow also published the client, verified the
  DLL in publish output and uploaded the Windows ZIP artifact.

## Managed ABI lifecycle

1. Load ecosys_core.dll and verify ABI version 1.
2. Load or create the identity through NoiseIdentityStore. Persist the DPAPI-protected record
   before discarding the generated private key.
3. For an RFCOMM/GATT role, create a Rust-backed initiator or responder handshake from the
   identity's private key inside WithPrivateKey. The callback is synchronous and the private
   byte array is wiped after it returns.
4. Exchange the three Noise XX messages with empty handshake payloads. Application HELLO/text/file
   content must not be inserted into the handshake.
5. Read the derived SAS. A first-time peer requires explicit local approval and an encrypted
   CONFIRM_PAIR from the remote side. Known-peer authorization must use the exact saved Noise
   static-key pin.
6. Use `NoisePendingSession.Authorize(NoiseIdentityStore)` for the integrated path. It reads the
   DPAPI pin list, asks Rust to authorize the peer, persists the authenticated remote static key,
   and closes the new Rust session if persistence fails. Do not separately open a data gate before
   this operation returns.
7. Use the Rust encrypted-frame API and bounded stream frame decoder before application parsing.

## Live transport pairing in PR #101

- The RFCOMM client starts the Noise XX initiator and exchanges bounded two-byte big-endian length-prefixed messages with Android's RFCOMM service. The reader handles fragmented stream reads and rejects empty/invalid lengths.
- The BLE GATT central starts as Noise initiator after RX notifications are enabled. The BLE GATT peripheral starts as responder when its single supported central subscribes. Every BLE Noise message (handshake control messages and encrypted application frames) is split into ordered packets by the shared Rust BLE framing (`core/src/ble_fragment.rs`, kinds `0x01`..`0x04`, the same framing as iOS) and reassembled before handshake processing or decryption; there is no raw handshake fallback. The GATT client prefers Write Without Response when the peer characteristic supports it and the GATT server accepts batched writes. Scanning also runs an active BLE advertisement watcher (Ecosys service UUID or local name `Ecosys`) and connects to unpaired advertisers by Bluetooth address (`ble:<12 hex>`).
- Both roles exchange the three Noise XX messages with empty payloads. First-time peers display the Rust-derived SAS in a cancellable approval dialog and require explicit local confirmation. Known peers require the saved Noise static-key pin. Both sides exchange encrypted mutual `CONFIRM_PAIR` before the DPAPI pin store is updated and the Rust session is retained.
- Handshake and pairing attempts have a 90-second deadline. Rejection, malformed messages, I/O failure, cancellation and disconnect close native handles and reset the session gate.
- The BLE GATT server reads the subscribing client's rate-limit key null-safe (`GattSubscribedClient.Session?.DeviceId?.Id`); if the session or device id is unavailable while the link settles, only the rate limit is skipped and the Noise session still runs. A failure inside the subscribed-clients callback clears `activeGattClient`/`gattServerSessionActive` and aborts the coordinator, and `OnGattServerWriteRequested` gets and completes its deferral inside the guarded block so an async-void WinRT callback cannot throw into the UI thread. The unhandled-exception dialog also shows the exception type and top stack frame; the full trace stays in `%LOCALAPPDATA%\Ecosys\crash.log`.
- The Windows transport now routes post-pairing RFCOMM and BLE GATT messages through `NoisePairingCoordinator` into Rust `decrypt_frame`; plaintext is exposed only through a synchronous `SecurePayloadReceived` callback and zeroed when that callback returns. `SendSecurePayloadAsync` encrypts with Rust `encrypt_frame` and sends through the active RFCOMM/GATT path. The data gate opens only after mutual Noise authorization and the live receive/send paths are installed. Every BLE Noise message is split into ordered transport-only packets using the shared Rust framing (`core/src/ble_fragment.rs`, max packet size clamped from `GattSession.MaxPduSize`/negotiated limit, reassembly before handshake processing or `decryptFrame`), including the handshake control messages. The legacy string/plaintext `SendAsync` remains disabled. User text envelopes are generated by the shared Rust encoder, and the per-session receipt ledger records only successfully written outgoing IDs.
- Cross-platform physical-device handshake and application transfer tests are not complete.

## DPAPI and identity caveats

DPAPI CurrentUser binds the protected data to the Windows user profile. The saved X25519 private
key is protected at rest but is decrypted briefly into process memory when constructing a Noise
handshake. This is not a TPM or Secure Enclave non-exportability claim. The presence marker catches
an accidentally removed identity file while the marker remains; a complete manual deletion of the
entire Ecosys security folder cannot be distinguished from a genuinely first launch using DPAPI
alone. Back up or preserve the protected identity folder if long-term peer pins must survive
reinstalls.

The Windows legacy DeviceIdentity P-256 key remains display/legacy material and is not used as
the Noise identity.

PR #101's Windows CI passed on 3 December 2026: 20 Rust core tests, Windows DLL build, .NET application build, native ABI/DPAPI pairing self-test, publish verification and ZIP artifact upload. This is an integration foundation, not a production security certification. Physical-device pairing, interop tests, fuzzing and independent cryptographic review are required.

## Consent-gated file transfer (Windows)

**Status (28 December 2026):** Windows sends and receives files over the authenticated Noise session on RFCOMM and fragmented BLE, using the shared Rust protocol encoders and the shared Rust `FileTransferReceiver` state machine. Android (RFCOMM) uses the same `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow, so Windows and Android are wire-compatible, but physical cross-platform file transfer remains untested. iOS implements the Share-Sheet flow (`file.offer`/`ack`/`finish`/`complete`) over the same BLE framing as Windows; the Windows receiver sends per-chunk `file.ack` and answers `file.finish` with `file.complete`, and the iOS receiver accepts the legacy Windows `file.complete`, so iOS↔Windows BLE file transfer is implemented in source. Android↔iOS is not possible (no common transport). Clipboard sharing remains disabled everywhere.

- Shared core: `core/src/message.rs` provides validated encoders for `file.start`, `file.accept`, `file.reject`, `file.chunk` (standard RFC 4648 Base64 of raw bytes) and `file.complete`. Each encoder reuses the inbound validator, so outbound and inbound schemas cannot drift. `ios_ffi.rs` exports them as `ecosys_ios_encode_file_*`; `windows_ffi.rs` exports `ecosys_windows_encode_file_*` and forwards the existing `ecosys_ios_file_receiver_*` state machine as `ecosys_windows_file_receiver_*`. `ios/NativeCore/include/ecosys_core.h` declares the individual encoders, receiver, generic `file.*` encoder and Rust BLE fragmentation functions; iOS uses the generic encoder and Swift BLE framing for its Share-Sheet flow, while `IOSNoiseCoreTests` covers the shared Rust BLE/file FFI helpers; `android_jni.rs` exports the file encoders and receiver to Kotlin.
- `NativeNoise.cs` adds typed wrappers for the five encoders and a `FileReceiverHandle` that owns the Rust consent-gated receiver handle (accept, next-chunk validation, finish, free).
- Incoming flow: `file.start` is shown in a themed `FileOfferDialog` (Accept/Reject; Enter rejects by default). Nothing is written before explicit consent. After acceptance, the Windows adapter creates a private quarantine file under `%LOCALAPPDATA%\Ecosys\Quarantine\<random>.part`, calls the Rust receiver for every chunk before writing it, and sends `file.reject` for declined or unsupported offers. `file.complete` must match the offered SHA-256; then Rust `finish()` verifies the exact byte count and digest, and only then the file is moved to `%USERPROFILE%\Downloads\Ecosys` under a sanitised, non-colliding local name. Rejection, a protocol violation, invalid Base64, a failed digest, a write error or disconnect deletes the partial file; nothing is opened automatically.
- Outgoing flow: `Datei auswählen` opens a normal Windows file picker. The sender hashes the opened file (max 100 MB) and sends `file.start` with a fresh transfer id. It reads 32 KiB chunks only after `file.accept`; after the last chunk it sends `file.complete`. Progress and percentage are calculated only from successfully written chunks. Protocol v1 has no per-chunk acknowledgement and no confirmation after `file.complete`, so the UI says "gesendet" and never claims delivery.
- Rules: at most one active incoming and one active outgoing transfer per session; chunks are strictly sequential 32 KiB slices (empty files use zero chunks); file names from peers are never used as paths. `FileTransferRules.cs` mirrors the bounded limits for local checks and strict canonical Base64 decoding. One 32 KiB chunk becomes a roughly 44 KiB envelope, which works over RFCOMM and over BLE through the shared Rust fragmentation layer (slow compared with RFCOMM). Resume and an explicit cancel message are not part of v1; disconnect aborts and cleans up both sides.
- UI: the Dateien page now has real send and receive cards with honest states, a determinate progress bar driven by actual bytes, the saved path after a verified receive, and updated channel/settings rows. Clipboard stays marked as unavailable.

### Cross-platform wiring (Android and iOS)

- Android: `NativeNoise.kt` wraps the JNI file encoders and consent-gated `FileReceiver`. `FileTransferRules.kt` mirrors bounded offer/name/Base64 checks, and `FileTransferManager.kt` handles streaming SHA-256 preparation, consent, quarantine (`filesDir/quarantine`), Rust chunk validation, verification and publication under the app-specific `Download/Ecosys` folder. `MainActivity` adds the Dateien card, SAF picker, consent dialog and file message routing; `FileTransferRulesTest.kt` covers the pure rules. `BluetoothTransport.sendSecurePayload` now encrypts, registers receipts and writes under one lock so Noise nonce order matches RFCOMM wire order.
- iOS: the live iPhone-to-iPhone Share-Sheet transfer is implemented by `ShareTransferCoordinator`, `IOSFileTransferProtocol.swift`, `IOSFileTransferState.swift`, `IOSFileTransfer.swift`, `BLEFragmentCodec` and `TransferView` (see `docs/ios-share-sheet-file-transfer.md`). `IOSNoiseCore.swift` additionally wraps the shared Rust BLE writer/reassembler (`ecosys_ios_ble_*`) and individual file encoders for `IOSNoiseCoreTests`; those wrappers are not used by the live iOS transport. `ContentView` includes the Share-Sheet transfer UI instead of the earlier Dateien importer.
- Windows ↔ Android: `file.reject` handling, quarantine cleanup, safe local names and SHA-256 verification are implemented to match the shared rules; physical Windows ↔ Android file transfer tests remain outstanding. iOS ↔ Windows BLE file transfer uses the shared BLE framing and the acknowledgement/finish flow described above; physical device tests remain outstanding.

### Verification status (28 December 2026)

- `cargo test --manifest-path core/Cargo.toml`: 53 tests passed on Linux, including BLE fragmentation, encoder/Base64, Android JNI helper and shared FFI receiver/encoder tests.
- `dotnet build windows/Ecosys.SelfTest/Ecosys.SelfTest.csproj -c Release -p:EnableWindowsTargeting=true`: 0 warnings, 0 errors on Linux cross-targeting (also builds `Ecosys.Windows`).
- Swift and Kotlin sources were not compiled or run locally because this Linux workspace has no Xcode/Swift or Android SDK/Java toolchain; the new Swift and JUnit tests need macOS/Android CI.
- Not verified here: running the WinForms UI, rebuilding `ecosys_core.dll` for Windows locally, executing the self-test section in `windows/Ecosys.SelfTest`, real Bluetooth RFCOMM/BLE transfer between devices, and cross-platform physical file tests.
