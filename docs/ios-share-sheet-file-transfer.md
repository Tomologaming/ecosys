# iOS Share-Sheet File Transfer (iPhone to iPhone)

**Scope:** iPhone/iPad to iPhone/iPad over the existing Ecosys iOS Share Sheet.
**Out of scope:** Windows and other platforms. Windows remains unchanged.

## Implemented flow

1. The Share Sheet extension imports selected files, images or text into the protected
   App Group container `group.com.tomologaming.ecosys` under
   `TransferInbox/staging/<uuid>/`.
2. Each item is stored as `items/<item-uuid>.bin`. The original filename is only a
   validated display field in `manifest.json` and is never used as a filesystem path.
   The extension writes the manifest and atomically moves the complete directory to
   `TransferInbox/pending/<transfer-id>/`. It does not use Bluetooth or Noise.
3. The main app claims a pending job once with an atomic move to
   `TransferInbox/processing/<transfer-id>/`, validates the manifest, item list, regular
   files (no symlinks), sizes and SHA-256 digests before offering it.
4. The main app scans for Ecosys devices (iPhones advertise their user-facing device
   name alongside the private Ecosys service UUID; Bluetooth identifiers are discovery
   keys only), selects a device, runs the existing CoreBluetooth Noise-XX handshake and
   shows the SAS code for an unknown Noise static key. The user
   must explicitly confirm or reject. Pinned Noise keys can use the existing secure
   reconnect path. A selected device or a Bluetooth identifier is never a trust decision.
5. Only after `canSend`, authenticated Noise frames and an active authenticated session
   are all true does the coordinator send `file.offer`. Files are transferred per file
   with an explicit `file.accept`, application-level `file.ack`, bounded retries and
   authenticated `file.complete` confirmation.
6. The receiver sends an offer to the UI, obtains explicit acceptance, writes bytes only
   to a private quarantine `.part` file, verifies the exact size and SHA-256 in Rust, and
   moves the verified file into `Documents/Received Files/` with collision-safe naming.
   Quarantine data is deleted on cancel, error, discard or stale-launch cleanup.

## Share Extension activation and handoff

- Supported inputs: normal files, images, movies and text. Images and files are imported
  through `NSItemProvider` file/data representations; plain text is represented as a
  `.txt` item so it uses the same authenticated file path.
- Manifest fields: version, random transfer ID, creation timestamp, per-item random UUID,
  display filename, content type, byte count, SHA-256 and kind (`file`/`text`).
- Limits: at most 32 items, 100 MiB per file, 1 MiB per text item and 512 MiB total;
  manifest at most 64 KiB. Filenames reject path separators, `..`, leading dots, colons,
  control characters, surrounding whitespace and names over 255 UTF-8 bytes. Content
  types are restricted to an ASCII MIME token character set. Timestamps more than five
  minutes in the future are rejected.
- Closing the Share Sheet keeps a finalized pending job. Panic deletes only staging or a
  still-pending job; a job already claimed by the main app is owned by the app coordinator.
  Abandoned staging directories older than one hour are garbage-collected by the main app
  on launch and by the extension at import start.
- iOS does not guarantee that a Share Extension can launch its containing app.
  `extensionContext.open(ecosys://transfer/<id>)` is a best-effort convenience. The
  persistent App Group job and URL scheme guarantee that the app claims the job on launch,
  foreground activation, `onOpenURL`, or when the user taps „Share-Auftrag prüfen“.
- App Group storage uses `FileProtectionType.completeUntilFirstUserAuthentication` and is
  excluded from backups. The main app revalidates every file and hash independently of
  the extension.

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
  completion cache without rewriting the file.
- Incoming transfers while another job/transfer is active are answered with `file.error`
  code `busy`. Invalid transfer IDs are rejected; inconsistent messages fail the active
  transfer and discard quarantine data.

## BLE transport, fragmentation, and buffering

Every Noise message on the iOS BLE path (handshake control messages and encrypted
application frames) is split into GATT-sized packets:

```
[flags: 1][fragment index: 2][payload: n]
```

- `flags` bit 0 = start, bit 1 = last; bits 2–7 must be zero.
- Fragment index is big-endian and must be strictly sequential.
- `n` is at most the currently negotiated ATT write limit (central role, with-response) or
  notification limit (peripheral role) minus the 3-byte header. No BLE write or
  notification is ever larger than the negotiated limit. A limit below 4 bytes fails the
  session closed.
