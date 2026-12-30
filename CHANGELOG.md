# Changelog

All notable changes to Ecosys are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project currently uses an Unreleased section until the first version is tagged.

## [Unreleased]

### Added
- Added a LocalSend-inspired WLAN/LAN fast path for iOS (main app and Share Extension) and Windows: both sides search the local IPv4 `/24` with an HTTP-style `GET /ecosys/info` probe on TCP port 53318 (no multicast, broadcast or Bonjour entitlement), show LAN devices with the detail `WLAN · schnelles lokales Netz` and connect over a Noise-XX-authenticated TCP stream using the existing two-byte length framing and the unchanged `file.*` flow (SAS/pins, explicit consent, quarantine, SHA-256). The iOS main app runs the listener (`NWListener`, foreground only) while the Share Extension only scans and connects as initiator; `NSLocalNetworkUsageDescription` was added to both Info.plists, no App Group or extra entitlement. Windows runs a `StreamSocketListener` and a parallel subnet scan; firewall permission for private networks is required. LocalSend is Apache-2.0 licensed; no LocalSend code, artwork or protocol was copied and Ecosys is not LocalSend-compatible. CI build and unit tests passed on Windows and iOS; physical-device validation is pending. See `docs/lan-transfer.md`.
- Added an optional BLE L2CAP fast path for iPhone↔iPhone transfers (main app and Share Extension): the iOS peripheral publishes an L2CAP PSM via a read-only characteristic; the iOS central opens the channel and both sides carry the unchanged Noise XX handshake, confirmations and encrypted frames over the byte stream with a 4-byte length prefix (`L2CAPStreamCodec`). Windows and older peers have no PSM characteristic and keep using GATT; if the channel does not open or the handshake stalls, the central falls back to GATT automatically. L2CAP is transport-only: the same Rust Noise core still authenticates every message and SAS/pin policy is unchanged. Physical-device validation is still pending.
- Added an extension-free iOS file entry point for sideloaded builds: the main app now declares `CFBundleDocumentTypes` (`public.data`, `public.content`, role `Viewer`, rank `Alternate`) and handles `.onOpenURL` for `file://` URLs. Files shared to Ecosys through the Share Sheet app row („Teilen“ → „Ecosys“) or „Öffnen in…“ open the main app and run through the existing outbox validation (32 items, 100 MiB per file, 512 MiB total, SHA-256) and explicit „Jetzt teilen“ flow. URLs arriving in quick succession are batched for 250 ms; an active transfer is never disturbed. No App Group, entitlement or extra app extension is needed; text-only shares and in-sheet transfers still use the Share Extension.
- Reworked the iOS Share-Sheet transfer into a compact foreground transfer view inside the Share Extension (device selection, security code only for unknown/not-recently-verified devices, big „Jetzt teilen“ button, progress with warning). No App Group is used: the extension stages files in its own temporary session directory and runs Noise XX/SAS and the authenticated `file.*` transfer itself. Added in-app file picking via `.fileImporter` with a local `Application Support/Ecosys/OutgoingInbox` outbox and the same explicit share gate. SAS is skipped only for a Keychain-pinned Noise key whose last successful authorization is at most 15 minutes old; a missing key or expired window always shows the code.
- Added shared Rust BLE transport fragmentation (`core/src/ble_fragment.rs`) and C ABI exports so every Noise message (handshake and encrypted frames) is split into ordered ATT-sized packets and reassembled before decryption or handshake processing on Windows and iOS. Both clients use the same framing (kinds `0x01`..`0x04`) with no raw handshake fallback.
- Wired consent-gated file transfer on Android (RFCOMM) and Windows (RFCOMM/BLE) using the shared Rust file encoders and `FileTransferReceiver`: explicit acceptance, private quarantine, sequential 32 KiB Rust-validated chunks, SHA-256 and byte-count verification, safe non-colliding local names and cleanup on rejection, error or disconnect. Protocol v1 has no chunk ACK, cancel, resume or delivery confirmation on the Windows/Android flow.
- Extended the Rust file receiver (duplicate last-chunk handling), validator and iOS encoder for the Share-Sheet transfer (`file.offer`/`ack`/`finish`/`complete`/`cancel`/`error`), with Share Extension handoff, Live Activity/widget, BLE fragmentation and unit tests on iOS. The Windows receiver now sends per-chunk `file.ack` and answers `file.finish` with `file.complete`, and the iOS receiver accepts the legacy Windows `file.complete`; iOS↔Windows BLE file transfer is implemented in source. Android has no BLE transport. Xcode/CI and physical-device validation remain pending.
- Added the Windows Liquid Glass redesign, branded Inno Setup installer wizard, and merged the remote Android UI and installer artwork work.
- Expanded Rust core fuzzing to three targets: bounded `ecosys/1` parsing with authenticated-peer sender binding and replay-guard checks, incremental frame decoding, and bounded delivery-receipt ledger behavior.
- Added checked-in seed corpora for valid and invalid envelopes, an 8 KiB framed payload and the receipt-ledger eviction boundary.
- Added per-target 45-second pull-request/push smoke campaigns and weekly/manual 10-minute campaigns, with crash reproducers uploaded as CI artifacts for 30 days.

