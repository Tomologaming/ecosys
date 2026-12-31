# Web browser transfer (Noise XX over Web Bluetooth)

**Status (31 December 2026):** Implemented in `website/web/` and covered by automated
browser-module and protocol tests. Physical-device validation between a Chromium browser and
the Windows or iOS app has not been performed yet.

## Scope

The `/web` page is a sender-only browser client:

- It selects files locally in the browser (nothing is uploaded to a server).
- It connects to an Ecosys BLE peripheral (Windows or iOS app) with Web Bluetooth and acts as
  the GATT central and Noise XX **initiator**.
- It authenticates the peer with the same Noise XX suite, SAS code and encrypted mutual
  confirmation as the native apps before any application data is sent.
- It sends files with the acknowledged `file.*` flow (`file.offer` → `file.accept` →
  `file.chunk`/`file.ack` → `file.finish` → `file.complete`).
- It does not receive files. Incoming file offers are declined with `file.reject`.

The page still supports the existing local file selection and the "Mit iOS teilen" system
share sheet on browsers without Web Bluetooth.

## Protocol compatibility

The browser uses the same wire protocol as the shared Rust core:

- Noise suite: `Noise_XX_25519_ChaChaPoly_BLAKE2s`.
- Prologue: UTF-8 `ecosys/1` followed by the raw 16-byte Ecosys service UUID.
- Three Noise XX handshake messages with empty payloads. No HELLO, device name or user data
  is placed in the handshake.
- SAS derivation: HKDF-BLAKE2s (HMAC-BLAKE2s-256) over the Noise handshake hash, info
  `ecosys/sas/1`, first four output bytes as a big-endian unsigned integer modulo
  `100_000_000`, shown as eight digits in two groups of four.
- Pairing control: encrypted mutual `CONFIRM_PAIR` (`0x02`) or `REJECT_PAIR` (`0x03`) inside
  Noise transport messages before authorization.
- Transport messages: Noise transport encryption (ChaCha20-Poly1305) inside the bounded
  two-byte big-endian stream frame used by the shared core.
- Application envelopes: `ecosys/1` JSON with `sender` derived as `noise-` plus the lowercase
  hexadecimal BLAKE2b-256 digest of the sender's 32-byte Noise static public key.
- Per-session replay protection for application `messageId` values, schema validation and
  peer-bound sender checks before dispatch. Unknown message types close the session.
- Encryption and hashing primitives come from the audited `@noble/curves`, `@noble/ciphers` and
  `@noble/hashes` libraries, bundled locally into `website/web/ecosys-noise.js`. The page loads
  no third-party script or font from the network.

## BLE transport framing

Browser and native peers use the shared BLE transport framing for **every** Noise message
(handshake messages, pairing confirmation and encrypted application frames):

- `0x01`: complete message in one packet.
- `0x02`: first fragment, two-byte big-endian total length, then fragment bytes.
- `0x03`: middle fragment.
- `0x04`: last fragment, completing the announced total length.

The browser writes to the Ecosys TX characteristic and receives notifications on RX. The
reassembler is strict: unknown kinds, gaps, duplicate starts, non-canonical lengths, oversized
packets or truncation clear the partial state and close the secure session. There is no
unfragmented or plaintext fallback. The outbound packet size is conservative and adapts to the
observed ATT notification size, clamped to the Web Bluetooth write limit.

## Handshake, SAS and trust model

1. After the GATT connection and RX notifications are ready, the browser starts the Noise XX
   initiator handshake.
2. The browser receives the responder's message 2 and sends message 3. Both sides then hold the
   same handshake hash and SAS.
3. The browser displays the SAS code. The local user must compare it with the code shown by
   the native app and explicitly confirm. Rejecting sends an encrypted `REJECT_PAIR` and closes
   the connection.
4. Only after local confirmation does the browser send its encrypted `CONFIRM_PAIR`. It
   authorizes the session only after it also receives the peer's authenticated confirmation.
5. Before authorization, every inbound byte is treated as Noise handshake/pairing control
   data. After authorization, every inbound application message must decrypt, validate and
   bind to the authenticated remote key. Any failure closes the session.

The browser has no protected OS key store. It generates a fresh Noise static keypair in memory
for each connection attempt and never persists it. Therefore each browser connection appears to
native apps as a new, unknown peer and always requires the SAS comparison on both sides. The
browser does not store trust pins and does not change existing pins on native devices (native
trust stores record the new browser key after a confirmed pairing; the browser itself keeps no
identity or pin state). Native trust stores are bounded (for example 128 peers on Windows/iOS),
so repeated browser reconnects consume new peer slots and can eventually fill a native store;
pin management or a persistent browser identity is future work.

## File transfer flow

The browser is the sender and uses the acknowledged flow implemented by iOS and supported by
the Windows receiver:

