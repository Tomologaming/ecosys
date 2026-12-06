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

The shared Rust core validates decrypted envelopes before application dispatch. The current validator accepts `hello`, `hello.ack`, `ping`, `pong`, `text` and `receipt`; it bounds envelope size to 60 KiB, text to 16 KiB, identifiers to 128 ASCII characters, device names to 64 UTF-8 bytes and capability lists to 32 entries. Unknown envelope fields are ignored for forward compatibility, but unknown message types are rejected. The platform ABI now validates each decrypted envelope and requires `sender` to equal `noise-` plus the lowercase hexadecimal BLAKE2b-256 digest of the authenticated remote Noise static public key. Bluetooth names, addresses and local history IDs are never used as identity proof. Only schema-valid, peer-bound messages reach the platform callback. Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE now provide a user-initiated text send path; each outbound envelope is encoded by the shared Rust encoder and encrypted by the authorized Rust session.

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

File transfer schemas remain a future application-layer feature. Local file selection/staging on
iOS and Web does not imply secure transfer capability.

### file.start

```json
{ "transferId": "8f6c...", "fileName": "foto.jpg", "size": 184320, "chunks": 180 }
```

- `transferId`: opaque identifier for this transfer
- `fileName`: display name; receivers MUST sanitise it before using it as a path
- `size`: exact byte length of the file
- `chunks`: number of `file.chunk` messages that follow

### file.chunk

```json
{ "transferId": "8f6c...", "index": 0, "data": "iVBORw0KGgo=" }
```

- `index`: zero-based, strictly sequential
- `data`: base64 of the chunk bytes

Receivers MUST reject a chunk whose `transferId` or `index` does not match the expected next
chunk, and MUST abort the transfer on a gap rather than buffering ambiguous data.

### file.complete

```json
{ "transferId": "8f6c..." }
```

A receiver MUST verify that all announced chunks arrived and that the reassembled length equals
`size` before accepting the file.

These are message schemas only; the live authenticated file-transfer path, receiver-side quarantine,
resume, and integrity-verification lifecycle are not implemented. Never send file chunks over the
legacy plaintext transport.

## BLE transport framing (ECS1)

ECS1 describes legacy transport framing and is **not encryption or peer authentication**. The
current secure core uses a bounded two-byte big-endian length prefix around a Noise ciphertext
frame. The live iOS Noise handshake exchanges complete Noise messages directly over CoreBluetooth and fails closed if a message exceeds the negotiated ATT payload limit; fragmentation of Noise handshake messages is not implemented. Android RFCOMM, Windows RFCOMM/BLE GATT and iOS BLE now use authenticated application-frame readers/writers. BLE application messages are rejected before encryption when they exceed the negotiated ATT limit; native application-layer fragmentation remains outstanding. The shared Rust core now contains an opt-in bounded fragment codec for complete encrypted frames (ECF1): a 16-byte header carries a transfer ID, fragment index/count and total frame length. Reassembly accepts out-of-order fragments, ignores byte-identical duplicates, rejects conflicting duplicates or inconsistent metadata, and caps a transfer at 65,537 bytes and 4,096 fragments. The codec is not yet connected to platform BLE callbacks; callers must enforce a timeout and reset partial state on disconnect/session close. It never parses or decrypts fragment contents.

Do not feed ECS1/JSON bytes into the Noise parser or treat an ECS1 frame boundary as authenticated.

## Sensitive data rule

Application data such as clipboard contents and file metadata MUST NOT be sent before the security
session is authenticated. No plaintext compatibility fallback is permitted.
