# iOS Share-Sheet File Transfer (iPhone/iPad and Windows over BLE)

**Scope:** iPhone/iPad to iPhone/iPad and to the Windows client over the existing Ecosys iOS Share Sheet (BLE).
**Out of scope:** Android: it has no BLE transport, so there is no common transport with iOS.

## Implemented flow

There are three entry points. None uses an App Group.

**A. Share Extension ("Filesheet") small transfer view (foreground, no App Group):**

1. The Share Sheet extension copies selected files, images or text into a private
   temporary session directory (`tmp/EcosysShareSessions/<uuid>/Inbox`) using the same
   staging → pending → processing store layout, and validates manifest, item list,
   regular files (no symlinks), sizes and SHA-256 digests.
2. The extension embeds a compact SwiftUI transfer view and runs the whole transfer
   itself in the foreground: it scans for Ecosys devices (iPhones and Windows clients
   advertising the Ecosys BLE service), lets the user select a device,
   runs the CoreBluetooth Noise-XX handshake, shows the SAS code only for an unknown or
   not-recently-verified device, and waits for the big „Jetzt teilen“ button.
3. SAS policy (`IOSNoiseTrustPolicy`): the code is skipped only when the remote Noise
   static key is already pinned in the Keychain **and** the last successful authorization
   was within 15 minutes (`IOSNoiseTrustRecencyStore`, local `UserDefaults`). A new
   device, a missing stored key or an expired window always requires SAS on both devices.
   A Bluetooth identifier is never a trust decision. The recency timestamp is recorded
   only after a successful `authorize`.
4. Only after the user taps „Jetzt teilen“ and `canSend`, authenticated Noise frames and
   an active authenticated session are all true does the transfer model send
   `file.offer`. Files are transferred per file with explicit `file.accept`,
   application-level `file.ack`, bounded retries and authenticated `file.complete`
   confirmation. The Windows client shares the BLE framing and the acknowledgement flow
   (its receiver sends `file.ack` after each persisted chunk and answers `file.finish`
   with `file.complete`); when Windows is the sender, its legacy `file.complete` is
   accepted by the iOS receiver as completion after the same verification. The progress
   view warns the user not to close the sheet, switch apps or lock the device.
5. Closing or cancelling the sheet aborts the active transfer (with `file.cancel` when
   the session is usable), deletes the private session directory and completes without
   handing anything to the main app. The main app is not opened and not required.

**B. Main app file picker (own files):**

1. In the app the user picks files with `.fileImporter`; `ShareOutgoingJobBuilder`
   stages them into a local outbox under `Application Support/Ecosys/OutgoingInbox`
   (no App Group), validates names, regular-file type, limits and SHA-256, and claims the
   job once.
2. The main app scans for devices, authenticates via Noise XX/SAS under the same
   15-minute rule, and then stops in `.authenticated` („Bereit zum Teilen“) with a live
   session. It sends `file.offer` only after the user taps the big „Jetzt teilen“ button;
   the progress view shows the same warning not to close the app or lock the screen.
3. The receiver side is unchanged: an incoming offer is shown in the main-app UI, the
   user accepts explicitly, bytes go only to a private quarantine `.part` file, Rust and
   Swift verify the exact size and SHA-256, and only then is the file moved into
   `Documents/Received Files/` with collision-safe naming. Quarantine data is deleted on
   cancel, error, discard or stale-launch cleanup.

**C. Share Sheet app row / "Open In" (main app, no extension):**

1. The main app declares `CFBundleDocumentTypes` in `ios/Ecosys/Info.plist` for the
   generic file types `public.data` and `public.content` (role `Viewer`, handler rank
   `Alternate`). iOS therefore offers Ecosys for files shared from other apps („Teilen“ →
   „Ecosys“) and for „Öffnen in…“, without a Share Extension, App Group or extra
   entitlement. This path also remains available if a sideloading tool removes app
   extensions.
2. `ContentView` receives the incoming `file://` URLs through `.onOpenURL`. URLs that
   arrive in quick succession (for example a multi-file selection) are collected for
   250 ms and passed as one batch to `ShareTransferCoordinator.prepareInAppFiles`. While
   another transfer is active, the app shows an error and leaves that transfer
   untouched.