1. The user selects one or more local files. Each file is read in the browser and hashed with
   SHA-256. Maximum file size is 100 MiB (protocol v1). Files are sent one at a time.
2. The browser sends an encrypted `file.offer` with a fresh random transfer ID, file name,
   size, chunk count (`ceil(size / 32768)`) and SHA-256 digest.
3. The native receiver must show the offer and obtain explicit user consent. Until then the
   browser waits. `file.reject` or `file.error` ends that file's transfer.
4. After `file.accept`, the browser sends one 32 KiB chunk at a time and waits for the matching
   authenticated `file.ack` (exact index) before sending the next chunk. Stale duplicate
   acknowledgements are ignored; unexpected ones fail the transfer. Timeouts retransmit a
   bounded number of times with a new message ID and the same transfer ID/chunk data.
5. After the last acknowledged chunk (or immediately for an empty file), the browser sends
   `file.finish` with the offered SHA-256.
6. The transfer is reported as successful only after an authenticated `file.complete` with
   the matching transfer ID and SHA-256. A digest mismatch, protocol error, timeout or
   disconnect fails the transfer and closes or aborts it.

Chunk data is Base64 inside a JSON envelope and still passes Noise encryption and BLE
fragmentation. The sender never writes a file to disk on the browser side; the native receiver
owns quarantine, verification and publication.

## Browser and platform limits

- Web Bluetooth requires a secure context (HTTPS or localhost) and a Chromium-based browser
  with Web Bluetooth enabled.
- The Android app uses Bluetooth Classic (RFCOMM) and has no BLE peripheral role, so the
  browser cannot reach it.
- iOS Safari offers no Web Bluetooth. The "Mit iOS teilen" system share sheet remains the only
  iOS path from the page; the page cannot verify whether the native app completes that
  handoff.
- Physical-device validation of browser ↔ Windows and browser ↔ iOS pairing, SAS display and
  file transfer has not been performed. Real ATT MTU behavior, transfer speed on physical BLE
  links and cross-platform interoperability therefore remain outstanding.
- The browser is not a general-purpose Ecosys client: text/clipboard receiving, file receiving
  and persistent peer identities are not implemented in `/web`.

## Security boundaries

- The Noise session is mandatory for all application data. A GATT connection, a Bluetooth name
  or a successful build is not authentication.
- There is no plaintext compatibility fallback. Malformed fragments, handshake payloads,
  authentication failures, duplicate/replayed message IDs, invalid envelopes or sender
  mismatches fail closed and close the session.
- The SAS code is visible on both sides and must be confirmed locally on both sides before the
  session is authorized.
- Private keys, session keys and file contents are not logged or uploaded. The browser identity
  is memory-only and not persisted.
- This is an implementation and automated-test result, not an independent security audit or a
  production certification.

## Test status

Automated tests cover the browser Noise module, protocol layer and page flow on Node
(`cd website/web/tools && npm install && npm test`):

- Noise XX handshake, SAS derivation, encrypted frames and pairing confirmation compatibility
  against an independent Noise implementation (`noise-c` compiled to WebAssembly) using the
  exact suite and prologue, in both initiator and responder roles.
- SAS derivation against the shared Rust core reference vector and formatting.
- Device ID derivation, envelope encoding/validation, sender binding and replay rejection.
- Encrypted frame round-trips, tamper detection and terminal session closure.
- BLE fragment writer/reassembler round-trips and malformed-sequence rejection.
- A DOM/browser-flow test (jsdom) with a simulated BLE peer: Web Bluetooth connection, Noise
  XX handshake, matching SAS display and confirmation gate, encrypted `file.offer` →
  `file.accept` → `file.chunk`/`file.ack` → `file.finish` → `file.complete` for multiple files,
  SHA-256 verification, disconnect cleanup and a wire check that no file names or contents
  appear in plaintext.

The Rust core test suite and native app builds are unchanged by this browser feature. Physical
browser ↔ Windows/iOS tests, a security review of the browser Noise integration and the
browser bundle are still open.

## Files

- `website/web/index.html`, `website/web/app.js`: `/web` UI and Web Bluetooth transport
  integration (connection, SAS confirmation dialog, encrypted session status, file send
  progress and errors).
- `website/web/ecosys-noise.js`: bundled local Noise/protocol module.
- `website/web/tools/src/ecosys-noise.js`, `website/web/tools/build.mjs`,
  `website/web/tools/package.json`, `website/web/tools/package-lock.json`: module source,
  pinned dependencies and build script.
- `website/web/tools/test/*.test.mjs`: Node protocol, interop and browser-flow tests.
- `website/index.html`, `website/README.md`: honest status text for `/web`.
- `docs/web-browser-transfer.md`: this document.

Native app code, the shared Rust core and the discovery work in other areas are not changed by
this feature.
