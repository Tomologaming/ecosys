# Ecosys Security and Pairing Protocol

**Status:** Normative target design, partially implemented. The implementation snapshot below is
as of 30 December 2026.
**Canonical architecture:** `VERSCHLÜSSLUNG.MD` and ADR-001.

## Security goals

- Bluetooth discovery and transport connectivity never imply identity or authorization.
- Application payloads are accepted only after an authenticated encrypted session exists.
- The same session protocol works over GATT, L2CAP, RFCOMM, Wi-Fi/LAN and USB.
- Unknown or incompatible peers fail closed. There is no plaintext fallback for sensitive data.

## Cryptographic protocol

Ecosys v1 uses the audited Noise implementation `snow` with the exact pattern and suite:

`Noise_XX_25519_ChaChaPoly_BLAKE2s`

Do not implement cryptographic primitives, Noise message processing, nonce management, or key
derivation manually.

- Curve25519 ephemeral and static DH keys are provided by Noise.
- ChaCha20-Poly1305 protects handshake payloads and transport messages.
- BLAKE2s provides the Noise handshake hash and HKDF used by the specified SAS derivation.
- A fresh Noise handshake is required for every connection.
- The prologue is the UTF-8 bytes of `ecosys/1` followed by the canonical Ecosys service UUID bytes.
- The current native live iOS handshake uses empty payloads in all three Noise messages. Application
  HELLO, device labels and user content are not exchanged in plaintext during the handshake.
- Any future HELLO metadata must be sent only as an encrypted application frame after authorization.
- Device names and other identifying metadata MUST NOT be included in BLE advertisements.

This replaces the earlier, incompatible ECDSA-P256/ECDH-P256/AES-GCM proposal. Do not mix the two
designs or introduce a second custom handshake.

## Handshake and authentication

Use Noise XX in the prescribed role order:

1. Initiator sends Noise message 1 (`e`).
2. Responder sends Noise message 2 (`e, ee, s, es`) with an empty payload in the current native
   implementation.
3. Initiator sends Noise message 3 (`s, se`) with an empty payload in the current native
   implementation.
4. Both sides complete Noise and obtain the remote static public key and handshake hash.
5. Each side checks the remote static public key against its local trust store.
6. A previously unknown key requires explicit user confirmation using the short authentication
   string below. A rejected or mismatched confirmation closes the connection and stores nothing.
7. Only after the handshake and required trust decision are complete may the session enter
   `authenticated`.

A Bluetooth address, advertised service UUID, local name, device ID string, or successful GATT
connection is never proof of identity.

## First-time pairing and trust

For a new peer, derive the comparison code exactly as specified:

- Input key material: Noise handshake hash.
- KDF: HKDF-BLAKE2s.
- Info: UTF-8 `ecosys/sas/1`.
- Display: first four output bytes interpreted as an unsigned big-endian integer modulo
  100,000,000, formatted as eight digits in two groups of four.

Both users must compare the codes and explicitly confirm. A mismatch, timeout, rejection,
disconnect, or malformed handshake aborts pairing. The live adapters enforce an overall pairing
deadline: 30 seconds for the iOS Noise handshake plus up to 90 seconds for SAS/mutual confirmation,
120 seconds for Android RFCOMM, and 90 seconds for Windows RFCOMM/BLE.

Each native transport also applies a process-local throttle of five connection/pairing attempts per
peer identifier in a rolling ten-minute window. The peer table is bounded to 256 identifiers and
expired entries are pruned. These identifiers (Bluetooth address, CoreBluetooth UUID, or Windows
device ID) are untrusted rate-limit keys only: they are not cryptographic identities and can be
spoofed or changed. The in-memory throttle resets when the app process restarts, so it is a
best-effort abuse control, not a substitute for OS-level controls or authenticated identity checks.

Trust is pinned to the remote Noise static public key (32 bytes), never to a Bluetooth address or
display name. A changed key for a known device is a hard warning and MUST NOT silently replace the
stored key. Store local static private material only in the platform's protected secret store;
never log or export it.

## Encrypted transport

After Noise and pairing authorization complete, use its two directional transport cipher states
for every application message. Let the audited Noise implementation manage AEAD nonces and message
counters.