3. Staging uses the same `ShareOutgoingJobBuilder` and local outbox as the file picker
   (32 items, 100 MiB per file, 512 MiB total, regular-file checks, bounded streaming
   copy, sanitized names, SHA-256 manifest) and then runs the normal main-app flow:
   device selection, Noise XX/SAS, the explicit „Jetzt teilen“ gate, progress and
   confirmation. Text-only shares and transfers that should stay inside the Share
   Sheet still use the Share Extension (entry A).

## Share Extension activation, limits and staging

- Supported inputs: normal files, images, movies and text. Images and files are imported
  through `NSItemProvider` file/data representations; plain text is represented as a
  `.txt` item so it uses the same authenticated file path.
- Manifest fields: version, random transfer ID, creation timestamp, per-item random UUID,
  display filename, content type, byte count, SHA-256 and kind (`file`/`text`).
- Limits (`ShareOutgoingLimits`): the Share Extension accepts at most 10 items, 10 MiB per
  file and 10 MiB total (foreground BLE transfer); the main app accepts at most 32 items,
  100 MiB per file and 512 MiB total; text is capped at 1 MiB; manifest at most 64 KiB.
  Filenames reject path separators, `..`, leading dots, colons, control characters,
  surrounding whitespace and names over 255 UTF-8 bytes. Content types are restricted to
  an ASCII MIME token character set. Timestamps more than five minutes in the future are
  rejected.
- All entry points use the same `ShareInboxStore` staging layout
  (`staging/<uuid>` → atomic `pending/<transfer-id>` → `processing/<transfer-id>`), but in
  separate private roots: the extension in `tmp/EcosysShareSessions/<uuid>/Inbox` (deleted
  when the sheet closes; stale session directories older than one hour are purged at
  import start) and the app in `Application Support/Ecosys/OutgoingInbox` (used by the
  file picker and by files opened through the Share Sheet app row / „Öffnen in“; stale
  staging directories older than one hour are purged on launch). Stored items are
  `items/<item-uuid>.bin`; the display filename never becomes a filesystem path. Staged
  data uses `FileProtectionType.completeUntilFirstUserAuthentication`.
- No App Group entitlement is configured for the app, Share Extension or widget, and the
  `ecosys://` URL scheme has been removed. There is no extension-to-app handoff: the
  extension transfers directly, and the app transfers files picked inside the app or
  opened from other apps through the Share Sheet app row / „Öffnen in“
  (`CFBundleDocumentTypes` with `public.data`/`public.content` plus `.onOpenURL`).
  `NSBluetoothAlwaysUsageDescription` is declared in both Info.plist files;
  `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` are enabled in the app
  so documents are reachable in Files and can be opened in place.

## Outgoing file protocol

The shared Rust core remains the authoritative validator, peer-binding layer and
encoder. The iOS Swift sender state machine drives the bounded sequence.

| Message | Direction | Payload / meaning |
|---|---|---|
| `file.offer` | Sender → Receiver | `transferId`, `fileName`, `size`, `chunks`, `sha256`. Legacy alias `file.start` is accepted by the validator/parser. |
| `file.accept` | Receiver → Sender | `transferId`; sent only after explicit local acceptance. |
| `file.chunk` | Sender → Receiver | `transferId`, `index`, Base64 `data` (≤ 32 KiB decoded). |
| `file.ack` | Receiver → Sender | `transferId`, `index`; application-level acknowledgement after the Rust receiver accepted (or idempotently recognized) the chunk. |
| `file.finish` | Sender → Receiver | `transferId`, `sha256`; sender sends only after all chunks were acknowledged. |
| `file.complete` | Receiver → Sender | `transferId`, `sha256`; sent only after Rust verification and promotion from quarantine. The sender reports success only after this authenticated confirmation matches. |
| `file.cancel` | Either side | `transferId`; explicit cancellation/decline. Legacy alias `file.reject` is accepted. |
| `file.error` | Either side | `transferId`, allowed `code` (`busy`, `declined`, `cancelled`, `no_space`, `io_failure`, `invalid_transfer`, `invalid_chunk`, `hash_mismatch`, `size_mismatch`, `timeout`, `protocol_error`, `unsupported`), optional bounded message. |

Sender rules:

- A fresh random transfer ID is generated for each file offer; a fresh message ID is
  generated for every envelope including retransmissions.
- SHA-256 is computed from the file bytes before the offer. The file size and hash are
  rechecked from the share handoff before sending.