### Fixed
- Fixed defects in the iOS↔iOS L2CAP fast path that could force the ~33 KB/s GATT fallback. The responder no longer closes a working L2CAP channel when `CBL2CAPChannel.peer` is nil or not a `CBCentral` (the peer is only a rate-limit key now), a late GATT subscription no longer tears down an active L2CAP transport, and the GATT subscribe plus L2CAP open of one connection count as a single pairing attempt (`IOSPairingAttemptLimiter.tryAcquireTransportStep`; before, one connection with L2CAP fallback used two of five attempts per peer per ten minutes, so later L2CAP opens were rejected). A late L2CAP PSM callback now re-adds the peripheral service with the PSM characteristic, the L2CAP connect fallback waits 4 s instead of 2.5 s, and the ready text in the app and Share Extension names the active transport (L2CAP or BLE-GATT). iOS→Windows remains BLE-GATT-only because Windows has no L2CAP API, so its throughput stays bounded by ATT packet size and Share-Extension GATT flow control. Compiled in CI; physical-device validation is still pending.
- Hardened the Windows BLE GATT server against `NullReferenceException` and callback crashes: `GattSubscribedClient.Session?.DeviceId?.Id` is read null-safe (a missing id skips only the rate limit, never the Noise session), the subscribed-clients callback now clears `activeGattClient`/`gattServerSessionActive` and aborts the coordinator on failure, and `OnGattServerWriteRequested` gets and completes its deferral inside the guarded block. The crash dialog now also shows the exception type and top stack frame (full trace stays in `%LOCALAPPDATA%\Ecosys\crash.log`); the pairing prompt and authenticated message handling fail closed instead of escaping into the UI thread.
- Fixed the iOS Share Sheet being rejected by the Noise core after the two devices were paired in the app: a fresh BLE subscription (or L2CAP channel) now discards any old Noise session, pending SAS state, queued fragments and L2CAP state from the previous in-app connection before starting the new responder handshake. Previously the old authenticated session intercepted the new Noise-XX handshake and failed with `Authentifizierter Frame ungültig: Der Rust-Sicherheitskern hat den Vorgang abgelehnt (2)`. Switching to another device in `connect(to:)` and failed connections now also reset the Noise state; a GATT unsubscribe from an old link no longer tears down an active L2CAP session.
- Restored haptic feedback on iOS: every button in the app, the transfer card and the Share Extension (Filesheet) gives a light tap, „Jetzt teilen“ gives a medium impact, and completed, failed or cancelled transfers plus Share Extension import errors and cancel give success, error or warning feedback via the shared `EcosysHaptics` helper.
- Added dark mode to the iOS app and Share Extension: the forced light appearance is removed and all colours (main screen, transfer card, Filesheet transfer view, UIKit import screen, glass fills and strokes) come from adaptive light/dark palettes in `EcosysTheme`, so both follow the system appearance.
- Fixed the iOS BLE fragmentation crash that failed the CI test step: `BLEFragmentCodec.fragment` checked the packet limit with `(minPacketBytes...maxPacketBytes)`, where the argument shadowed the 4096-byte maximum. A limit below 4 (for example 3, as tested in `BLEFragmentationTests`) built the invalid range `4...3` and trapped the test runner with `EXC_BREAKPOINT` ("Restarting after unexpected exit, crash, or test timeout"). The check now validates against `BLEFragmentCodec.minPacketBytes...BLEFragmentCodec.maxPacketBytes` and throws `invalidLimit` for limits below 4 or above 4096.
- Hardened the iOS CI test step: the selected simulator is fully booted before `xcodebuild test` starts, test timeouts and a result bundle are enabled, and on failure the xcodebuild log, result bundle and crash reports are uploaded as a diagnostics artifact and summarized in check annotations.
- Fixed the iOS Share Extension abort with „unsicherer Pfad“: handoff paths are now compared lexically with `ShareHandoffPath`, which normalizes the `/private/var`, `/private/tmp` and `/private/etc` aliases and resolves `.`/`..` without touching the filesystem, so a not-yet-created child below an existing staging/items/pending directory is recognized as contained.
- Fixed slow iOS↔iOS BLE transfers: the BLE central writes fragments with Write Without Response when the peer characteristic supports it and uses `canSendWriteWithoutResponse` / `peripheralIsReady(toSendWriteWithoutResponse:)` for flow control (10 ms retry), falling back to Write With Response only when unsupported; the peripheral handles batched write requests in order and responds once per callback.
- Fixed Windows discovery and iOS↔Windows BLE sessions: Windows scanning now runs an active BLE advertisement watcher (2.5 s, Ecosys service UUID or local name) and connects to `ble:<address>` devices via `BluetoothLEDevice.FromBluetoothAddressAsync`; both platforms frame every Noise message with the shared Rust framing (`0x01`..`0x04`); Windows BLE GATT client writes prefer Write Without Response when supported. Existing `gatt:`/`rfcomm:` devices keep their paths.

