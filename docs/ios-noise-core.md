# iOS Rust Noise Core Integration

**Scope:** iOS/iPadOS Swift binding and protected identity/trust persistence.
**Status:** Rust/Swift bridge, device-only Keychain identity/trust storage and live CoreBluetooth Noise XX/SAS pairing are merged on main (PRs #97 and #98). The corrected PR #98 iOS build passed CI; signed physical-device validation remains pending.
**Current status (30 December 2026):** The live BLE receive path uses Rust authenticated frame decryption, `ecosys/1` validation, sender binding and replay protection, then routes validated hello/text/receipt/file messages into the SwiftUI surface. User-initiated text sending and automatic delivery receipts are integrated. iPhone-to-iPhone Share-Sheet file transfer is implemented in source without an App Group (a compact foreground transfer view inside the Share Extension, in-app file picking with a local outbox and explicit „Jetzt teilen“ button, device selection/SAS with a 15-minute skip rule only for pinned Noise keys, authenticated `file.offer`/`ack`/`finish`/`complete` protocol, quarantine validation, BLE fragmentation, Live Activity/widget, background state restoration); see `docs/ios-share-sheet-file-transfer.md`. Windows shares the iOS BLE framing (shared Rust `core/src/ble_fragment.rs` for every Noise message) and the Share-Sheet acknowledgement/finish flow, so iOS↔Windows BLE file transfer is implemented in source; Android (RFCOMM only) has no common transport with iOS. Xcode/CI compilation passed; physical-device validation remains pending. The iOS WLAN/LAN fast path (main-app `NWListener`, Share-Extension scanner, TCP port 53318 with Noise-XX/SAS, WLAN entries first, empty-scan retry, throttled progress/state updates) is implemented in source; CI `build-ios` passed on commit `a11eb3a`, physical validation and speed measurement are pending. The Swift facade also wraps the shared Rust BLE fragmenter and individual file encoders for `IOSNoiseCoreTests`; the live iOS path uses `BLEFragmentCodec` and `IOSFileMessageEncoder`. Clipboard remains disabled. Physical-device verification remains required.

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

## Share-Sheet transfer (no App Group), file transfer and BLE fragmentation

- No App Group is used. The Share Extension copies selected files, images and text into
  its own private temporary session directory (`tmp/EcosysShareSessions/<uuid>/Inbox`,
  `staging` → atomic `pending` with a validated manifest: random transfer ID, filenames,
  byte counts, content types, SHA-256, timestamp; limits: 10 items, 10 MiB per file,
  10 MiB total) and runs the whole transfer itself in the foreground. `ShareViewController`
  imports the providers and hosts the compact SwiftUI `ShareSheetTransferView`, driven by
  `ShareSheetTransferModel` with `BluetoothManager(restoreIdentifiers: false)`: device
  selection, Noise XX, SAS policy, big „Jetzt teilen“ button, progress with warning. The
  private session directory is deleted when the sheet closes.
- SAS is shown for unknown devices; `IOSNoiseTrustPolicy.canSkipSAS` skips it only when the
  remote Noise static key is already pinned in the Keychain AND the last successful
  authorization is at most 15 minutes old (`IOSNoiseTrustRecencyStore`, local
  `UserDefaults`, recorded only after `authorize`). Missing key, expired window or future
  timestamp always requires SAS.
- In the main app, files picked with `.fileImporter` or opened from another app via the
  Share Sheet app row / „Öffnen in“ (`CFBundleDocumentTypes` for `public.data` and
  `public.content`, received through `.onOpenURL`; URLs arriving within 250 ms are
  batched and blocked while another transfer is active) are staged by
  `ShareOutgoingJobBuilder` in `Application Support/Ecosys/OutgoingInbox` (same store
  layout, limits: 32 items, 100 MiB per file, 512 MiB total). `ShareTransferCoordinator`
  revalidates the job, exposes device selection, Noise-XX/SAS, an `.authenticated` state
  that waits for the explicit big „Jetzt teilen“ button (`beginTransferFromUser()`), and
  progress/cancel/error paths; `TransferView` renders them including the warning not to
  close the app or lock the screen. Incoming offers still require explicit acceptance,
  and quarantine/handoff data is deleted after completion or explicit cancellation.
- Outgoing files use the Rust-encoded `file.offer`, `file.chunk`, `file.finish`, `file.cancel`
  and `file.error` envelopes and the Rust-validated `file.accept`, `file.ack` and
  `file.complete` responses. Chunks are sequential 32 KiB logical chunks with application
  acknowledgements, three bounded attempts, an idempotent exact duplicate-last-chunk path
  in `IOSFileQuarantineReceiver`/Rust, and SHA-256 verification before promotion to
  `Received Files`.
- CoreBluetooth BLE transport fragmentation is now implemented for iOS with the shared Rust
  framing (`core/src/ble_fragment.rs`, kinds `0x01` single, `0x02` first with 2-byte total
  length, `0x03` middle, `0x04` last) for every Noise message (handshake and encrypted
  frames); packets never exceed the negotiated ATT write/notification limit. Reassembly is
  strict and fails the session closed on gaps, duplicates, missing starts, non-canonical
  lengths or oversize. Outbound buffering is bounded (one message fragmented at a time; at
  most eight queued). The BLE central prefers Write Without Response with
  `canSendWriteWithoutResponse` / `peripheralIsReady` flow control and falls back to Write
  With Response only when the peer characteristic does not allow it. iPhone and Windows
  peers use the same framing; older builds with different framing fail closed.
- `BluetoothManager` creates CoreBluetooth central/peripheral managers with restoration
  identifiers and implements `willRestoreState`; `Info.plist` declares
  `bluetooth-central` and `bluetooth-peripheral`. Noise keys remain memory-only, so a
  restored link requires a fresh Noise-XX handshake. Persisted transfer state is reconciled
  on launch as interrupted/failed with a clean retry option for unfinished files; mid-file
  resume is not part of the protocol.
- `EcosysWidgets` (WidgetKit extension) and `TransferLiveActivity` provide lock-screen and
  Dynamic Island Live Activity views with status, filename, byte progress, percent,
  progress bar and a cancel intent. A Live Activity never transfers data and does not
  guarantee background execution. The Share Extension does not open its host app and has
  no App Group fallback: it transfers only while open in the foreground and aborts
  cleanly when closed. Live Activity cancel requests use `UserDefaults.standard` in the
  app process.
- The Share Extension links the same Rust core and shared Noise/BLE/file Swift files for
  its foreground transfer; its activation rules include files, images, movies and text,
  both app and extension declare `NSBluetoothAlwaysUsageDescription`, and no App Group
  entitlement or `ecosys://` URL scheme remains.

## Live CoreBluetooth handshake

`BluetoothManager` now assigns the CoreBluetooth central role as the Noise initiator and the peripheral role as the Noise responder. The initiator sends Noise message 1 after the RX notification subscription is active; the responder returns message 2; the initiator returns message 3. Handshake payloads must be empty, so no application data can be smuggled in the clear during negotiation.

The Rust pending-session API derives the same SAS on both sides. A first-time peer sees a confirmation surface and must compare the code locally, then approve. Each side sends the encrypted `CONFIRM_PAIR`; Rust authorizes only after local and remote confirmation and Swift persists the remote static-key pin in Keychain. A previously pinned static key can reconnect without repeating first-pairing confirmation. Handshake and SAS approval each have a bounded timeout, and disconnect/rejection drops the in-memory handshake/session state.

The BLE adapter fragments every Noise message (handshake control and encrypted application frames) into ATT-sized packets using the shared Rust framing (`core/src/ble_fragment.rs`, kinds `0x01`–`0x04`, same as Windows); `BLEFragmentCodec.Reassembler` validates strict ordering and fails closed on invalid fragments. No BLE write/notification exceeds the negotiated payload limit; outgoing transport buffering is bounded. Peripheral notifications are scoped to the active subscribed central; only one peripheral-side peer can be paired at a time.

For iPhone↔iPhone connections the adapter first tries a CoreBluetooth L2CAP connection-oriented channel: the peripheral publishes a PSM and exposes it in a read-only characteristic (`6E6F4D4F-0005-4D4F-4D4F-45434F595300`); the central reads the PSM and opens the channel. Over L2CAP every Noise message is length-prefixed with 4 bytes (`L2CAPStreamCodec`, bounded reassembly) and the same `receive`/Noise paths process it. This only changes the byte transport and removes the ATT packetization bottleneck. Windows peers (no PSM characteristic) use GATT; if L2CAP does not open within 4 s or the handshake stalls for 6 s, the central falls back to GATT. Every new GATT subscription or L2CAP channel resets old Noise/SAS/L2CAP state on the responder before a fresh responder handshake starts, so an older authenticated session (for example from a previous in-app pairing) can never intercept a new Share-Sheet handshake. The responder does not require `CBL2CAPChannel.peer` to be a `CBCentral`: the optional peer is only a rate-limit key, so a channel without a castable peer is still accepted. A GATT subscription that arrives while L2CAP is already active is remembered without tearing down L2CAP, and if L2CAP closes later the responder resumes the Noise-XX responder handshake on that GATT subscription. The GATT subscribe and L2CAP open of one connection count as one pairing attempt (`IOSPairingAttemptLimiter.tryAcquireTransportStep`, 30 s dedupe window) instead of consuming two of the five attempts per peer per ten minutes. A late L2CAP PSM callback re-adds the peripheral service with the PSM characteristic when nobody is connected. The ready text shows the active transport (`L2CAP` or `BLE-GATT`). iOS→Windows has no L2CAP path (Windows exposes no L2CAP API) and stays on GATT. The L2CAP changes are compiled in CI but still require physical-device validation.

The iOS BLE central and peripheral receive paths reassemble complete Noise messages, pass encrypted frames to `IOSNoiseSecureSession.decryptFrame`; plaintext reaches only the synchronous `onSecurePayloadReceived` callback and its temporary buffer is cleared on return. `sendSecurePayload` uses `encryptFrame` and queues the resulting frame through the active CoreBluetooth role via bounded fragmentation. The separate `areApplicationFramesReady` state becomes true only after Noise mutual authorization and both BLE directions are present. User-facing `canSend` is enabled only while the authorized encrypted frame path is ready. Text envelopes are encoded by the Rust core and tracked for receipts only after successful writes; `file.*` envelopes are also Rust-encoded/validated and reach the transfer coordinator only after authentication, peer binding and replay checks.
- The Share Extension runs its own foreground Bluetooth/Noise transfer in a compact view (no App Group); the main app sends files picked inside the app after the explicit „Jetzt teilen“ button.
- Authenticated frame I/O, user-initiated encrypted text, automatic delivery receipts, iOS Share-Sheet file transfer and Live Activity are implemented; iOS and Windows share the BLE framing and acknowledgement flow, Android↔iOS is not possible (no common transport), and clipboard remains disabled.
- CoreBluetooth restoration (`willRestoreState` + restoration identifiers) and background modes are configured for best-effort background handling. Noise keys are memory-only, so restored links require a fresh Noise-XX handshake and interrupted transfers retry from the start of unfinished files.
- **Verification limitation:** the implementation workspace for this change did not have macOS, Xcode, a Swift compiler/simulator or physical iPhones. Rust core tests pass, but the iOS app/widget/tests could not be compiled or run locally, and no real BLE transfer was executed. The iOS GitHub Actions workflow and physical-device testing must verify the Swift changes, target embedding, Live Activity behavior and real attribute limits before release.

This is an integration foundation, not a production security certification. Additional Rust FFI tests in `IOSNoiseCoreTests` cover the shared Rust BLE fragment framing and individual file encoders/receiver used by the Windows/Android path. Physical iPhone/iPad Keychain persistence and iOS ↔ iOS BLE pairing tests, cross-platform Android/Windows interoperability, physical cross-platform text/receipt interoperability, fuzzing and independent cryptographic review remain required.