- No application message is sent or accepted before authentication.
- No custom AES-GCM wrapper, ad-hoc nonce format, or plaintext compatibility fallback is permitted.
- Authentication-tag failure, replay/out-of-order state errors, malformed frames, size-limit
  violations, and protocol-version mismatch abort the session.
- A fresh handshake creates fresh ephemeral keys and transport state. Closing a session discards
  its cipher states and ephemeral secrets.
- Apply bounded message sizes and strict parser limits before allocating or processing payloads.

The transport adapter only moves opaque bytes. Framing and reassembly must not parse application
payloads before the secure session layer authenticates and decrypts them.

## Session states

```text
disconnected
    -> transport.connected (untrusted)
    -> noise.handshaking
    -> pairing.pending (unknown key only)
    -> authorization.granted (pinned-key match or explicit SAS approval)
    -> authenticated
    -> secure
    -> closed
```

Only `secure` sessions may exchange application-level messages. A failed or rejected transition
closes the session. There is no transition from a failed handshake to plaintext operation.

## Required implementation safeguards

- Use the exact `snow` Noise suite; pin and audit dependencies.
- Keep long-term static private keys in Keychain, Android Keystore, Windows CNG/DPAPI-backed
  storage, or the corresponding platform secret store.
- Zeroize temporary secret material where supported by the selected library and platform.
- Never log private keys, session keys, SAS derivation material, file contents, or sensitive metadata.
- Enforce one active session per peer, handshake timeouts, per-peer attempt throttles, and bounded frame/message sizes.
- Fuzz frame and message parsers; test handshake failure, MITM, replay, truncation, tampering,
  disconnects, and key changes.
- Require a structured cryptographic review before production release.

## Implementation status (4 December 2026)

The shared Rust core implements Noise XX, SAS derivation, encrypted mutual CONFIRM_PAIR, pinned-key authorization, an authorized SecureSession, authenticated frame helpers, bounded stream framing, BLE fragment framing, ecosys/1 schema validation, sender binding to the remote Noise static key, replay protection, bounded text/receipt/file encoders, the consent-gated `FileTransferReceiver` and a bounded delivery-receipt ledger.

- Android: JNI + Android Keystore; live RFCOMM Noise XX/SAS and authenticated encrypted-frame I/O. Incoming envelopes are validated in Rust and routed to the Android UI only after sender binding and replay checks. Consent-gated file transfer runs over RFCOMM with private quarantine, Rust chunk validation, SHA-256 verification and failure cleanup. RFCOMM connection attempts are throttled per Bluetooth address.
- iOS/iPadOS: Swift C ABI + device-only Keychain; live CoreBluetooth Noise XX/SAS and authenticated encrypted-frame I/O. Missing identity records fail closed if trust pins remain; BLE connection attempts are throttled per CoreBluetooth peer UUID. iPhone-to-iPhone Share-Sheet file transfer (quarantine, Rust receiver state machine, authenticated `file.*` protocol, BLE fragmentation) is implemented in source; iPhone↔iPhone additionally tries a CoreBluetooth L2CAP connection-oriented channel (PSM exchanged in a read-only characteristic; 4-byte length-prefixed Noise messages, same Rust Noise core) and falls back to GATT for Windows/older peers or on failure. A fresh GATT subscription or L2CAP channel always discards old Noise/SAS state before a new responder handshake, so an earlier in-app session cannot reject a Share-Sheet handshake. A LocalSend-inspired WLAN/LAN fast path is also implemented in source: `LANTransport.swift` provides the HTTP-style discovery probe, `/24` subnet scan, an `NWListener` in the main app (answers probes, accepts Noise responder sessions while the app is active) and a TCP Noise stream codec with the same two-byte big-endian framing as Windows RFCOMM; the Share Extension only scans and connects as initiator. No multicast/Bonjour, App Group or extra entitlement is used; both Info.plists declare `NSLocalNetworkUsageDescription`. CI build and unit tests passed on 30 December 2026; physical-device validation remains pending.
- Windows: C ABI + .NET wrapper + DPAPI CurrentUser; live RFCOMM/BLE GATT Noise XX/SAS and authenticated encrypted-frame I/O. Incoming envelopes are validated and routed to the Windows UI. Consent-gated file transfer is implemented in both directions over RFCOMM and fragmented BLE (including BLE sessions with iOS peers): offers need explicit approval, chunks are validated and hashed by Rust before quarantine writes, the receiver sends best-effort `file.ack` after each persisted chunk and answers `file.finish` with `file.complete`, SHA-256 and byte count are verified before publishing under a safe local name, and partial files are deleted on rejection, protocol error or disconnect. Every BLE Noise message (handshake and encrypted frames) is split/reassembled with the shared Rust transport framing; no raw handshake fallback exists. Scanning also uses an active BLE advertisement watcher for unpaired nearby devices and connects to them by Bluetooth address. RFCOMM and GATT connection attempts are throttled per OS device identifier. A LocalSend-inspired WLAN/LAN fast path is implemented in source: a `StreamSocketListener` on TCP port 53318 answers the unauthenticated `GET /ecosys/info` discovery probe and accepts inbound Noise responder sessions; a bounded scan of the local IPv4 `/24` probes port 53318 on up to 254 hosts. LAN peers are listed separately (`WLAN · schnelles lokales Netz`) and use the same Noise XX/SAS/pins, encrypted frames and file receiver; Windows firewall permission for private networks is required.
- Web Bluetooth: no Noise binding and no secure application-data path.