- Chunks are ordered `0...chunks-1`, exactly 32 KiB except the final chunk. Only one chunk
  is in flight until `file.ack` arrives. Out-of-order/stale/future acknowledgements,
  duplicate accepts, wrong transfer IDs and wrong complete digests fail closed or are
  ignored without advancing state as appropriate.
- Offer, chunk and finish timeouts retransmit the same payload/index with a new message
  ID, at most three total attempts (initial send plus two retries). Exhaustion sends
  `file.cancel` when the authenticated session is still usable and marks the file failed.
- No file is marked successful before a matching `file.complete`. A disconnect, error,
  rejection or local cancel never produces a success state.
- The protocol has no mid-file resume. After an app termination or disconnect, the
  persisted state is reconciled as interrupted/failed and retry restarts only unfinished
  files from the beginning.

Receiver rules:

- Offers are held as display-only until the user taps accept. `IOSFileQuarantineReceiver`
  reuses the Rust `FileTransferReceiver`; acceptance checks free disk space (file size
  plus 1 MiB headroom) before opening a private `.part` file.
- Rust validates every chunk index, length and sequential order and incrementally hashes
  bytes before Swift writes them to quarantine. An exact retransmission of the last chunk
  returns a disposition flag (`accept_chunk_ex`), is acknowledged again, and is not
  appended twice. A conflicting duplicate, gap, oversized chunk or stale chunk discards
  the receiver and quarantine file and sends `file.error`.
- `file.finish` requires the expected SHA-256. The receiver independently hashes the
  quarantine file on disk (size and SHA-256) and Rust also verifies the incremental
  stream receipt; only when both succeed is the file moved into Received Files and
  `file.complete` sent. Duplicate
  `file.finish` after success is answered with `file.complete` from a bounded recent
  completion cache without rewriting the file. A legacy sender (Windows/Android
  streaming flow) ends with `file.complete` instead; the authenticated message with a
  matching transfer ID is accepted as the completion signal for the active incoming
  offer, runs the same Rust verification and promotion, and sends no extra reply.
- Incoming transfers while another job/transfer is active are answered with `file.error`
  code `busy`. Invalid transfer IDs are rejected; inconsistent messages fail the active
  transfer and discard quarantine data.

## BLE transport, fragmentation, and buffering

Every Noise message on the iOS and Windows BLE paths (handshake control messages and
encrypted application frames) uses the shared Rust framing (`core/src/ble_fragment.rs`):

```
0x01: single packet, complete message follows
0x02: first fragment, 2-byte big-endian total length, message bytes
0x03: middle fragment, message bytes
0x04: last fragment, message bytes, completes the message
```

- Maximum message size 65535 bytes, minimum complete message 3 bytes; packet size
  4..4096 bytes and never above the negotiated ATT limit (central write payload or
  peripheral notification limit). A limit below 4 bytes fails the session closed.
- Logical file chunks are 32 KiB to remain compatible with the shared Rust receiver and
  the `ecosys/1` envelope limit. Fragmentation ensures that each BLE packet respects the
  negotiated ATT payload limit; the logical chunk is never sent in plaintext or over a
  fallback transport.
- The reassembler rejects unknown kinds, gaps, duplicates, missing starts, non-canonical
  lengths, empty fragments, packets over 4096 bytes and messages over 65 535 bytes, resets
  its buffer and fails the Noise session. Framing is not a security boundary; the
  reassembled message still passes Noise authentication and Rust envelope validation.
- Outbound buffering is bounded: one Noise message is fragmented at a time and at most
  eight messages wait in the queue. The BLE central prefers Write Without Response when
  the peer characteristic supports it and checks `canSendWriteWithoutResponse` /
  `peripheralIsReady(toSendWriteWithoutResponse:)` for flow control (10 ms retry), falling
  back to Write With Response only for characteristics without write-without-response,
  where it advances in `didWriteValueFor`. The peripheral role handles batched write
  requests in order and responds once per callback; it respects `peripheralManagerIsReady`
  for notifications and yields back to the run loop. BLE ATT write success is never
  treated as `file.ack`.

