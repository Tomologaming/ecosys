# Windows Rust Noise integration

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
- The Windows application initializes the Rust ABI and protected identity at startup and reports
  whether that foundation is available. This does not start a Bluetooth handshake.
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

## Explicitly not delivered yet

- BluetoothTransport does not call NativeNoise. The RFCOMM and BLE GATT byte readers still discard
  inbound application bytes, and the send method continues to reject all application data.
- There is no live Windows Noise handshake timeout/cancel/reconnect coordinator.
- No Windows SAS comparison/approval/rejection dialog is wired to the Rust pending session.
- The encrypted-frame functions are exposed to .NET but are not used by the live transport.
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

This is an integration foundation, not a production security certification. Windows build/CI,
physical-device pairing, interop tests, fuzzing and independent cryptographic review are required.