### Security
- Removed the App Group entitlement from the app, Share Extension and widget and removed the `ecosys://` URL scheme; the Live Activity cancel fallback uses standard app defaults. Share Extension files are limited to 10 items, 10 MiB per file and 10 MiB total.
- Fuzzing now exercises the successful peer-binding/replay path and receipt-ledger capacity boundary as well as malformed parser/frame inputs. These campaigns are regression testing only; independent cryptographic review, physical-device interoperability and longer continuous campaigns remain outstanding.

### Added
- Integrated user-initiated encrypted `ecosys/1` text messaging on Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE. Outbound envelopes are created by the shared Rust encoder and sent only through the authorized Rust Noise session; each platform tracks outgoing IDs after successful transport writes.
- Added automatic delivery receipts on all three native clients. A receipt is generated only after authenticated decryption, peer binding, schema validation and replay checks; the shared per-session ledger marks only known outgoing IDs as delivered. Receipts confirm transport delivery, not that a person read the message.
- Added pre-encryption transport-size checks for BLE. Oversized messages are rejected without consuming a Noise send nonce; BLE fragmentation remains a separate future task.


### Added
- Routed authenticated, Rust-validated `ecosys/1` hello, text and delivery-receipt messages into the Android, Windows and iOS UI surfaces. Each platform performs only presentation decoding after the shared core has authenticated the Noise frame, bound the sender to the remote static key and applied replay protection. This enables receive-side display only; user-initiated text sending, clipboard and file transfer remain disabled.


### Added
- Added shared Rust encoders for bounded `ecosys/1` text and delivery-receipt envelopes. They validate outbound envelopes with the inbound parser and derive sender IDs internally from the local Noise static public key. Message IDs and timestamps remain caller-supplied; platform send paths remain disabled until integration.

### Added
- Added a bounded Rust delivery-receipt ledger for authenticated sessions. It tracks up to 4,096 outgoing message IDs, transitions known pending messages to delivered once, rejects malformed/duplicate IDs, ignores unknown/expired/duplicate receipts, and exposes explicit session-state clearing. This is protocol groundwork; platform messaging UI and transport integration remain disabled.

### Security
- Added bounded per-session replay protection: authenticated messages reusing one of the most recent 4,096 message IDs are rejected before platform dispatch, even if carried in a fresh valid Noise frame. The replay window is cleared when the secure session closes.

### Added
- Exposed shared `ecosys/1` validation through Android JNI and the iOS/Windows C ABIs. Every live Android RFCOMM, iOS BLE and Windows RFCOMM/BLE receive path now validates decrypted envelopes and binds `sender` to the authenticated remote Noise static key using a stable BLAKE2b-256-derived device ID. Invalid or mismatched messages are rejected before reaching platform callbacks; user-facing routing remains disabled until its dedicated integration.
- Added a shared Rust `ecosys/1` envelope validator for hello/hello.ack, ping/pong, bounded text messages and delivery receipts. It rejects malformed envelopes, unknown message kinds, invalid identifiers, invalid timestamps, non-object payloads and oversized fields. Validation runs only after Noise authentication; platform dispatch and authenticated-peer sender binding remain disabled until separately integrated.