Both peers (iPhone or Windows) use this framing. Older builds that exchange raw unfragmented
Noise messages or a different framing over BLE fail closed during the handshake; there is no
unfragmented or plaintext fallback. Windows scans for nearby unpaired devices with an active
BLE advertisement watcher and connects to `ble:<address>` devices by Bluetooth address; the
iOS central connects to Windows the same way as to another iPhone. The Windows receiver
sends `file.ack` per persisted chunk and answers `file.finish` with `file.complete`; its
legacy sender flow ends with `file.complete`, which the iOS receiver accepts as completion.
Android has no BLE transport and is therefore not reachable from iOS.

## Background behavior and iOS limits

- `Info.plist` declares `bluetooth-central` and `bluetooth-peripheral` background modes.
- `CBCentralManager` and `CBPeripheralManager` are created with restore identifiers and
  implement `willRestoreState` to recover services/peripherals and restart advertising or
  service discovery. A service-filtered scan is used for transfer discovery so
  CoreBluetooth can deliver background scan results.
- Noise session keys are intentionally memory-only. A restored BLE link never resumes an
  old Noise session; it must complete a fresh Noise-XX handshake. If the app was
  terminated mid-transfer, the persisted job is marked interrupted and the UI offers a
  clean retry from the start of unfinished files.
- Background BLE is best effort, not a guarantee. iOS can suspend or terminate the app,
  throttle BLE, or stop background execution when resources are needed. There are no
  private APIs or unsupported background tricks.
- Live Activities are display-only. ActivityKit does not perform the transfer and does
  not guarantee background execution time. Live Activity updates are throttled by the
  coordinator because iOS limits update frequency; the system can hide or expire Live
  Activities based on user settings and resource conditions.
- The Share Extension transfer runs only while the sheet stays in the foreground and the
  app is not switched away; closing the sheet or leaving it aborts the transfer and
  deletes the private session files. The main app's own transfer is likewise explicit:
  the user picks files, selects a device, and taps „Jetzt teilen“ before any file byte is
  sent.

## Design system

- The iOS app, the Share Extension and the Live Activity share one visual language that
  matches the Windows client (`windows/Ecosys.Windows/UI/Theme.cs`) and the Android app
  (`android/app/src/main/res/values/colors.xml`, `dimens.xml`): deep emerald background
  gradient with soft green/teal glow, clear glass cards, mint accent, teal send accent and
  semantic success/warning/error tones.
- `ios/Ecosys/EcosysTheme.swift` is the single source of tokens and shared building blocks
  for the app and the Share Extension (the WidgetKit target does not compile this file and
  keeps a local copy of the same palette):
  - adaptive light/dark colours for text (`ink`, `muted`, `faint`), accents (`accent`,
    `accentStrong`, `teal`, `onAccent`), surfaces (`surface`, `cardFill`, `cardFillStrong`,
    `glassStroke`, `line`, `shadow`), gradients (`backgroundGradient`, `heroGradient`,
    `cardGradient`, `primaryButtonGradient`, `sendButtonGradient`,
    `disabledButtonGradient`) and tone surfaces/borders; text pairs meet WCAG AA contrast in
    both appearances.
  - `EcosysFont`: rounded relative text styles (Dynamic Type) instead of fixed point sizes.
  - `liquidGlass(cornerRadius:)` / `ecosysCard(cornerRadius:)`: Liquid Glass on iOS 26 and
    up, otherwise material plus emerald card gradient, top-lit border and soft shadow.
  - `EcosysSectionLabel`, `EcosysBanner`, `EcosysIconTile`, `EcosysTone` and the button
    styles `EcosysPrimaryButtonStyle` (mint gradient, dark text, 50 pt minimum height),
    `EcosysSecondaryButtonStyle` and `EcosysDestructiveButtonStyle` (44 pt minimum touch
    target).
- `ContentView.swift` and `TransferView.swift` use the new look for hero, status, security,
  file, clipboard, NFC, secure-text, nearby-device, known-peer, SAS-overlay and incoming /
  outgoing transfer cards. All existing German texts and actions are unchanged; empty,
  connected, progress, success, warning and error states use `EcosysBanner`/`EcosysTone`.
- `ShareSheetTransferView.swift` uses the same tokens and components; the UIKit import
  screen in `ShareViewController.swift` uses adaptive colours and Dynamic-Type-scaled fonts
  (`UIFontMetrics`, `adjustsFontForContentSizeCategory`).
- State changes animate with short spring/snappy transitions and numeric percent
  transitions; when Reduce Motion is enabled, animations are disabled. Percentage and code
  fields keep monospaced digits. Buttons keep light/medium/success/warning/error haptics.