- Logical file chunks are 32 KiB to remain compatible with the shared Rust receiver and
  the `ecosys/1` envelope limit. Fragmentation ensures that each BLE packet respects the
  negotiated ATT payload limit; the logical chunk is never sent in plaintext or over a
  fallback transport.
- The reassembler rejects reserved flags, gaps, duplicates, stale fragments, unexpected
  starts, invalid packet lengths and messages over 65 537 bytes, resets its buffer and
  fails the Noise session. Framing is not a security boundary; the reassembled message
  still passes Noise authentication and Rust envelope validation.
- Outbound buffering is bounded: one Noise message is fragmented at a time and at most
  eight messages wait in the queue. The central path sends with response and advances in
  `didWriteValueFor`; the peripheral path respects `peripheralManagerIsReady` and yields
  back to the run loop. BLE ATT write success is never treated as `file.ack`.

Both iPhones must use this build's fragmentation framing. Older iOS builds that exchange
raw unfragmented Noise messages over BLE fail closed during the handshake; there is no
unfragmented or plaintext fallback. Windows BLE GATT uses its own Rust application-frame
framing (`core/src/ble_fragment.rs`, packet kinds `0x01`..`0x04`) and raw handshake/control
messages, and Windows/Android use the separate `file.start`/`file.accept`/`file.chunk`/
`file.complete` flow; these are not compatible with the iOS `[flags][index]` framing or the
iOS Share-Sheet `file.offer`/`file.ack`/`file.finish`/`file.complete` flow, so mixed
iOS-to-Windows BLE sessions and mixed-platform file transfer fail closed. A future
cross-platform capability negotiation can restore mixed-platform BLE interoperability.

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
- A Share Extension cannot reliably launch its host app on iOS; the job remains durable
  in the App Group and is claimed on the next app launch/foreground/URL open.

## Live Activity and UI

- New WidgetKit extension target `EcosysWidgets` with `TransferActivityAttributes`,
  lock-screen presentation, Dynamic Island compact/minimal/expanded presentations and a
  `LiveActivityIntent` cancel button (`CancelTransferActivityIntent`).
- Content state: Ecosys/peer name, status (connecting, awaiting confirmation, waiting for
  accept, transferring, verifying, completed, failed, cancelled), filename, transferred
  and total bytes, percent, progress bar and optional cancel action.
- Status changes update the activity; completion/failure/cancellation end it with a short
  dismissal policy. Progress updates are throttled and final state is forced.
- Cancel intent writes the pending job ID to App Group defaults and posts a notification;
  the coordinator consumes it immediately or on next activation and only cancels when the
  ID matches the active transfer. Stale cancel requests never cancel a newer job.
- UI states: Auftrag übernommen, Suche nach Geräten, Gerät ausgewählt, Verbindung wird
  aufgebaut, SAS-Verifizierung erforderlich, Sichere Verbindung hergestellt, Datei wird
  übertragen, Transfer abgeschlossen, Transfer fehlgeschlagen, Transfer abgebrochen.
  Multi-file progress lists every item and its state. Incoming offers show accept/reject
  controls, receive progress, saved path status and errors.

## Security and error handling

- No file bytes or file messages are exchanged before Noise authentication and the
  centralized authorization gate (`canSend && isNoiseAuthenticated &&
  areApplicationFramesReady && hasAuthenticatedSession`).
- BLE IDs/UUIDs are only discovery/rate-limit keys, never identity. Pins are remote Noise
  static public keys in the device-only Keychain.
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
  transfer ID rejection, tampered manifest/file rejection.
- `BLEFragmentationTests`: ATT-sized fragmentation, big-endian indices, reassembly and
  strict rejection of invalid/stale/out-of-order/overflow fragments.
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
  Noise-key pinning and pinned reconnect, file-data authorization boundaries.

Rust core tests (`cargo test --manifest-path core/Cargo.toml --all-targets`) pass with
49 tests, including file receiver duplicate handling and new file-message validation/FFI.

**Not verified in the implementation environment:** This workspace has no macOS, Xcode,
Swift compiler, iOS simulator, signing setup or physical iPhones. Therefore the iOS
build/XCTest/Xcode target changes could not be compiled or run here, and no real
Bluetooth/CoreBluetooth/ActivityKit transfer was executed. The GitHub Actions iOS
workflow must build the Rust iOS libraries, run the Swift tests and build the app/widget;
physical iPhone-to-iPhone validation (including background and Live Activity behavior)
remains required before claiming production readiness.
