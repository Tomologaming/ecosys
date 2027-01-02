# Ecosys Message Protocol v1

## Envelope

Every application message uses an envelope carried **inside an authenticated encrypted Noise
frame**. The JSON below describes the decrypted application object; it is not a plaintext
transport format.

```json
{
  "protocol": "ecosys/1",
  "type": "hello",
  "messageId": "01J...",
  "sender": "device_01...",
  "timestamp": 1770000000000,
  "payload": {}
}
```

Fields:
- `protocol`: required; current value `ecosys/1`
- `type`: required message type
- `messageId`: required unique message ID
- `sender`: required stable Ecosys device ID, encoded as `noise-` plus the lowercase hexadecimal BLAKE2b-256 digest of the sender's 32-byte Noise static public key
- `timestamp`: required Unix epoch time in milliseconds
- `payload`: required type-specific object

Unknown fields MUST be ignored. Required fields MUST be validated before dispatch. Receivers MUST reject a repeated `messageId` within the same authenticated Noise session, even when it arrives in a new valid encrypted frame. Implementations retain a bounded rolling window of the most recent 4,096 IDs per session; the window is cleared when the session closes. This is per-session duplicate suppression, not a persistent cross-session history.
Implementations MUST drop a message whose `payload` is missing or not an object instead of
guessing the field layout from the envelope.

## Validation implementation boundary

