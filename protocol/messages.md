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

The shared Rust core validates decrypted envelopes before application dispatch. The current validator accepts `hello`, `hello.ack`, `ping`, `pong`, `text`, `receipt` and the bounded file-transfer control/data messages (`file.offer`, `file.start`, `file.accept`, `file.reject`, `file.chunk`, `file.ack`, `file.finish`, `file.complete`, `file.cancel`, `file.error`); it bounds envelope size to 60 KiB, text to 16 KiB, identifiers to 128 ASCII characters, device names to 64 UTF-8 bytes, capability lists to 32 entries and file chunks to 32 KiB of decoded data. Unknown envelope fields are ignored for forward compatibility, but unknown message types are rejected. The platform ABI now validates each decrypted envelope and requires `sender` to equal `noise-` plus the lowercase hexadecimal BLAKE2b-256 digest of the authenticated remote Noise static public key. Bluetooth names, addresses and local history IDs are never used as identity proof. Only schema-valid, peer-bound messages reach the platform callback. Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE now provide a user-initiated text send path; each outbound envelope is encoded by the shared Rust encoder and encrypted by the authorized Rust session. Android RFCOMM and Windows RFCOMM/BLE GATT implement consent-gated file transfer between each other using the v1 `file.start`/`file.accept`/`file.reject`/`file.chunk`/`file.complete` flow, and iOS BLE implements the authenticated iPhone-to-iPhone Share-Sheet file transfer described below. The iOS BLE framing/protocol and the Windows/Android flow are not yet unified, so mixed iOS-to-Windows/Android file transfer remains outstanding.

## Core messages

### hello

An encrypted application-level metadata message sent only after the Noise session is authenticated.
Payload contains `deviceName`, `platform` and `capabilities`. A hello is metadata and MUST NOT
be interpreted as proof of identity.

### hello.ack

Acknowledges hello and communicates the responder's protocol capabilities. This message is also
encrypted inside an authenticated Noise frame.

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

Clipboard synchronisation remains an opt-in future feature. A peer MUST NOT send clipboard messages
before the Rust Noise session is authenticated, the app-data gate is opened on both ends and the
user has explicitly enabled sharing.

### clipboard.state

```json
{ "enabled": true, "maxChars": 65536 }
```

- `enabled`: whether the sender currently shares its clipboard
- `maxChars`: the largest text the sender accepts in a single `clipboard.set`

A peer sends this message after authenticated HELLO and whenever the user enables or disables
sharing. Clipboard transport is not yet implemented.

### clipboard.set

```json
{ "text": "hallo", "format": "text/plain", "hash": "sha256:2cf24dba5fb0a30e", "bytes": 5 }
```

- `text`: plain-text clipboard content
- `format`: currently always `text/plain`; unknown formats MUST be ignored
- `hash`: `sha256:` followed by the first 16 hex characters of SHA-256 over the UTF-8 text
- `bytes`: UTF-8 byte length of `text`, used for a cheap length check

Rules:

- Implementations MUST reject a message whose `hash` does not match `text`, whose `bytes` does
  not match the UTF-8 length, or whose text exceeds 65 536 characters.
- Implementations MUST ignore empty text.
- A receiver MUST ignore a `clipboard.set` whose content it already placed on its own clipboard,
  and MUST NOT echo it back. This is what stops two devices from ping-ponging one value.
- Clipboard content is user data and MUST be carried only in authenticated encrypted Noise frames.
  Authenticated encrypted-frame transport is available, but the clipboard message validator, explicit per-peer consent controls and UI routing are not implemented; the feature remains disabled.

## File transfer

File transfer uses the existing authenticated Noise session only. Without an authorized
Noise session and `canSend`/application-frame readiness, no offer, chunk or file metadata is
sent. The receiver MUST show a display-only offer and obtain explicit acceptance before
creating a quarantine file or accepting data. The shared Rust receiver is authoritative for
offer validation, sequential chunk validation and SHA-256 verification; the Rust envelope
validator/encoder is authoritative for `file.*` envelopes. Two wire profiles are implemented:
Windows (RFCOMM and fragmented BLE) and Android (RFCOMM) exchange `file.start` (legacy alias
of `file.offer`), `file.accept`/`file.reject`, sequential `file.chunk` messages and a final
`file.complete` carrying the offered digest, without per-chunk acknowledgements. The iOS
Share-Sheet transfer (iPhone-to-iPhone) uses `file.offer`, `file.accept`, chunk-by-chunk
`file.ack`, `file.finish`, `file.complete`, and `file.cancel`/`file.error`, and its sender
state machine drives chunking, acknowledgements and bounded retries. Mixed iOS-to-Windows/
Android file transfer is not yet unified.

