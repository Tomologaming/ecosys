# ADR-001: Shared Rust security core and Noise XX

- **Status:** Accepted and partially implemented
- **Date:** 2026-11-30
- **Decision owners:** Ecosys project

## Context

The repository has native Bluetooth and protocol implementations in Swift, Kotlin, and C#.
Implementing cryptography independently in each platform would multiply the number of
security-sensitive implementations and increase the risk of behavioral drift.

## Decision

Use one transport-independent Rust crate (`core/`) for Noise handshake/session state,
pairing/SAS, trust authorization, encrypted frames and bounded framing. Use thin native platform
adapters for Bluetooth, UI, file access and protected secret storage.

The v1 handshake is exactly:

`Noise_XX_25519_ChaChaPoly_BLAKE2s`

Use the audited Rust `snow` crate for Noise. Platform bindings must call the same Rust state
machine rather than reimplementing cryptographic protocol logic in Swift, Kotlin or C#.

Current native bindings:
- Android: narrow JNI binding, Kotlin handle wrappers and Android Keystore AES-256-GCM wrapping.
- iOS/iPadOS: C ABI, Swift handle wrappers and device-only Apple Keychain identity/trust records.
- Windows: Windows-named C ABI forwarding to the shared Rust FFI, .NET handle wrappers and DPAPI
  CurrentUser-protected identity/trust records (in the Windows integration branch).
- Web: no Rust Noise binding yet; local discovery/staging only.

The first implementation uses Noise XX for all peers. Do not introduce the older
ECDSA-P256/ECDH-P256/AES-GCM custom handshake or silently mix its identity model with Noise
static keys. Existing P-256 display identities are legacy UI material, not Noise identities.

## Consequences

- A single Rust core and shared test vectors define security behavior across platforms.
- Each platform still needs its own native Bluetooth transport and protected secret-store adapter.
- Android and Windows have bindings and protected identity records, but their live Bluetooth
  transports do not yet drive the Noise handshake.
- iOS drives the three-message Noise XX handshake, SAS comparison and mutual encrypted
  CONFIRM_PAIR over CoreBluetooth. Its authorized SecureSession is retained, but authenticated
  application framing is not connected to the live app-data path.
- No native platform currently sends or accepts authenticated application frames. Clipboard,
  text, images and files remain disabled.
- The iOS Share Extension cannot send securely by itself; it must use the same authenticated
  session implementation as the receiving peer.
- SAS is a confirmation aid for first pairing, not a substitute for Noise authentication.

## Required follow-up milestones

1. Connect Android JNI Noise XX, bounded RFCOMM I/O, SAS UI, deadlines and pin persistence.
2. Connect Windows .NET/DPAPI Noise XX to the live RFCOMM and BLE GATT byte paths; add SAS UI.
3. Connect the Rust authenticated frame API and bounded stream decoder to the live read/write paths
   on all platforms. Application parsing is allowed only after authenticated decryption.
4. Validate iOS Keychain persistence and iOS↔iOS pairing on physical devices; validate all
   cross-platform combinations and reconnect/failure cases.
5. Complete fuzzing, dependency review and independent cryptographic review before release.

Do not enable file or share sending until both communicating endpoints pass authenticated-session
and negative security tests.
