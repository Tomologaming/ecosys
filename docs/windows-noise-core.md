# Windows Rust Noise integration

**Current status (4 December 2026):** Windows RFCOMM and BLE GATT now use the live Rust Noise frame API in both directions. The coordinator validates `ecosys/1`, binds sender IDs to the authenticated remote static key and applies replay protection before forwarding validated hello/text/receipt messages to the UI. User-initiated encrypted text sending and automatic delivery receipts are integrated; clipboard and file transfer remain disabled.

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
- The BLE GATT central starts as Noise initiator after RX notifications are enabled. The BLE GATT peripheral starts as responder when its single supported central subscribes. GATT writes and notifications carry one complete Noise message, matching the iOS CoreBluetooth control-message contract.
- Both roles exchange the three Noise XX messages with empty payloads. First-time peers display the Rust-derived SAS in a cancellable approval dialog and require explicit local confirmation. Known peers require the saved Noise static-key pin. Both sides exchange encrypted mutual `CONFIRM_PAIR` before the DPAPI pin store is updated and the Rust session is retained.
- Handshake and pairing attempts have a 90-second deadline. Rejection, malformed messages, I/O failure, cancellation and disconnect close native handles and reset the session gate.
- The Windows transport now routes post-pairing RFCOMM and BLE GATT messages through `NoisePairingCoordinator` into Rust `decrypt_frame`; plaintext is exposed only through a synchronous `SecurePayloadReceived` callback and zeroed when that callback returns. `SendSecurePayloadAsync` encrypts with Rust `encrypt_frame` and sends through the active RFCOMM/GATT path. The data gate opens only after mutual Noise authorization and the live receive/send paths are installed. BLE values are capped at 512 bytes per ATT operation; larger application payloads are rejected before encryption until a validated fragmentation protocol exists. The legacy string/plaintext `SendAsync` remains disabled. User text envelopes are generated by the shared Rust encoder, and the per-session receipt ledger records only successfully written outgoing IDs.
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