### file.offer (legacy alias: file.start)

```json
{ "transferId": "8f6c...", "fileName": "foto.jpg", "size": 184320, "chunks": 6, "sha256": "<64 lowercase hex characters>" }
```

- `transferId`: fresh random ASCII transfer identifier per file offer (maximum 128 bytes).
- `fileName`: display name only; reject path separators, control characters, colon, dot names,
  hidden names, surrounding whitespace and names longer than 255 UTF-8 bytes. Never use a
  peer-supplied name as a path or derive a quarantine/handoff path from it.
- `size`: exact byte length; maximum 100 MiB (zero-length files have `chunks: 0`).
- `chunks`: exact number of 32 KiB chunks, calculated as `ceil(size / 32768)`.
- `sha256`: lowercase hexadecimal SHA-256 digest of the complete original file.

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
  sends `file.complete` with the digest.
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
exposed through `ecosys_windows_encode_file_*` and Android JNI), the receiver state machine
(`ecosys_windows_file_receiver_*` and Android `FileReceiver`) and the shared BLE fragment
writer/reassembler (`ecosys_windows_ble_*`) on Windows. BLE fragmentation is transport-only:
authenticated application frames are split after Noise encryption and reassembled before
Rust decryption; handshake/control messages stay raw.

## BLE transport framing

### iOS BLE transport (every Noise message)

The following framing applies to the iOS BLE transport for every Noise message (handshake
control messages and encrypted application frames). It is transport framing, **not**
encryption, authentication or a trust boundary.

```
[flags: 1][fragment index: 2, big-endian][payload: n]
```

- `flags`: bit 0 (`0x01`) marks the start fragment, bit 1 (`0x02`) marks the last fragment;
  bits 2–7 are reserved and MUST be zero.
- Fragment index: big-endian, starts at 0 and increments by one for every fragment.
- Maximum packet size: the currently negotiated ATT write payload limit (central role,
  with-response) or notification limit (peripheral role). Consequently `n = min(remaining,
  negotiated_limit - 3)`; no BLE write/notification exceeds the negotiated limit. A limit
  below 4 bytes fails closed. Handshake control messages use the same fragmentation.
- Reassembly is strict: gaps, duplicates, stale fragments, unexpected starts, reserved
  flags, invalid lengths, too many fragments and messages over 65 537 bytes reset the
  reassembler and fail the session closed. The reassembled bytes still pass Noise
  authentication, peer-bound `ecosys/1` validation and replay checks.
- Outbound buffering is bounded: one Noise message is fragmented at a time and at most
  eight messages wait in the queue. The central role uses with-response writes and advances
  in `didWriteValueFor`; the peripheral role respects `peripheralManagerIsReady`.
- Logical `file.chunk` payloads remain 32 KiB for compatibility with the Rust receiver and
  envelope limit; BLE fragmentation ensures no ATT packet exceeds the negotiated limit.
- Both iPhones must use the same fragmentation framing. Older builds that expected raw
  unfragmented Noise frames over BLE fail closed during the handshake; there is no
  unfragmented or plaintext fallback.

### Windows BLE application-frame framing

Android RFCOMM and Windows RFCOMM use the bounded two-byte big-endian Noise stream framing.
On Windows BLE GATT, Noise handshake/control messages stay raw and fail closed if one exceeds
the negotiated ATT payload limit. After Noise authorization, complete encrypted application
frames are split by the shared Rust fragmenter (`core/src/ble_fragment.rs`) into ordered
transport-only packets: packet kinds `0x01` single, `0x02` first with a 2-byte big-endian
total frame length, `0x03` middle and `0x04` last; maximum frame 65535 bytes, packet size
4..4096 bytes. The receiver reassembles ordered packets before calling Rust decryption;
missing, reordered, oversized or mixed-kind packets fail closed and clear reassembly state.
Noise ciphertext and authentication are unchanged by this framing. Windows BLE file transfer
is implemented for Windows-to-Android over RFCOMM and over Windows fragmented BLE to Windows
peers; the Windows `0x01`..`0x04` framing differs from the iOS `[flags][index]` framing, so
mixed iOS-to-Windows BLE sessions fail closed. BLE file transfer is much slower than RFCOMM.

ECS1 describes legacy transport framing and is **not encryption or peer authentication**.
Do not feed ECS1/JSON bytes into the Noise parser or treat an ECS1 frame boundary as
authenticated. Windows BLE uses the Rust framing above and does not use the iOS framing.

## Sensitive data rule

Application data such as clipboard contents and file metadata MUST NOT be sent before the security
session is authenticated. No plaintext compatibility fallback is permitted.
