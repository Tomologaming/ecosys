# iOS Rust Noise Core Integration

**Scope:** iOS/iPadOS Swift binding and protected identity/trust persistence.
**Status:** Rust/Swift bridge, device-only Keychain identity/trust storage and live CoreBluetooth Noise XX/SAS pairing are merged on main (PRs #97 and #98). The corrected PR #98 iOS build passed CI; signed physical-device validation remains pending.
**Current status (28 December 2026):** The live BLE receive path uses Rust authenticated frame decryption, `ecosys/1` validation, sender binding and replay protection, then routes validated hello/text/receipt/file messages into the SwiftUI surface. User-initiated text sending and automatic delivery receipts are integrated. iPhone-to-iPhone Share-Sheet file transfer is implemented in source (Share Extension handoff, main-app device selection/SAS, authenticated `file.offer`/`ack`/`finish`/`complete` protocol, quarantine validation, BLE fragmentation, Live Activity/widget, background state restoration); see `docs/ios-share-sheet-file-transfer.md`. Android/Windows file transfer is implemented separately (Android RFCOMM; Windows RFCOMM/BLE with the shared Rust BLE framing) and is not yet protocol-compatible with the iOS Share-Sheet flow. The Swift facade also wraps the shared Rust BLE fragmenter and individual file encoders for `IOSNoiseCoreTests`; the live iOS path uses `BLEFragmentCodec` and `IOSFileMessageEncoder`. Clipboard remains disabled. Physical-device and Xcode/CI verification remain required.

## Architecture

- The shared Rust crate is built as a static library for iOS device arm64 and simulator arm64/x86_64.
- `ios/NativeCore/include/ecosys_core.h` defines the narrow C ABI.
- `ios/Ecosys/Ecosys-Bridging-Header.h` exposes that ABI to Swift.
- `IOSNoiseCore.swift` owns native handles and releases them deterministically.
- The Rust core remains the only implementation of Noise XX, SAS derivation, encrypted pairing confirmation, trust authorization and authenticated frame encryption/decryption.

The Swift facade exposes the three-message Noise XX handshake, handshake completion, remote static-key inspection, SAS display, encrypted mutual pairing confirmation, authorization against Keychain-pinned keys, and encrypted frame operations. Native buffers are released through `ecosys_ios_buffer_free`, which zeroizes their bytes before freeing them.

## Keychain storage

The iOS app stores one versioned identity record under the generic-password service
`com.tomologaming.ecosys.noise.identity.v1`, account `static-keypair`:

- byte 0: record version (currently 1)
- bytes 1–32: Noise static public key
- bytes 33–64: Noise static private key

The item uses `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. The private key is not stored in UserDefaults, the app container, logs, or source control. It is copied into a temporary Swift byte buffer only for a synchronous Rust handshake-construction call, then overwritten.

Remote Noise static public-key pins are separate Keychain generic-password items under
`com.tomologaming.ecosys.noise.trust.v1`, keyed by the lowercase hex representation of the 32-byte public key. Existing local history approvals are not imported as Noise pins.

**Platform limitation:** X25519 static keys are not generated as non-exportable Secure Enclave keys by this implementation. The private key is protected at rest by the device-only Keychain, but must be present briefly in process memory for the Rust Noise library to use it.

## Authorization boundary

- Swift loads the Keychain pin set and passes the concatenated 32-byte public keys to Rust.
- Rust compares a completed peer's remote static key against those pins.
- A new peer still requires local SAS approval and an authenticated encrypted `CONFIRM_PAIR` from the remote peer.
- After Rust authorizes the session, Swift persists the remote key pin. If persistence fails, Swift immediately closes and frees the new session.
- A transport connection or a successful Rust library build does not authenticate a peer.

## Build

The iOS workflow installs the Rust Apple targets and runs the host Rust tests. It then builds:

- `aarch64-apple-ios` for physical iPhone/iPad devices
- `aarch64-apple-ios-sim` and `x86_64-apple-ios` for simulator architectures

The simulator archives are combined with `lipo` into a universal static library. Xcode links the appropriate archive from `ios/NativeCore/lib/$(PLATFORM_NAME)`.

The Swift simulator tests inject an in-memory implementation of the persistence contract. GitHub's unsigned simulator build has no Keychain access-group entitlement (`errSecMissingEntitlement`), so these tests deliberately do not claim to validate the real Keychain service. The production app uses `IOSKeychainBackend` by default; its identity creation, restart persistence and trust-pin storage must be verified on a signed physical iPad/iPhone build.

## Share-Sheet handoff, file transfer and BLE fragmentation

- The Share Extension imports files, images and text into the protected App Group
  `group.com.tomologaming.ecosys` (`TransferInbox/staging` → atomic `pending`) with a
  validated manifest (random transfer ID, filenames, byte counts, content types, SHA-256,
  timestamp). It has no Bluetooth/Noise code and never transfers file bytes.
- The main app claims a pending job once (`pending` → `processing`), revalidates manifest,
  file types and hashes, then owns device selection, Noise-XX/SAS and the transfer.
  `ShareTransferCoordinator` exposes all transfer UI states, multiple files, incoming
  offer acceptance and error/cancel paths; `TransferView` renders them. Temporary handoff
  and quarantine data are deleted after completion or explicit cancellation.
- Outgoing files use the Rust-encoded `file.offer`, `file.chunk`, `file.finish`, `file.cancel`
  and `file.error` envelopes and the Rust-validated `file.accept`, `file.ack` and
  `file.complete` responses. Chunks are sequential 32 KiB logical chunks with application
  acknowledgements, three bounded attempts, an idempotent exact duplicate-last-chunk path
  in `IOSFileQuarantineReceiver`/Rust, and SHA-256 verification before promotion to
  `Received Files`.
- CoreBluetooth BLE transport fragmentation is now implemented for iOS: every Noise message
  (handshake and encrypted frames) is split into `[flags:1][fragment index:2 BE][payload]`
  packets no larger than the negotiated ATT write/notification limit minus the 3-byte
  header. Reassembly is strict and fails the session closed on gaps, duplicates, stale
  fragments, reserved flags or oversize. Outbound buffering is bounded (one message
  fragmented at a time; at most eight queued). Both iPhones must use this framing; older
  unfragmented builds fail closed.
- `BluetoothManager` creates CoreBluetooth central/peripheral managers with restoration
  identifiers and implements `willRestoreState`; `Info.plist` declares
  `bluetooth-central` and `bluetooth-peripheral`. Noise keys remain memory-only, so a
  restored link requires a fresh Noise-XX handshake. Persisted transfer state is reconciled
  on launch as interrupted/failed with a clean retry option for unfinished files; mid-file
  resume is not part of the protocol.
- `EcosysWidgets` (WidgetKit extension) and `TransferLiveActivity` provide lock-screen and
  Dynamic Island Live Activity views with status, filename, byte progress, percent,
  progress bar and a cancel intent. A Live Activity never transfers data and does not
  guarantee background execution. The Share Extension cannot reliably open its host app
  on iOS; `extensionContext.open(ecosys://transfer/<id>)` is best-effort and the durable
  App Group job is claimed on the next app launch/foreground/URL open.
- The Share Extension no longer scans or manages Bluetooth; its activation rules include
  files, images, movies and text, and its App Group entitlement is configured.

## Live CoreBluetooth handshake

`BluetoothManager` now assigns the CoreBluetooth central role as the Noise initiator and the peripheral role as the Noise responder. The initiator sends Noise message 1 after the RX notification subscription is active; the responder returns message 2; the initiator returns message 3. Handshake payloads must be empty, so no application data can be smuggled in the clear during negotiation.

The Rust pending-session API derives the same SAS on both sides. A first-time peer sees a confirmation surface and must compare the code locally, then approve. Each side sends the encrypted `CONFIRM_PAIR`; Rust authorizes only after local and remote confirmation and Swift persists the remote static-key pin in Keychain. A previously pinned static key can reconnect without repeating first-pairing confirmation. Handshake and SAS approval each have a bounded timeout, and disconnect/rejection drops the in-memory handshake/session state.

The BLE adapter now fragments every Noise message (handshake control and encrypted application frames) into ATT-sized packets using `[flags:1][fragment index:2 BE][payload]`; `BLEFragmentCodec.Reassembler` validates strict ordering and fails closed on invalid fragments. No BLE write/notification exceeds the negotiated payload limit; outgoing transport buffering is bounded. Peripheral notifications are scoped to the active subscribed central; only one peripheral-side peer can be paired at a time.

The iOS BLE central and peripheral receive paths reassemble complete Noise messages, pass encrypted frames to `IOSNoiseSecureSession.decryptFrame`; plaintext reaches only the synchronous `onSecurePayloadReceived` callback and its temporary buffer is cleared on return. `sendSecurePayload` uses `encryptFrame` and queues the resulting frame through the active CoreBluetooth role via bounded fragmentation. The separate `areApplicationFramesReady` state becomes true only after Noise mutual authorization and both BLE directions are present. User-facing `canSend` is enabled only while the authorized encrypted frame path is ready. Text envelopes are encoded by the Rust core and tracked for receipts only after successful writes; `file.*` envelopes are also Rust-encoded/validated and reach the transfer coordinator only after authentication, peer binding and replay checks.
- The Share Extension does not use Bluetooth/Noise; it hands a validated manifest and staged items to the main app through the App Group.
- Authenticated frame I/O, user-initiated encrypted text, automatic delivery receipts, iOS Share-Sheet file transfer and Live Activity are implemented; Android/Windows file transfer is implemented separately, cross-platform iOS file transfer is not yet unified and clipboard remains disabled.
- CoreBluetooth restoration (`willRestoreState` + restoration identifiers) and background modes are configured for best-effort background handling. Noise keys are memory-only, so restored links require a fresh Noise-XX handshake and interrupted transfers retry from the start of unfinished files.
- **Verification limitation:** the implementation workspace for this change did not have macOS, Xcode, a Swift compiler/simulator or physical iPhones. Rust core tests pass, but the iOS app/widget/tests could not be compiled or run locally, and no real BLE transfer was executed. The iOS GitHub Actions workflow and physical-device testing must verify the Swift changes, target embedding, Live Activity behavior and real attribute limits before release.

This is an integration foundation, not a production security certification. Additional Rust FFI tests in `IOSNoiseCoreTests` cover the shared Rust BLE fragment framing and individual file encoders/receiver used by the Windows/Android path. Physical iPhone/iPad Keychain persistence and iOS ↔ iOS BLE pairing tests, cross-platform Android/Windows interoperability, physical cross-platform text/receipt interoperability, fuzzing and independent cryptographic review remain required.