Validated receive-side hello, text and delivery-receipt messages are displayed on all native clients. User-initiated encrypted text sending is implemented on Android, Windows and iOS. Windows (RFCOMM and fragmented BLE) and Android (RFCOMM) implement consent-gated file transfer between each other (private quarantine, Rust receiver state machine, SHA-256 verification, failure cleanup, `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow). Text clipboard sharing is implemented in source on all three clients: `clipboard.state`/`clipboard.set` are validated and encoded in Rust, sent only through authenticated Noise frames, gated by explicit per-peer consent stored as a Noise-bound `noise-…` device ID allowlist, and protected against plaintext persistence/logging and echo loops; physical clipboard validation remains outstanding. The iOS Share-Sheet transfer below uses `file.offer`/`file.ack`/`file.finish`/`file.complete`; iOS and Windows share the same BLE framing for every Noise message as well as the receiver acknowledgement (`file.ack`) and finish (`file.finish` → `file.complete`) flow, while the iOS receiver also accepts a legacy `file.complete` from Windows/Android senders. Android has no BLE transport, so Android-to-iOS file transfer remains impossible. With the WLAN/LAN fast path on iOS and Windows (no LocalSend code; Apache-2.0-licensed LocalSend served only as product inspiration), LAN connections carry the same encrypted `file.*` flow over TCP; discovery metadata itself is unauthenticated and never authorizes a transfer. Physical-device validation, cross-platform file-transfer interoperability tests (including LAN), fuzzing and independent cryptographic review remain outstanding. This is not a production security certification.

## iOS Share-Sheet file transfer (15 December 2026)

The iPhone-to-iPhone path is implemented in source and adds the following security controls:

- No App Group is used. The Share Extension stages selected files/images/text in its own
  private temporary session directory with a validated manifest, bounded copies, SHA-256
  hashes, unsafe-filename/path/symlink rejection and atomic move from staging to pending,
  then runs the whole transfer itself in the foreground inside a compact SwiftUI view
  (device selection, Noise XX, SAS, explicit „Jetzt teilen“ button, progress warning). The
  session directory is deleted when the sheet closes; closing or leaving the sheet aborts
  the transfer. The main app separately stages files picked via `.fileImporter` or opened
  from other apps through the Share Sheet app row / „Öffnen in“ (`CFBundleDocumentTypes`
  for `public.data`/`public.content`, incoming `file://` URLs via `.onOpenURL`, batched
  for 250 ms and rejected while another transfer is active) in
  `Application Support/Ecosys/OutgoingInbox` (same layout, no App Group), claims the job
  exactly once, revalidates manifest and hashes, and deletes temporary data after success
  or explicit cancellation.
- In both entry points unknown Noise static keys require explicit mutual SAS confirmation;
  pinned Noise static keys skip SAS only within a 15-minute window after the last
  successful authorization (`IOSNoiseTrustPolicy` + local `IOSNoiseTrustRecencyStore`,
  recorded only after `authorize`). A missing stored key, expired window or future
  timestamp always requires SAS. Bluetooth identifiers are discovery and rate-limit keys
  only.