The shared Rust core validates decrypted envelopes before application dispatch. The current validator accepts `hello`, `hello.ack`, `ping`, `pong`, `text`, `receipt` and the bounded file-transfer control/data messages (`file.offer`, `file.start`, `file.accept`, `file.reject`, `file.chunk`, `file.ack`, `file.finish`, `file.complete`, `file.cancel`, `file.error`); it bounds envelope size to 60 KiB, text to 16 KiB, identifiers to 128 ASCII characters, device names to 64 UTF-8 bytes, capability lists to 32 entries and file chunks to 32 KiB of decoded data. Unknown envelope fields are ignored for forward compatibility, but unknown message types are rejected. The platform ABI now validates each decrypted envelope and requires `sender` to equal `noise-` plus the lowercase hexadecimal BLAKE2b-256 digest of the authenticated remote Noise static public key. Bluetooth names, addresses and local history IDs are never used as identity proof. Only schema-valid, peer-bound messages reach the platform callback. Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE now provide a user-initiated text send path; each outbound envelope is encoded by the shared Rust encoder and encrypted by the authorized Rust session. Android RFCOMM and Windows RFCOMM/BLE GATT implement consent-gated file transfer between each other using the v1 `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow, and iOS BLE implements the authenticated Share-Sheet transfer described below. iOS and Windows now share one BLE transport framing for every Noise message and the iOS acknowledgement flow: Windows receives `file.offer`, sends per-chunk `file.ack` and answers `file.finish` with `file.complete`, while its legacy `file.complete` sender flow is accepted by the iOS receiver. Android has no BLE transport, so Android-to-iOS file transfer remains impossible.

## Core messages

### hello

An encrypted application-level metadata message sent only after the Noise session is authenticated.
Payload contains `deviceName`, `platform` and `capabilities`. A hello is metadata and MUST NOT
be interpreted as proof of identity.

### hello.ack

Acknowledges hello and communicates the responder's protocol capabilities. This message is also
encrypted inside an authenticated Noise frame.

### device.announce

Sent automatically by every client after the Noise session is authorized (and before any file
offer). It announces the device's Ed25519 signing key and whether the running build is an
official project-signed build:

```json
{
  "deviceName": "Momos Laptop",
  "platform": "windows",
  "signingKey": "<64 lowercase hex Ed25519 public key>",
  "signingKeySignature": "<128 lowercase hex>",
  "official": true,
  "officialVersion": "1.2.0",
  "officialArtifactSha256": "",
  "officialSignature": "<128 lowercase hex>"
}
```

- `deviceName`: non-empty, at most 64 UTF-8 bytes, no control characters.
- `platform`: non-empty, at most 16 bytes (`windows`, `ios`, `android`, `web`).
- `signingKey`: Ed25519 public key derived deterministically from the local Noise static
  private key: `seed = SHA-256("ecosys/device-signing-key/1" || 0x00 || noise_private_key)`.
- `signingKeySignature`: signature with `signingKey` over
  `ecosys/device-announce/1\n<deviceId>\n<signingKey>`. `deviceId` is the `noise-…` ID of the
  authenticated envelope sender; the Rust validator rejects a signature that does not match
  the envelope sender.
- `official`: whether the client embeds a valid project-signed `ecosys-build.json`. If `true`,
  `officialVersion` (non-empty, at most 32 bytes) and `officialSignature` (128 hex) are required.
  `officialArtifactSha256` is optional (empty or 64 hex). The project signature covers
  `ecosys/build-attestation/1\n<platform>\n<officialVersion>\n<officialArtifactSha256>` and is
  verified against the project public key embedded in the Rust core. A forged official
  signature does not invalidate the envelope; the peer is then treated as **unofficial**.
- Peers pin `signingKey` per `noise-…` device ID. A changed key for a known device is shown as a
  warning. An unexpected or missing `device.announce` marks the peer as unofficial; the
  setting "only allow official clients" disconnects unofficial peers.

### ping / pong

Keep-alive and connection diagnostics. Payload is an empty object. These messages are encrypted
inside authenticated frames.

### text

The shared Rust core provides `encode_text_message`, which serializes the v1 envelope and applies the same schema and size validation used by inbound messages. The caller supplies its local Noise static public key plus a unique message ID and Unix-millisecond timestamp; the encoder derives `sender` internally, preventing accidental use of Bluetooth names or local display IDs. The encoded bytes must then be passed to the authenticated session frame API.

Payload contains a non-empty UTF-8 `text` string up to 16 KiB. Text MUST be sent only inside an authenticated encrypted Noise frame.

### receipt

The shared Rust core provides `encode_delivery_receipt` with the same envelope validation and sender-ID derivation from the local Noise static public key. Receipt generation and sending must occur only after a received text envelope has passed authenticated decryption, peer binding, schema validation and replay protection.

Payload contains `receivedMessageId` and `status: "delivered"`. A receipt is meaningful only after the containing envelope has passed Noise authentication, sender binding, schema validation and replay protection. The Rust `DeliveryReceiptLedger` tracks at most 4,096 outgoing IDs in memory: a first matching receipt transitions a known pending ID to delivered; unknown, expired and duplicate receipts are ignored. The ledger is scoped to the caller's session lifetime and is owned by `SecureSession`. Successfully sent text IDs are registered only after the encrypted frame has been written; a validated receipt transitions a known pending ID to delivered. This is a transport-delivery acknowledgement, not a read receipt and not proof that a person viewed the message. All three native clients generate a receipt only after an incoming text envelope passes Noise authentication, sender binding, schema validation and replay protection.

### Pairing control

The current pairing protocol does not use the legacy JSON `pairing.request`,
`pairing.response` or `pairing.complete` messages. Noise XX performs the cryptographic
handshake; the Rust core derives the SAS and exchanges the encrypted mutual `CONFIRM_PAIR`
control message before authorizing an unknown peer. Platform UI must collect the local SAS
approval before sending that control message.

## Clipboard

Text clipboard sharing is an opt-in v1 feature implemented in the shared Rust core and in the
Windows, Android and iOS source. It carries `text/plain` only; images and other formats are not
supported. A peer MUST NOT send clipboard messages before the Rust Noise session is authenticated,
the app-data gate is open on both ends, the user has explicitly allowed the current peer and the
peer has announced `enabled: true` in `clipboard.state`. There is no plaintext fallback.

### clipboard.state

```json
{ "enabled": true, "maxChars": 65536 }
```

- `enabled`: whether the sender currently shares its clipboard with this peer
- `maxChars`: the largest text the sender accepts in a single `clipboard.set` (`0..=65536`)

A peer sends this message after authentication and application-frame readiness (or after the
first validated envelope when the peer ID becomes known), and whenever the user enables or
disables sharing. A sender MUST NOT send `clipboard.set` until the peer has announced
`enabled: true` with `maxChars > 0`. Platforms track the remote state in memory only and reset
it when the session ends.

### clipboard.set

```json
{ "text": "hallo", "format": "text/plain", "hash": "sha256:d3751d33f9cd5049", "bytes": 5 }
```

- `text`: non-empty plain-text clipboard content
- `format`: structured as a non-empty printable string of at most 32 bytes; the supported value is
  `text/plain`. Unknown formats remain structurally valid in Rust so forward-compatible peers do
  not lose the session, but platform dispatchers MUST ignore them.
- `hash`: `sha256:` followed by the first 16 lowercase hex characters of SHA-256 over the UTF-8
  text
- `bytes`: exact UTF-8 byte length of `text`

Rules:

- Implementations MUST reject a message whose `hash` does not match `text`, whose `bytes` does
  not match the UTF-8 length, whose text is empty, whose text exceeds 65 536 Unicode code points
  or whose envelope exceeds the 60 KiB limit. Text with many multi-byte characters can reach the
  character limit but still exceed the envelope limit; senders must then fail without sending.
- `clipboard.state` requires a boolean `enabled` and an integer `maxChars` in `0..=65536`.
- A receiver MUST apply a `clipboard.set` only when sharing is enabled locally for the
  authenticated peer. It MUST ignore content it already placed on its own clipboard and MUST NOT
  echo it back. The user-initiated "send now" action may resend one unchanged value explicitly,
  but automatic polling must still suppress the echo.
- Clipboard content is user data and MUST be carried only in authenticated encrypted Noise frames.
  The Rust validator binds the sender to the authenticated remote Noise static key and rejects
  replayed message IDs like every other envelope. Implementations MUST NOT store or log clipboard
  text or its hash. Persisted consent contains only the authenticated peer device ID (`noise-…`),
  never clipboard content.
- Per-peer consent is explicit and stored locally: Windows keeps a JSON allowlist file under
  LocalApplicationData/Ecosys, Android a SharedPreferences string set and iOS a UserDefaults
  array. A changed peer key produces a new Noise-bound ID and therefore requires new consent.
- Clipboard detection is foreground/active only. Android 10+ blocks clipboard reads without
  focus, iOS can show a system paste prompt and has no background clipboard notification, and
  Windows polls on the UI thread while the app is running. Background clipboard sync is not
  guaranteed on any platform.

## File transfer

File transfer uses the existing authenticated Noise session only. Without an authorized
Noise session and `canSend`/application-frame readiness, no offer, chunk or file metadata is
sent. The receiver MUST show a display-only offer and obtain explicit acceptance before
creating a quarantine file or accepting data. The shared Rust receiver is authoritative for
offer validation, sequential chunk validation and SHA-256 verification; the Rust envelope
validator/encoder is authoritative for `file.*` envelopes. Two wire profiles are implemented
and bridged:

- The acknowledged flow uses `file.offer`, `file.accept`, chunk-by-chunk `file.ack`,
  `file.finish`, `file.complete`, and `file.cancel`/`file.error`, and its sender state machine
  drives chunking, acknowledgements and bounded retries. iOS uses it in both directions, and
  Windows uses it for BLE sessions with iOS peers (as receiver it sends `file.ack` after every
  persisted chunk and handles `file.finish`; as sender it keeps its streaming flow below).
- Windows (RFCOMM and BLE) and Android (RFCOMM) keep the legacy streaming flow: `file.start`
  (legacy alias of `file.offer`), `file.accept`/`file.reject`, sequential `file.chunk`
  messages and a final `file.complete` carrying the offered digest, without waiting for
  per-chunk acknowledgements. The Windows receiver still accepts this ending, sends best-effort
  `file.ack` messages that legacy peers ignore, and the iOS receiver accepts a legacy
  `file.complete` (after verifying the announced digest and all bytes) as completion without
  sending a reply.

Windows and iOS share one BLE transport framing for every Noise message (see below). Android
uses RFCOMM only, so Android-to-iOS file transfer remains impossible.

### file.offer (legacy alias: file.start)

```json
{
  "transferId": "8f6c...",
  "fileName": "foto.jpg",
  "size": 184320,
  "chunks": 6,
  "sha256": "<64 lowercase hex characters>",
  "signer": "<64 lowercase hex Ed25519 device signing key>",
  "signature": "<128 lowercase hex characters>"
}
```

- `transferId`: fresh random ASCII transfer identifier per file offer (maximum 128 bytes).
- `fileName`: display name only; reject path separators, control characters, colon, dot names,
  hidden names, surrounding whitespace and names longer than 255 UTF-8 bytes. Never use a
  peer-supplied name as a path or derive a quarantine/handoff path from it.
- `size`: exact byte length; maximum 100 MiB (zero-length files have `chunks: 0`).
- `chunks`: exact number of 32 KiB chunks, calculated as `ceil(size / 32768)`.
- `sha256`: lowercase hexadecimal SHA-256 digest of the complete original file.
- `signer`: Ed25519 public key derived from the sender's Noise static private key (same
  derivation as in `device.announce`).
- `signature`: signature with `signer` over
  `ecosys/file-sha256/1\n<transferId>\n<fileName>\n<size>\n<chunks>\n<sha256>`.

Unsigned offers and offers with an invalid signature are rejected fail-closed by the shared
Rust validator. The receiver also requires `signer` to equal the signing key pinned for the
authenticated peer from `device.announce`. A receiver that recomputes a different SHA-256,
length or signature reports the file as damaged or manipulated, deletes the quarantined bytes
and never publishes the file. Legacy clients that emit unsigned `file.start` offers are not
compatible with this rule.

### file.accept / file.reject / file.cancel

Payload: `{ "transferId": "8f6c..." }`.

- After showing the offer, the receiver sends `file.accept` only after explicit local user
  consent, or `file.reject`/`file.cancel` to decline. The legacy `file.reject` alias is
  accepted by the validator/wire parser.
- `file.cancel` may also be sent by either side during an active transfer when the user
  cancels, a timeout is exhausted or an error occurs.
- The receiver MUST NOT create its quarantine file or accept chunks before local consent.
- An unknown transfer ID, an offer while another transfer is active, or a duplicate/conflicting
  control message MUST fail closed (for example with `file.error` code `invalid_transfer` or
  `busy`). The iOS receiver declines busy offers without disturbing its active transfer.

### file.chunk

```json
{ "transferId": "8f6c...", "index": 0, "data": "<base64-encoded binary chunk>" }
```

- `index`: zero-based and strictly sequential. Only one chunk is in flight at a time.
- `data`: RFC 4648 standard Base64 (with padding) of one chunk, at most 32 KiB after
  decoding; every non-final chunk MUST be exactly 32 KiB and the final chunk MUST have the
  exact remaining length. The complete JSON envelope MUST remain within the 60 KiB envelope
  limit and MUST NOT be sent in plaintext or outside Noise.
- A receiver MUST reject a chunk whose `transferId`, `index`, size or sequence does not
  match. Do not buffer out-of-order chunks.
- Idempotent retransmission: the exact same bytes for the immediately preceding/last chunk
  index may be retransmitted when an acknowledgement was lost. The Rust receiver reports an
  exact duplicate of the last chunk separately (`accept_chunk_ex` disposition) so the
  platform acknowledges it again without appending duplicate bytes. A conflicting duplicate
  (same index, different bytes), gap, stale index or oversized chunk is terminal and
  discards the quarantine file.

### file.ack

```json
{ "transferId": "8f6c...", "index": 0 }
```

- Application-level acknowledgement from receiver to sender after the Rust receiver accepted
  the chunk (or recognized the exact duplicate last chunk) and the platform persisted the
  new bytes to quarantine. This is separate from BLE ATT write success.
- Sender advances only after the matching `index` is acknowledged. Duplicate/stale
  acknowledgements below the expected index are ignored; future/wrong transfer IDs fail
  closed.

### file.finish / file.complete

```json
{ "transferId": "8f6c...", "sha256": "<64 lowercase hex characters>" }
```

- Sender sends `file.finish` with the offered SHA-256 only after every chunk was
  acknowledged.
- Receiver checks that announced digest matches the offer, calls Rust `finish` to verify
  exact announced byte count and SHA-256 over the bytes written to quarantine, moves the
  verified file from quarantine to `Received Files` (collision-safe name) and only then
  sends `file.complete` with the digest. A duplicate `file.finish` for the recently
  completed transfer is answered with `file.complete` again without rewriting the file.
- Legacy senders (Windows/Android streaming flow) send `file.complete` directly after the
  last chunk. The iOS receiver accepts that authenticated message as the completion signal
  for its active incoming offer, performs the same Rust verification and promotion, and
  sends no extra reply; the Windows receiver keeps accepting it as before.
- Sender marks the file successful only after an authenticated `file.complete` with matching
  `transferId` and SHA-256. A duplicate `file.finish` after success is answered with
  `file.complete` from a bounded recent-completion cache without rewriting the file.
- On cancellation, disconnect, write error, malformed chunk, wrong size or digest mismatch,
  the platform MUST delete the quarantine file and MUST NOT expose or open a partial file.
  Quarantine files are never automatically opened.
- Retries: offer, chunk and finish use bounded retransmission (at most 3 total attempts by
  default) with a new `messageId` for every envelope and the same transfer ID/chunk
  index/data. Exhaustion fails the file and sends `file.cancel` if the authenticated session
  is still available.
- Resume: there is no mid-file resume in this protocol slice. A relaunch/disconnect marks
  the persisted job interrupted/failed and permits a clean retry from the start of unfinished
  files only.

### file.error

Payload: `{ "transferId": "8f6c...", "code": "hash_mismatch", "message": "<optional bounded text>" }`.

Allowed codes: `busy`, `declined`, `cancelled`, `no_space`, `io_failure`,
`invalid_transfer`, `invalid_chunk`, `hash_mismatch`, `size_mismatch`, `timeout`,
`protocol_error`, `unsupported`. `message` is optional, non-empty when present, at most 200
UTF-8 bytes and must not contain control characters. Error codes/messages are validated by
the shared Rust core and bound only to an active transfer ID.

### Shared core implementation

The Rust `FileTransferReceiver` validates the offer, requires an explicit `accept()` call,
validates sequential chunk sizes, handles an exact duplicate last-chunk retransmission and
incrementally hashes accepted chunk bytes without buffering the file in memory. The platform
MUST call `accept_chunk`/`accept_chunk_ex` before writing each chunk to quarantine and call
`finish` before publishing it. A failed `finish` is terminal. Rust also exposes the bounded
`file.*` schema validator and encoder:
- iOS uses the generic `ecosys_ios_encode_file_message` plus the `ecosys_ios_file_receiver_*`
exports; its quarantine receiver, Share-Sheet handoff manifest validation, sender state
machine, BLE fragmentation, Live Activity and UI are documented in
`docs/ios-share-sheet-file-transfer.md`.
- Windows and Android use the validated individual encoders (`encode_file_offer`,
`encode_file_accept`, `encode_file_reject`, `encode_file_chunk`, `encode_file_complete`,
plus `encode_file_ack` on Windows; exposed through `ecosys_windows_encode_file_*` and
Android JNI), the receiver state machine (`ecosys_windows_file_receiver_*`, including the
`accept_chunk_ex` duplicate disposition on Windows, and Android `FileReceiver`) and the
shared BLE fragment writer/reassembler (`ecosys_windows_ble_*`) on Windows. BLE
fragmentation is transport-only and applies to every Noise message on iOS and Windows
(handshake control messages and encrypted application frames); the reassembled bytes still
pass Rust Noise authentication before any plaintext is used.

## BLE transport framing (iOS and Windows)

Android RFCOMM and Windows RFCOMM use the bounded two-byte big-endian Noise stream framing.
Both BLE clients — iOS (`BLEFragmentCodec`) and Windows (`core/src/ble_fragment.rs`) — use
the same framing for **every** Noise message (handshake control messages and encrypted
application frames). It is transport framing, **not** encryption, authentication or a trust
boundary.

```
kind 0x01: single packet, complete message follows
kind 0x02: first fragment, 2-byte big-endian total message length, then message bytes
kind 0x03: middle fragment, message bytes follow
kind 0x04: last fragment, message bytes follow and complete the message
```

- Maximum message size 65535 bytes; minimum complete message 3 bytes. Packet size is
  4..4096 bytes and never exceeds the negotiated ATT write payload limit (central role) or
  notification limit (peripheral role).
- A first fragment must be non-empty and must not already contain the complete message; a
  single packet must be non-empty; continuation and last fragments must be non-empty; the
  last fragment must reach exactly the announced total length. Unknown kinds, missing
  starts, non-canonical lengths, gaps, duplicates, oversized packets and mixed-kind
  sequences fail closed, clear the reassembly state and end the session.
- The reassembled message still passes Rust Noise authentication, peer-bound `ecosys/1`
  validation and replay checks before any plaintext is used. There is no unfragmented or
  plaintext fallback; older builds using different BLE framing fail closed during the
  handshake.
- iOS outbound buffering is bounded: one Noise message is fragmented at a time and at most
  eight messages wait in the queue. The BLE central prefers Write Without Response and
  checks `canSendWriteWithoutResponse` / `peripheralIsReady(toSendWriteWithoutResponse:)`
  for flow control; it falls back to Write With Response only when the peer characteristic
  does not allow write-without-response. The peripheral role handles batched write requests
  in order, respects `peripheralManagerIsReady` for notifications and responds once per
  write callback. Windows BLE uses the same Rust writer/reassembler; its GATT client
  prefers Write Without Response when supported and its GATT server accepts batched writes.
- Logical `file.chunk` payloads remain 32 KiB for compatibility with the Rust receiver and
  envelope limit; BLE fragmentation ensures no ATT packet exceeds the negotiated limit.
- BLE discovery: iOS advertises the Ecosys service UUID and a bounded device name; Windows
  publishes a GATT service and an advertisement with the `Ecosys` name. Windows scanning
  additionally runs an active BLE advertisement watcher for nearby unpaired devices that
  advertise the Ecosys service, and can connect to them by Bluetooth address.

BLE file transfer is slower than RFCOMM; this is a physical BLE limit, not a protocol
fallback. ECS1 describes legacy transport framing and is **not encryption or peer
authentication**. Do not feed ECS1/JSON bytes into the Noise parser or treat an ECS1 frame
boundary as authenticated.

## Sensitive data rule

Application data such as clipboard contents and file metadata MUST NOT be sent before the security
session is authenticated. No plaintext compatibility fallback is permitted.