- Accessibility: section labels carry the header trait, combined rows/banners expose one
  VoiceOver label, decorative icons are hidden, the SAS code and NFC buttons have explicit
  labels/hints, and interactive controls are at least 44 pt tall.
- Status: implemented in source only. No Xcode/Swift toolchain was available in the
  workspace, so the Swift sources and project files were checked statically; the `build-ios`
  workflow must compile the app, Share Extension and widget and run `EcosysTests`, and the
  new look still needs a visual check on device/simulator in light and dark mode and with
  larger text sizes.

## Live Activity and UI

- New WidgetKit extension target `EcosysWidgets` with `TransferActivityAttributes`,
  lock-screen presentation, Dynamic Island compact/minimal/expanded presentations and a
  `LiveActivityIntent` cancel button (`CancelTransferActivityIntent`).
- Content state: Ecosys/peer name, status (connecting, awaiting confirmation, waiting for
  accept, transferring, verifying, completed, failed, cancelled), filename, transferred
  and total bytes, percent, progress bar and optional cancel action.
- Status changes update the activity; completion/failure/cancellation end it with a short
  dismissal policy. Progress updates are throttled and final state is forced.
- Cancel intent writes the pending job ID to `UserDefaults.standard` and posts a notification;
  the coordinator consumes it immediately or on next activation and only cancels when the
  ID matches the active transfer. Stale cancel requests never cancel a newer job.
- UI states: Auftrag übernommen, Suche nach Geräten, Gerät ausgewählt, Verbindung wird
  aufgebaut, SAS-Verifizierung erforderlich, Sichere Verbindung hergestellt, Datei wird
  übertragen, Transfer abgeschlossen, Transfer fehlgeschlagen, Transfer abgebrochen.
  Multi-file progress lists every item and its state. Incoming offers show accept/reject
  controls, receive progress, saved path status and errors.
- The Live Activity uses the same dark emerald / mint palette (local `WidgetTheme` tokens):
  emerald lock-screen background, mint progress bar, mint/teal status icons, rounded
  Dynamic-Type-friendly fonts and a red-tinted cancel control; the Dynamic Island uses mint
  accents and monospaced digits for the percent value.

## Security and error handling

- No file bytes or file messages are exchanged before Noise authentication and the
  centralized authorization gate (`canSend && isNoiseAuthenticated &&
  areApplicationFramesReady && hasAuthenticatedSession`).
- BLE IDs/UUIDs are only discovery/rate-limit keys, never identity. Pins are remote Noise
  static public keys in the device-only Keychain. Without an App Group or shared keychain
  access group, the Share Extension has its own Keychain identity and pin/recency store;
  the main app and the extension do not share Noise pins with each other (each side's
  first pairing with the other binary requires SAS).
- Every new BLE subscription or L2CAP channel is treated as a fresh transport: the
  responder discards any old Noise session, pending SAS state, queued fragments and
  L2CAP channel before starting the new Noise-XX responder handshake. This prevents an
  authenticated main-app session from an earlier in-app pairing from rejecting the Share
  Sheet's new Noise-XX handshake as an invalid encrypted frame (the old code answered
  with „Authentifizierter Frame ungültig: Der Rust-Sicherheitskern hat den Vorgang
  abgelehnt (2)“). A GATT unsubscribe from an old link never tears down an active L2CAP
  session, and switching devices resets the Noise state.
- iPhone↔iPhone transfers use an optional CoreBluetooth L2CAP connection-oriented channel
  as a faster BLE transport. The iOS peripheral publishes a PSM (2-byte read-only
  characteristic `6E6F4D4F-0005-4D4F-4D4F-45434F595300`); the iOS central reads it and
  opens the channel. Both sides wrap every Noise message (handshake control and encrypted
  frames) with a 4-byte big-endian length prefix (`L2CAPStreamCodec`) and reuse the same
  Rust Noise handshake, confirmations, SAS/pin policy and `file.*` flow. Windows peers and
  older builds have no PSM characteristic and keep using GATT; if the channel does not
  open within 4 s or the handshake does not complete within 6 s, the central falls back
  to the GATT fragment transport (`BLEFragmentCodec`). All security checks are identical
  on both transports; L2CAP carries only opaque handshake/encrypted bytes. The responder
  accepts the L2CAP channel even when `CBL2CAPChannel.peer` is nil or not a `CBCentral`
  (the peer is only used as a rate-limit key). A GATT subscription that arrives while
  L2CAP is active is remembered without closing L2CAP; if L2CAP closes later, the
  responder resumes the Noise-XX handshake on GATT. The GATT subscribe and L2CAP open of
  one connection count as one pairing attempt (`tryAcquireTransportStep`, 30 s dedupe
  window) instead of using two of the five attempts per peer per ten minutes, and a late
  L2CAP PSM callback re-adds the service with the PSM characteristic. The ready text
  shows the active transport (`L2CAP` or `BLE-GATT`). Windows has no L2CAP API, so
  iOS→Windows stays on GATT.
