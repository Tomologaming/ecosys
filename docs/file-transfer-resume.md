# Resuming interrupted file transfers

Ecosys can continue an interrupted file transfer instead of starting from zero.
The wire flow stays `file.offer` / `file.accept` / `file.chunk` / `file.ack` /
`file.finish` / `file.complete` inside the authenticated Noise XX session,
after the existing SAS confirmation and sender binding. SHA-256 and size are
still verified over the complete file before it is published.

## What the receiver persists

After the user explicitly accepts an offer, the receiver keeps one durable
record per transfer (JSON in the platform data directory) and the private
partial `.part` file in the quarantine folder.

Record fields (camelCase JSON, matching `TransferResumeRecord` in
`core/src/file_transfer.rs`):

| Field | Meaning |
|---|---|
| `version` | Record schema version (`1`) |
| `transferId` | Offered transfer ID |
| `fileName` | Offered display name |
| `size` | Exact file size in bytes |
| `chunks` | Exact number of 32 KiB chunks |
| `sha256` | Offered lowercase SHA-256 of the complete file |
| `receivedChunks` | Number of chunks already accepted and written |
| `senderId` | Stable `noise-…` ID of the bound sender device |
| `partialPath` | Absolute path of the `.part` file inside quarantine |
| `updatedAtMs` | Unix time in milliseconds of the last update |

Every accepted chunk updates the record atomically. The partial file is never
moved into `Received Files` / `Downloads/Ecosys` until the final size and
SHA-256 check succeeds.

## Resume flow

1. After a disconnect, standby, app close or restart, the receiver keeps the
   partial file and record (up to the retention period).
2. The sender re-sends `file.offer` with the **same** transfer ID and the same
   `fileName`, `size`, `chunks` and `sha256` from its persisted outgoing job.
3. The receiver looks up its record and accepts only when all of these match:
   authenticated sender ID, transfer ID, file name, size, chunk count and
   SHA-256, and the partial file exists with the exact expected length.
4. `file.accept` carries an optional `offset` field: the number of chunks the
   receiver already persisted. A fresh accept omits it or sends `0`.
5. The receiver replays the persisted prefix through the Rust receiver
   (re-hashing without rewriting), then appends new chunks from `offset`.
6. The sender starts at chunk `offset` and sends only the missing chunks.
7. `file.finish` / `file.complete` and the final whole-file SHA-256 check are
   unchanged. After success the record and partial file are deleted.

Peers that do not support resume ignore the optional `offset` field and always
accept from chunk 0. An updated sender that receives no offset also starts at
chunk 0, so mixed versions still transfer files.

## Security rules

- Resume requires the same bound device key (the sender ID is derived from the
  authenticated Noise static key) **and** the same transfer ID.
- A different device presenting the same transfer ID never sees or resumes the
  old partial file; the offer is handled as a fresh file.
- If size, chunk count, file name or SHA-256 changed, the stored record and
  partial file are deleted and the user is asked again with a normal offer.
- A failed final size/SHA-256 check deletes the partial file and record and
  never publishes the file.
- Duplicate chunks, gaps, stale indices and malformed records still fail
  closed in the Rust core.
- Only explicit user acceptance creates a partial file. Resume never opens the
  file automatically; a verified file is only published, not opened.
- No new entitlements or App Groups are used. iOS sideloads with a free Apple
  ID keep the existing local Application Support storage and file protection.

## UI

Windows (`windows/Ecosys.Windows`) and iOS (`ios/Ecosys`) show interrupted
transfers in a list with file name, progress and **Resume / Fortsetzen** and
**Discard / Verwerfen**. When the user sends a file that matches an interrupted
outgoing job, the app offers to resume it with the same transfer ID. German
and English labels are available for the new controls.

## Cleanup

- Completed, discarded, cancelled or mismatched transfers delete both record
  and partial file immediately.
- Records older than 7 days (`RESUME_MAX_AGE_MS`) are pruned on start and when
  the list is refreshed; their partial files are deleted as well.
- Orphaned `.part` files without a valid record are removed on start.
- The user can discard any interrupted transfer from the list at any time.

## Client status

- **Rust core:** `TransferResumeRecord`, `encode_file_accept_offset`, receiver
  offset query and FFI exports are implemented and covered by Rust tests.
- **Windows client:** implemented in source and builds (`dotnet build` with
  `EnableWindowsTargeting`); WinForms UI and Bluetooth flow still need a run on
  Windows 11.
- **iOS client:** implemented in Swift source with unit tests; Xcode compile
  and on-device validation are pending (no Xcode toolchain in the build
  workspace).
- **Android:** not part of this change.
- **CLI, Linux, macOS:** these clients are not present on the current `main`
  branch (they live in separate open pull requests). They do not use the
  resume flow yet; only the Rust core API is ready for them.