- The Share Extension has its own foreground limits (10 items, 10 MiB per file, 10 MiB
  total); the main app allows 32 items, 100 MiB per file and 512 MiB total.
- File data is exchanged only when `canSend`, authenticated Noise frames and an active
  authenticated session are all present. `IOSFileTransferAuthorization` centralizes this
  gate. The Rust core validates/encodes `file.*` envelopes and binds sender IDs to the
  authenticated remote Noise key; an invalid envelope fails the session closed.
- `file.offer`, `file.chunk`, `file.finish`, `file.cancel` and `file.error` are accepted
  only with matching transfer IDs. One chunk is in flight; the receiver sends an
  application-level `file.ack` only after Rust accepts the sequential chunk and quarantine
  persistence succeeds (exact duplicate last chunks are acknowledged without writing twice).
  BLE ATT acknowledgements are never treated as application acknowledgements. Offer, chunk
  and finish retries are bounded (three attempts) with new message IDs.
- The receiver uses the existing `IOSFileQuarantineReceiver`/Rust `FileTransferReceiver`.
  The file is hashed and size-checked in quarantine and promoted to `Received Files` only
  after verified `file.finish`; then `file.complete` is sent. The sender reports success only
  after authenticated `file.complete` with matching digest. Cancel/error/disconnect deletes
  quarantine data; no partial file is exposed or opened.
- BLE messages (including handshake control messages) use the shared Rust framing
  (`core/src/ble_fragment.rs`: kinds `0x01` single, `0x02` first with 2-byte total length,
  `0x03` middle, `0x04` last) so every write/notification respects the negotiated ATT
  limit and iOS/Windows peers interoperate. Reassembly is strict and fails closed on gaps,
  duplicates, missing starts, non-canonical lengths or oversize. Outbound transport buffering
  is bounded (one fragmented message at a time, queue of eight). The BLE central prefers
  Write Without Response with `canSendWriteWithoutResponse` / `peripheralIsReady` flow
  control and falls back to Write With Response only when the peer characteristic does not
  support it; the peripheral answers each batched write callback once. No plaintext or
  legacy fallback exists. Handoff paths are checked lexically (normalizing the
  `/private/var`, `/private/tmp` and `/private/etc` aliases) in addition to symlink and
  component validation, so the extension can stage a new child below an existing directory.
- `Info.plist` declares `bluetooth-central`/`bluetooth-peripheral`; CoreBluetooth uses
  restoration identifiers and `willRestoreState`. Noise keys remain memory-only, so a
  restored link requires a fresh Noise-XX handshake. A terminated app reconciles persisted
  job state as interrupted/failed and supports a clean retry from the start of unfinished
  files; mid-file resume is not part of the protocol.
- ActivityKit Live Activity updates are display-only and do not guarantee background
  execution. iOS may throttle updates or suspend/terminate the app; background operation
  is best effort without private APIs. The Share Extension has no App Group handoff and no
  host-app launch: it transfers only in the foreground and cleans up its private session
  directory on close. The Live Activity cancel fallback uses `UserDefaults.standard`.
- Physical iPhone-to-iPhone validation (including background suspension, real CoreBluetooth
  ATT limits and Live Activity behavior) and Xcode/iOS CI compilation have not been
  performed in the implementation workspace; see `docs/ios-share-sheet-file-transfer.md`.


## Clipboard sync safeguards (30 December 2026)

- Consent is per authenticated peer: Windows stores an allowlist JSON file under
  LocalApplicationData/Ecosys, Android a SharedPreferences string set and iOS a UserDefaults
  array. Only `noise-…` IDs derived from the authenticated remote Noise static key are accepted;
  corrupt allowlists fail closed to empty. Clipboard text and hashes are never written to these
  stores, logs, or any other file.
- Sending requires an authenticated session with application frames ready, local allowlisting,
  and the peer's `clipboard.state` with `enabled: true` and a compatible `maxChars`. Receiving
  requires local allowlisting. Unknown clipboard formats are ignored.