- SAS rejection, timeout or missing mutual confirmation never authorizes a session.
- Error cases covered in code/UI: Bluetooth off/unavailable, device unreachable/timeout,
  mid-transfer disconnect, SAS rejected/timeout, invalid transfer ID, manipulated
  manifest, wrong size/SHA-256, missing/duplicate chunks, insufficient disk space, app
  termination/restart, duplicate share job, explicit user cancellation and peer cancel.
- Security architecture references consulted: `VERSCHLÜSSLUNG.MD`, `protocol/security.md`,
  `docs/security-m2-fail-closed.md`, `docs/secure-session-engine-m2.md`,
  `docs/adr/ADR-001-secure-core-noise-xx.md`. No separate `verschlüsselung.md` file or
  security-audit skill/document exists in the repository or account; these documents
  contain the available security requirements and audit findings. Fail-closed validation,
  bounded parsers, no BLE-ID identity, zeroization/freeing of native buffers, pinned
  Keychain trust, explicit SAS and quarantine-before-publish are applied here.

## Tests and verification status

Added XCTest coverage under `ios/EcosysTests/`:

- `ShareHandoffTests`: manifest validation/path traversal/traversal names and symlinks,
  size limits, bounded copy, staging/pending/claim-once/delete lifecycle, duplicate
  transfer ID rejection, tampered manifest/file rejection, local outgoing job builder
  (limits, folder/symlink rejection, cleanup) and standard-defaults cancel-channel
  round-trip.
- `BLEFragmentationTests`: shared-framing fragmentation (single/first/middle/last),
  reassembly and strict rejection of invalid/stale/out-of-order/overflow fragments.
- `IOSFileTransferProtocolTests`: chunk math, protocol wire parser for all `file.*`
  messages and hostile inputs, authorization gate and transfer-ID binding.
- `IOSFileTransferStateTests`: chunker/SHA-256, chunk source ordering and errors, sender
  state machine happy path/duplicates/timeouts/retries/cancel/errors, persistence and
  relaunch reconciliation.
- `IOSFileTransferTests`: Rust quarantine receiver accept/duplicate-last-chunk/hash
  verification/error cleanup/insufficient space, stale `.part` cleanup and Rust encoder
  round-trips/sanitization/rejection.
- `TransferSecurityBoundaryTests`: SAS derivation/format, declined/missing confirmation
  rejection, tampered/foreign confirmation rejection, explicit mutual confirmation,
  Noise-key pinning and pinned reconnect, file-data authorization boundaries,
  15-minute SAS-skip trust policy and bounded recency store.

Rust core tests (`cargo test --manifest-path core/Cargo.toml --all-targets`) pass with
63 tests, including file receiver duplicate handling, the Windows `file.ack` encoder and
duplicate-chunk disposition, and new file-message validation/FFI. The Windows projects
(`Ecosys.Windows`, `Ecosys.SelfTest`) build on Linux with .NET 8 (`EnableWindowsTargeting`)
with 0 warnings and 0 errors; the Windows self-test was not executed there.

**Not verified in the implementation environment:** This workspace has no macOS, Xcode,
Swift compiler, iOS simulator, signing setup or physical iPhones. Therefore the iOS
build/XCTest/Xcode target changes could not be compiled or run here, and no real
Bluetooth/CoreBluetooth/ActivityKit transfer was executed. The GitHub Actions iOS
workflow must build the Rust iOS libraries, run the Swift tests and build the app/widget;
physical iPhone-to-iPhone validation (including background and Live Activity behavior)
remains required before claiming production readiness.