### Added
- Connected Windows RFCOMM and BLE GATT central/peripheral receive and send paths to the shared Rust authenticated frame API. Plaintext is exposed only through a synchronous callback and wiped after dispatch; the gate opens only after mutual Noise authorization and both directions are active.
- Connected iOS CoreBluetooth central/peripheral receive and send paths to `IOSNoiseSecureSession.encryptFrame`/`decryptFrame`, with an independent frame-readiness state and temporary plaintext-buffer clearing.
- Kept legacy string/message senders, clipboard, text UI, image and file transfer disabled until `ecosys/1` validation, UI routing and consent are implemented. BLE frames above 512 bytes fail closed pending application-layer chunking.

### Added
- Connected Android RFCOMM to the Rust `encrypt_frame`/`decrypt_frame` API. Bounded outer stream envelopes carry encrypted Rust frames; inbound plaintext reaches the callback only after Noise authentication. A second gate requires both frame directions to be ready. Legacy message sends and clipboard/file UI remain disabled; iOS and Windows transport integration and application-message validation remain pending.

### Added
- Exposed the shared Rust `encrypt_frame`/`decrypt_frame` operations through Android JNI and typed Kotlin `SecureSession` methods. The live RFCOMM read/write loop is not yet connected; application data remains fail-closed.

### Added
- Connected the Windows RFCOMM client and BLE GATT central/peripheral callbacks to the shared Rust Noise XX coordinator. Windows now exchanges bounded RFCOMM handshake messages, performs BLE GATT control-message pairing, displays a cancellable SAS approval dialog for new peers, verifies pinned keys on reconnect and completes encrypted mutual `CONFIRM_PAIR`. Authenticated app-frame routing remains disabled.

- Connected Android RFCOMM to the shared Rust Noise XX initiator/responder handshake using bounded two-byte big-endian message framing. First-time peers require matching SAS confirmation and encrypted mutual `CONFIRM_PAIR`; reconnects verify pinned Noise static keys. The authorized Rust session is retained, but application frames and all payload sending remain disabled.


### Added
- Added a Windows C ABI over the same Rust Noise state machine, a typed .NET owner wrapper for handshake/pairing/secure-frame handles, and DPAPI CurrentUser persistence for the Windows Noise identity and remote static-key pins.
- Connected the iOS CoreBluetooth central and peripheral callbacks to the shared Rust Noise XX state machine. The BLE path now exchanges the three handshake messages, displays the SAS for first-time peers, requires local confirmation and an encrypted mutual `CONFIRM_PAIR`, and authorizes reconnects only against pinned Noise static keys.
- Added a first-pairing SAS confirmation/rejection surface and bounded handshake/pairing timeouts. BLE writes/notifications are limited to the negotiated ATT payload size and fail closed rather than fragmenting oversized Noise messages.
- Added role-aware BLE receive/send routing and peer-scoped peripheral notifications so control messages are not delivered to unrelated subscribed centrals.


### Fixed
- Removed obsolete iOS BLE frame-accumulator reset calls after legacy frame reassembly was removed; incoming unauthenticated payloads continue to be discarded before parsing.