- Rust rejects empty text, more than 65,536 Unicode code points, non-matching SHA-256 prefix or
  UTF-8 byte length, and envelopes over 60 KiB. `clipboard.set` and `clipboard.state` are bound to
  the authenticated sender and covered by per-session replay protection.
- Echo suppression keeps a remote value from being sent back automatically. The explicit
  "send now" action may resend one unchanged value; a failed automatic send can be retried once
  on the next poll. Session end, peer change and disconnect clear in-memory clipboard state.
- Access is active/foreground only: Windows polls the clipboard on its UI thread while running,
  Android registers a clipboard listener only while resumed (Android 10+ blocks background reads)
  and iOS polls `UIPasteboard.changeCount` only while active, where the system may also show a
  paste-permission prompt. In-memory clipboard strings cannot be guaranteed to be zeroized by the
  managed/Swift runtimes.
- Test status: Rust core tests pass (74), Windows builds with zero warnings/errors and pure
  coordinator checks pass in a Linux harness. The Windows app/SelfTest executable, Android JVM
  tests/APK build and iOS Xcode build/XCTest have not been run in this workspace; physical
  device and cross-platform clipboard tests are outstanding. See `docs/clipboard-sync.md`.

## Client integrity and signed files (2 January 2027)

- Every official build embeds `ecosys-build.json` signed by the Ed25519 project release key
  (`security/ecosys-release-public-key.txt`, embedded in the Rust core). Unsigned builds or
  builds with a missing/invalid attestation are unofficial. See `docs/update-signing.md`.
- After Noise authorization both clients send `device.announce` inside the authenticated
  encrypted session. It carries the device's Ed25519 signing key (derived from the Noise static
  private key: `SHA-256("ecosys/device-signing-key/1" || 0x00 || noise_private_key)`), a
  binding signature over `ecosys/device-announce/1\n<deviceId>\n<signingKey>`, and an optional
  project-signed official build claim. The Rust validator rejects a binding whose signature or
  device ID does not match the authenticated envelope sender; an invalid project claim keeps
  the envelope valid but marks the peer as unofficial.
- Peers pin the announced signing key per `noise-…` device ID. The first announcement after the
  Noise pairing binds the key (TOFU); a changed key for a known device raises a warning.
- `file.offer`/`file.start` must carry `signer` and `signature` over the canonical file
  descriptor (`ecosys/file-sha256/1` + transfer ID, name, size, chunks, SHA-256). The receiver
  verifies the signature in Rust, requires `signer` to match the pinned peer signing key,
  recomputes SHA-256/size in quarantine, and deletes and clearly marks the file as damaged or
  manipulated on any mismatch. Unsigned offers fail closed.
- Offline file manifests (`ecosys-file-manifest/1`) reuse the same signature and are checked
  against previously pinned device signing keys plus a recomputed SHA-256. There is no offline
  TOFU.
- Windows auto-updates verify the Ed25519 project signature of `ecosys-update.json` and the
  package plus the package SHA-256 before installing; the startup channel can be disabled in
  the settings, and offline updates from file/USB run the same checks.
- Each client offers the setting "only allow official clients" (Windows, iOS, Android and the
  browser): it disconnects peers without a valid official claim (or after a 5-second announce
  timeout) and refuses file transfers. Default is off to keep sideloaded/free-Apple-ID and
  debug builds usable; iOS uses no paid entitlement or App Group for this feature.
- Limits: signatures prove origin and integrity of builds/files, not runtime integrity of a
  client. A modified client can strip the check or replay an official attestation. The project
  private key exists only as the CI secret `ECOSYS_RELEASE_SIGNING_KEY`. This layer detects
  foreign clients and tampered files; it is not DRM or a production security certification.
  Rust core tests pass (82); Windows builds with `EnableWindowsTargeting`; web tooling tests
  pass. Physical iOS/Android validation, a real Windows 11 update install and browser↔device
  runs remain outstanding.

## Compatibility

This is an intentional compatibility break: clients on the fail-closed branch cannot exchange
application messages with older builds. Discovery and Bluetooth connection remain available; app
data resumes only after a compatible authenticated Noise session and encrypted frame path are
implemented on both peers. Never enable a send action merely because discovery, transport
connection, local history approval or a successful build succeeded.
