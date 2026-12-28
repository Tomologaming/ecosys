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

The shared Rust core validates decrypted envelopes before application dispatch. The current validator accepts `hello`, `hello.ack`, `ping`, `pong`, `text`, `receipt` and the bounded file-transfer control/data messages (`file.start`, `file.accept`, `file.reject`, `file.chunk`, `file.complete`); it bounds envelope size to 60 KiB, text to 16 KiB, identifiers to 128 ASCII characters, device names to 64 UTF-8 bytes, capability lists to 32 entries and file chunks to 32 KiB of decoded data. Unknown envelope fields are ignored for forward compatibility, but unknown message types are rejected. The platform ABI now validates each decrypted envelope and requires `sender` to equal `noise-` plus the lowercase hexadecimal BLAKE2b-256 digest of the authenticated remote Noise static public key. Bluetooth names, addresses and local history IDs are never used as identity proof. Only schema-valid, peer-bound messages reach the platform callback. Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE now provide a user-initiated text send path; each outbound envelope is encoded by the shared Rust encoder and encrypted by the authorized Rust session.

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

File transfer uses the existing authenticated Noise session only. The receiver MUST show the
offer and obtain explicit user approval before creating/writing its quarantine file. The Rust
core provides a transport-independent receiver state machine; platform adapters remain
responsible for private quarantine storage, cleanup on failure, and publishing a verified file
only after successful completion.

### file.start

```json
{ "transferId": "8f6c...", "fileName": "foto.jpg", "size": 184320, "chunks": 6, "sha256": "<64 lowercase hex characters>" }
```

- `transferId`: unique ASCII transfer identifier (maximum 128 bytes)
- `fileName`: display name only; reject path separators, control characters, colon, dot names,
  hidden names and names longer than 255 UTF-8 bytes. Never use a peer-supplied name as a path.
- `size`: exact byte length; maximum 100 MiB
- `chunks`: exact number of chunks, calculated using 32 KiB chunks (zero for an empty file)
- `sha256`: lowercase hexadecimal SHA-256 digest of the complete original file

### file.chunk

```json
{ "transferId": "8f6c...", "index": 0, "data": "<base64-encoded binary chunk>" }
```

- `index`: zero-based and strictly sequential
- `data`: RFC 4648 standard Base64 (with padding) of one chunk, at most 32 KiB after
  decoding; every non-final chunk MUST be exactly 32 KiB and the final chunk MUST have the
  exact remaining length. The complete JSON envelope MUST remain within the 60 KiB envelope
  limit. A platform MUST NOT split or send plaintext chunks outside Noise.

Receivers MUST reject a chunk whose `transferId` or `index` does not match the active transfer.
They MUST reject gaps, duplicates, empty chunks (except that empty files have no chunks), excess
bytes and chunks with an incorrect length. Do not buffer out-of-order chunks.

### file.accept / file.reject

After showing the offer, the receiver sends exactly one response for the active transfer:
`file.accept` or `file.reject`, with payload `{ "transferId": "8f6c..." }`.
The receiver MUST NOT create its quarantine file or accept chunks before local user consent.
An unknown transfer ID or duplicate response MUST fail closed.

### file.complete

```json
{ "transferId": "8f6c...", "sha256": "<64 lowercase hex characters>" }
```

The receiver MUST verify the exact announced byte count and SHA-256 digest before marking the
transfer verified. The digest MUST equal the digest announced in `file.start` and independently
computed over the bytes actually written to quarantine. On cancellation, disconnect, write error, malformed chunk or digest mismatch,
the platform MUST delete the quarantine file and MUST NOT expose or open the partial file.
Resume is not part of this initial protocol slice.

The Rust `FileTransferReceiver` validates the offer, requires an explicit `accept()` call,
validates sequential chunk sizes and incrementally hashes accepted chunk bytes without buffering
the file in memory. The platform MUST call `accept_chunk` before writing each chunk to quarantine
and call `finish` before publishing it. A failed `finish` is terminal. The shared core also
provides validated encoders for all five file messages (`encode_file_offer`, `encode_file_accept`,
`encode_file_reject`, `encode_file_chunk`, `encode_file_complete`) and exports them as
`ecosys_ios_encode_file_*` and `ecosys_windows_encode_file_*`, the receiver state machine as
`ecosys_ios_file_receiver_*`/`ecosys_windows_file_receiver_*`, Android JNI bindings for the same
file encoders and receiver on `NativeNoise`, and the BLE fragment writer/reassembler as
`ecosys_ios_ble_*`/`ecosys_windows_ble_*`; `file.chunk` data is standard RFC 4648 Base64 with
padding.

All three native clients implement the complete flow in both directions using the shared Rust
encoders and `FileTransferReceiver` state machine. An incoming `file.start` offer is shown for
explicit user consent; nothing is written before acceptance. Accepted chunks are validated by
Rust before they are written to private quarantine (`%LOCALAPPDATA%\Ecosys\Quarantine` on
Windows, app-private Application Support quarantine on iOS, `filesDir/quarantine` on Android).
After `file.complete`, exact byte count and SHA-256 are verified by `finish()` and only then is the
file published under a sanitised non-colliding local name (`Downloads\Ecosys` on Windows, the
app's `Documents/Received Files` folder on iOS, and the app-specific `Download/Ecosys` folder on
Android). Rejection, a protocol violation, invalid Base64, a failed digest, a write error or
disconnect deletes the partial quarantine file. The sender waits for `file.accept` before the
first chunk and reports "sent" after `file.complete`; protocol v1 has no per-chunk acknowledgement
and no receiver confirmation after `file.complete`, so no platform displays a delivery
confirmation. One active incoming and one active outgoing transfer per session are supported;
resume and an explicit cancel message are not part of v1. File data and control messages MUST
remain inside authenticated encrypted Noise frames. Never use a plaintext or ECS1 fallback.

## BLE transport framing (ECS1)

ECS1 describes legacy transport framing and is **not encryption or peer authentication**. The
current secure core uses a bounded two-byte big-endian length prefix around a Noise ciphertext
frame. The live iOS and Windows BLE Noise handshake/control messages stay raw and fail closed if
one exceeds the negotiated ATT payload limit; handshake messages are never fragmented. Android
RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE use authenticated application-frame readers/writers.
After Noise authorization, complete encrypted application frames on BLE are split into ordered
transport-only packets by the shared Rust fragmenter (`core/src/ble_fragment.rs`): packet kinds
`0x01` single, `0x02` first with a 2-byte big-endian total frame length, `0x03` middle and `0x04`
last; maximum frame 65535 bytes, packet size 4..4096 bytes. The receiver reassembles ordered
packets before calling Rust `decryptFrame`; missing, reordered, oversized or mixed-kind packets
fail closed and clear reassembly state. Noise ciphertext and authentication are unchanged by
this framing. BLE file transfer works on Windows and iOS, but is much slower than RFCOMM.

Do not feed ECS1/JSON bytes into the Noise parser or treat an ECS1 frame boundary as authenticated.

## Sensitive data rule

Application data such as clipboard contents and file metadata MUST NOT be sent before the security
session is authenticated. No plaintext compatibility fallback is permitted.