### Added
- Added an iOS C ABI for the shared Rust Noise core and Swift ownership wrappers for the three-message handshake, SAS, encrypted mutual pairing confirmation, trust authorization and authenticated frame encryption/decryption.
- Added device-only Apple Keychain storage for the persistent Noise static keypair and pinned remote static public keys. Private-key bytes are exposed to the Rust handshake only for a synchronous callback and temporary Swift buffers are cleared afterward.
- Added iOS app startup initialization and a visible security status card for Keychain identity readiness; this status does not indicate an authenticated Bluetooth session.
- Added iOS device and simulator Rust static-library builds (arm64 device, arm64 simulator and x86_64 simulator) to the macOS CI workflow.
- Added an injectable iOS persistence backend: simulator tests use an isolated in-memory implementation because unsigned CI builds lack the Keychain access-group entitlement; the shipped app defaults to the real device-only Apple Keychain backend.
- Added an Android JNI facade for Rust Noise XX covering static identity generation, three-message handshake operations, SAS retrieval, encrypted mutual pairing confirmation, trust authorization, and session encrypt/decrypt. Opaque native handles are owned and freed by typed Kotlin wrappers.
- Added Android Keystore AES-256-GCM wrapping for the persistent Noise static private key and authenticated storage for pinned remote Noise public keys. Private-key plaintext is unwrapped only for the duration of a handshake callback and cleared afterward.
- Added Android NDK build automation for arm64-v8a, armeabi-v7a and x86_64, plus host Rust core tests on pull requests.
- Added the transport-independent Rust core with Noise_XX_25519_ChaChaPoly_BLAKE2s, zeroizing identity-key handling, HKDF-BLAKE2s SAS derivation, encrypted mutual pairing confirmation, a trust-store interface, encrypted session messages, bounded framing, and an encrypted HELLO codec.
- Added Android and Windows secure-session gates with separate transport, handshake, pairing/authorization and authenticated states.
- Added Android regression tests for transport-only connections, known-peer key-pin authorization, first-time SAS approval, and disconnect reset; added Windows self-test assertions for the closed-by-default gate.
- Added ADR-001 for the shared Rust security core, ADR-002 for the fail-closed migration, and a platform-by-platform M2 security status document.
- Added a terminally fail-closed SecureSession API with encrypted frame helpers, explicit close/active state, and zeroizing temporary plaintext buffers.
- Added a bounded incremental stream FrameDecoder for fragmented and coalesced frames, with a 64-frame per-feed limit and reset-on-invalid-input behavior.
- Added regression tests for fragmented/coalesced framing, encrypted-frame round trips, malformed-frame closure, and terminal closure after ciphertext tampering.
- Added M2 Secure Session Engine implementation notes and updated README, core documentation, protocol status and roadmap.

### Changed
- Standardized the v1 security design on Noise_XX_25519_ChaChaPoly_BLAKE2s; the earlier ECDSA-P256/ECDH-P256/AES-GCM proposal is no longer the target session protocol.
- Moved Android RFCOMM, Windows RFCOMM/BLE, iOS BLE and the Web Bluetooth bridge into transport-only mode. Bluetooth discovery and connection remain available, but legacy app-message and file-transfer sends are blocked and incoming legacy payloads are discarded before application parsing.
- Changed Windows and iOS GATT servers to explicitly reject unauthenticated write requests instead of acknowledging discarded payloads.
- Disabled legacy Hello and clipboard-sharing controls and removed the old Android clipboard listener/handlers and Windows clipboard polling/sender. The web bridge keeps local file selection/preview but removes the legacy file sender and incoming JSON/file parser; the Windows ECS1/JSON passthrough assembler and iOS legacy ECS1 send/reassembly paths were removed.
- Re-labelled historical device approvals as local-only UI choices. They are not Noise static-key pins and are not cryptographic proof of device identity.
- Marked Android/Windows P-256 identity helpers as legacy display identity material, not the Ecosys v1 Noise identity.
- Kept the platform send gates closed: the new Rust framing/session APIs are not yet wired into Android, Windows, iOS or Web Bluetooth transports.

### Security
- A Bluetooth socket, GATT subscription, device name, address, service UUID, local device ID or historical approval never authorizes application data. Noise authentication alone also leaves the app-data gate closed until both encrypted frame directions are explicitly ready.
- A new peer requires explicit SAS approval; a known peer requires a matching pinned Noise static public key. Only after authorization and completed Noise session establishment may the app-data gate open.
- No plaintext fallback is permitted. The shared Rust core provides encrypted session/frame APIs and bounded incremental frame decoding. Android JNI/Keystore, iOS Swift/Keychain and Windows C ABI/.NET/DPAPI bindings now drive live Noise pairing over Android RFCOMM, iOS BLE, Windows RFCOMM and Windows BLE GATT; no native platform transport yet carries authenticated application frames.
- PRs #96, #97 and #98 are merged. The iOS live BLE Noise XX/SAS handshake has a successful pull-request CI build, but physical iPhone/iPad Keychain persistence and pairing tests remain required. Windows PR #99 passed Rust tests, native DLL/.NET compilation, the real Rust ABI plus DPAPI Noise pairing/frame self-test, and publish verification. Android CI also passed for the PR head, but PR #100 adds Android live RFCOMM orchestration and SAS UI. PR #101 adds Windows RFCOMM/BLE GATT orchestration and SAS UI; its Windows CI is pending. The core remains an implementation slice, not a production security certification; independent cryptographic review, fuzzing and cross-platform interoperability validation remain outstanding.
- The iOS Share Extension may stage selected content locally, but it must not transmit until both endpoints use the authenticated encrypted session.
