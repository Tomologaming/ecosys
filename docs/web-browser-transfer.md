# Web browser transfer (Noise XX over Web Bluetooth)

**Status (2 January 2027):** The `/web` page supports encrypted file sending **and**
receiving in source, and the Windows and iOS apps have a dedicated **Browser** send
section. Automated browser-module, protocol and DOM/browser-flow tests cover both
directions. Physical-device validation between a Chromium browser and the Windows or
iOS app has not been performed yet.

## Scope

The `/web` page is a sender and receiver browser client:

- **Senden:** The user selects files locally in the browser (nothing is uploaded to a
  server), connects to an Ecosys BLE peripheral (Windows or iOS app) with Web
  Bluetooth and acts as the GATT central and Noise XX **initiator**. Files are sent
  with the acknowledged `file.offer` → `file.accept` → `file.chunk`/`file.ack` →
  `file.finish` → `file.complete` flow.
- **Empfangen:** The same authenticated session can carry files from the Windows or
  iOS app to the browser. The browser shows each incoming offer and waits for an
  explicit local accept or reject before any chunk is accepted. Accepted chunks are
  kept only in browser memory, verified against the signed SHA-256 checksum, and
  offered to the user with a **Speichern** button that uses the normal browser
  download (Blob download). The page never stores a file without that user action.
- The page has a visible **Senden / Empfangen** mode switch. Sending remains the
  default; receiving has its own offer, progress and saved-file area.
- The page still supports local file selection and the "Mit iOS teilen" system
  share sheet on browsers without Web Bluetooth.

Native apps do not list a browser as a normal discovered device. Windows and iOS show
a separate **Browser** section with clear instructions:

1. Open `https://ecosys.devs.surf/web/` in Chrome or Edge (Chromium with Web
   Bluetooth and HTTPS) on a device with Bluetooth. iOS Safari cannot receive
   directly because it offers no Web Bluetooth.
2. Switch `/web` to **Empfangen** and open the Bluetooth device picker.
3. Select the Windows PC or iPhone in the picker. Keep the native app open and in
   the foreground; the device advertises the Ecosys BLE service.
4. Compare the eight-digit SAS code on both screens and confirm it locally on both.
5. In the app's Browser section choose **Datei an Browser senden** (Windows) or
   **An Browser senden** (iOS) and pick a file. The browser shows the offer; accept
   it, watch the progress and use **Speichern** after verification.

The browser cannot be discovered by a native BLE scan because it has no BLE
peripheral role. The browser always connects to the native BLE peripheral, and the
native app then sends its file offers inside that authenticated session.

## Protocol compatibility

The browser uses the same wire protocol as the shared Rust core:

- Noise suite: `Noise_XX_25519_ChaChaPoly_BLAKE2s`.
- Prologue: UTF-8 `ecosys/1` followed by the raw 16-byte Ecosys service UUID.
- Three Noise XX handshake messages with empty payloads. No HELLO, device name or user
  data is placed in the handshake.
- SAS derivation: HKDF-BLAKE2s (HMAC-BLAKE2s-256) over the Noise handshake hash, info
  `ecosys/sas/1`, first four output bytes as a big-endian unsigned integer modulo
  `100_000_000`, shown as eight digits in two groups of four.
- Pairing control: encrypted mutual `CONFIRM_PAIR` (`0x02`) or `REJECT_PAIR` (`0x03`)
  inside Noise transport messages before authorization.
- Transport messages: Noise transport encryption (ChaCha20-Poly1305) inside the bounded
  two-byte big-endian stream frame used by the shared core.
- Application envelopes: `ecosys/1` JSON with `sender` derived as `noise-` plus the
  lowercase hexadecimal BLAKE2b-256 digest of the sender's 32-byte Noise static public
  key.
- Per-session replay protection for application `messageId` values, schema validation
  and peer-bound sender checks before dispatch. Unknown message types close the
  session.
- Encryption and hashing primitives come from the audited `@noble/curves`,
  `@noble/ciphers` and `@noble/hashes` libraries, bundled locally into
  `website/web/ecosys-noise.js`. The page loads no third-party script or font from the
  network.

## BLE transport framing

Browser and native peers use the shared BLE transport framing for **every** Noise
message (handshake messages, pairing confirmation and encrypted application frames):

- `0x01`: complete message in one packet.
- `0x02`: first fragment, two-byte big-endian total length, then fragment bytes.
- `0x03`: middle fragment.
- `0x04`: last fragment, completing the announced total length.

The browser writes to the Ecosys TX characteristic and receives notifications on RX.
The reassembler is strict: unknown kinds, gaps, duplicate starts, non-canonical
lengths, oversized packets or truncation clear the partial state and close the secure
session. There is no unfragmented or plaintext fallback. The outbound packet size is
conservative and adapts to the observed ATT notification size, clamped to the Web
Bluetooth write limit.

## Handshake, SAS and trust model

1. After the GATT connection and RX notifications are ready, the browser starts the
   Noise XX initiator handshake. The native Windows/iOS BLE peripheral acts as the
   Noise XX responder.
2. The browser receives the responder's message 2 and sends message 3. Both sides then
   hold the same handshake hash and SAS.
3. The browser displays the SAS code. The local user must compare it with the code
   shown by the native app and explicitly confirm. Rejecting sends an encrypted
   `REJECT_PAIR` and closes the connection.
4. Only after local confirmation does the browser send its encrypted `CONFIRM_PAIR`.
   It authorizes the session only after it also receives the peer's authenticated
   confirmation.
5. Before authorization, every inbound byte is treated as Noise handshake/pairing
   control data. After authorization, every inbound application message must decrypt,
   validate and bind to the authenticated remote key. Any failure closes the session.

The browser has no protected OS key store. It generates a fresh Noise static keypair in
memory for each connection attempt and never persists it. Therefore each browser
connection appears to native apps as a new, unknown peer and always requires the SAS
comparison on both sides. The browser does not store trust pins and does not change
existing Noise pins on native devices (native trust stores record the new browser key
after a confirmed pairing; the browser itself keeps no Noise identity or trust state).
Native trust stores are bounded (for example 128 peers on Windows/iOS), so repeated
browser reconnects consume new peer slots and can eventually fill a native store; pin
management or a persistent browser identity is future work.

## Client integrity and signed file checksums

The browser uses the same signed file checksums as the native clients (see
`docs/client-integrity.md`):

- After authorization, both sides send `device.announce` with the Ed25519 device
  signing key derived from the Noise key and a signature over the device ID and key.
- The browser verifies the announce binding, the optional official project build
  signature and keeps the announced signing key for the current session only. It does
  not persist a signing key.
- Every `file.offer` (and legacy `file.start`) carries `signer` and an Ed25519
  `signature` over transfer ID, file name, size, chunk count and SHA-256. The browser
  validates the signature in the protocol module and additionally requires `signer`
  to equal the signing key announced by the authenticated peer in this session.
- A missing, invalid or unbound signature is rejected fail-closed with `file.reject`
  or `file.error`; the offer is never accepted and no download is offered.
- The browser recomputes SHA-256 over all received chunks before it marks a file as
  verified. A digest or byte-count mismatch fails the receive, sends `file.error`
  (`hash_mismatch` or `size_mismatch` where applicable) and discards the memory buffer.

The browser also signs its own `file.offer` messages when sending. The native receiver
verifies that signature with the browser's announced device signing key, exactly as it
does for another native peer. Because the browser identity is memory-only, repeated
connections appear as new devices and may require a new first-time announce.

## File transfer flow

### Browser sends to a native device

1. The user selects one or more local files. Each file is read in the browser and
   hashed with SHA-256. Maximum file size is 100 MiB (protocol v1). Files are sent one
   at a time.
2. The browser sends an encrypted, signed `file.offer` with a fresh random transfer ID,
   file name, size, chunk count (`ceil(size / 32768)`), SHA-256 digest, signer and
   signature.
3. The native receiver must show the offer and obtain explicit user consent. Until
   then the browser waits. `file.reject` or `file.error` ends that file's transfer.
4. After `file.accept`, the browser sends one 32 KiB chunk at a time and waits for the
   matching authenticated `file.ack` (exact index) before sending the next chunk. Stale
   duplicate acknowledgements are ignored; unexpected ones fail the transfer. Timeouts
   retransmit a bounded number of times with a new message ID and the same transfer ID
   and chunk data.
5. After the last acknowledged chunk (or immediately for an empty file), the browser
   sends `file.finish` with the offered SHA-256.
6. The transfer is reported as successful only after an authenticated `file.complete`
   with the matching transfer ID and SHA-256. A digest mismatch, protocol error, timeout
   or disconnect fails the transfer and closes or aborts it.

### Native device sends to the browser

1. The native app is the BLE peripheral/responder and is connected to the browser via
   the authenticated Noise XX session. The app's Browser section sends a signed
   `file.offer` from the file selected there.
2. The browser validates the offer signature and the announced device signing key and
   shows the offer with file name, size and sender. It does **not** accept
   automatically. The user must choose **Annehmen** or **Ablehnen**. Rejecting sends
   `file.reject`.
3. On accept, the browser sends `file.accept` and accepts sequential 32 KiB chunks.
   Each chunk must match the offered transfer ID, have the exact expected index and
   valid Base64/length. After each accepted chunk the browser sends `file.ack`; the
   progress bar updates with received bytes.
4. The sender ends the file with `file.finish` (iOS/browser flow) or `file.complete`
   (legacy Windows/Android flow). The browser verifies the SHA-256 and total byte count
   itself, then confirms with `file.complete` when the sender expects an
   acknowledgement. A mismatch discards the data and reports the file as damaged or
   manipulated.
5. After successful verification the received file appears in the browser's receive
   list with a **Speichern** button. Clicking it creates a Blob and triggers the normal
   browser download under the offered file name. Nothing is written to disk before
   that click.
6. `file.cancel`, `file.error`, disconnect or a security failure aborts the receive,
   clears the memory buffer, revokes any object URL and removes the progress state.

Received chunk data is Base64 inside a JSON envelope and still passes Noise encryption
and BLE fragmentation. The transfer is capped at 100 MiB per file and 3,200 chunks;
the browser keeps the accepted bytes in memory until the user saves the file or
disconnects.

## Browser and platform limits

- Web Bluetooth requires a secure context (HTTPS or localhost) and a Chromium-based
  browser with Web Bluetooth enabled.
- The browser is always the BLE central and cannot advertise itself. A native app must
  stay open and keep its BLE peripheral active while the browser connects.
- iOS Safari offers no Web Bluetooth, so an iPhone browser cannot receive directly.
  A Chromium browser on a computer or Android device can still connect to the iPhone
  app's BLE peripheral while the app is in the foreground. The "Mit iOS teilen" system
  share sheet remains the only iOS Safari path from the page; the page cannot verify
  whether the native app completes that handoff.
- The Android app uses Bluetooth Classic (RFCOMM) and has no BLE peripheral role, so it
  cannot send to or receive from `/web` over Web Bluetooth.
- Physical-device validation of browser ↔ Windows and browser ↔ iOS pairing, SAS
  display, file sending and browser file receiving has not been performed. Real ATT MTU
  behavior, transfer speed on physical BLE links and cross-platform interoperability
  therefore remain outstanding.
- The browser is not a general-purpose Ecosys client: text/clipboard receiving and
  persistent peer identities are not implemented in `/web`.
- The page remains a static HTML/CSS/JavaScript application with a locally bundled
  Noise module. It is not a React build and has no runtime network dependency.

## Security boundaries

- The Noise session is mandatory for all application data. A GATT connection, a
  Bluetooth name or a successful build is not authentication.
- There is no plaintext compatibility fallback. Malformed fragments, handshake
  payloads, authentication failures, duplicate/replayed message IDs, invalid envelopes
  or sender mismatches fail closed and close the session.
- The SAS code is visible on both sides and must be confirmed locally on both sides
  before the session is authorized.
- Incoming file offers are never accepted silently. The browser requires an explicit
  local accept before it sends `file.accept`, stores no chunk before consent, verifies
  the signed checksum and only offers a download after successful verification.
- Private keys, session keys and file contents are not logged or uploaded. The browser
  identity and signing key are memory-only and not persisted. File data stays in
  browser memory until the user saves or rejects it.
- This is an implementation and automated-test result, not an independent security
  audit or a production certification.

## Test status

Automated tests cover the browser Noise module, protocol layer and page flow on Node
(`cd website/web/tools && npm install && npm test`):

- Noise XX handshake, SAS derivation, encrypted frames and pairing confirmation
  compatibility against an independent Noise implementation (`noise-c` compiled to
  WebAssembly) using the exact suite and prologue, in both initiator and responder
  roles.
- SAS derivation against the shared Rust core reference vector and formatting.
- Device ID derivation, envelope encoding/validation, sender binding and replay
  rejection, including signed file offers and `device.announce` binding.
- Encrypted frame round-trips, tamper detection and terminal session closure.
- BLE fragment writer/reassembler round-trips and malformed-sequence rejection.
- A DOM/browser-flow test (jsdom) with a simulated BLE peer: Web Bluetooth connection,
  Noise XX handshake, matching SAS display and confirmation gate, encrypted
  `file.offer` → `file.accept` → `file.chunk`/`file.ack` → `file.finish` →
  `file.complete` for multiple files in both directions, signed announce and signed
  offer verification, SHA-256 verification, browser save/download action, disconnect
  cleanup and a wire check that no file names or contents appear in plaintext.

The Rust core test suite and native app builds are unchanged by this browser feature.
Physical browser ↔ Windows/iOS tests, a security review of the browser Noise
integration and the browser bundle are still open. Windows and iOS compile status is
reported by their own build jobs; no physical device run was available in the
development workspace.

## Files

- `website/web/index.html`, `website/web/app.js`: `/web` UI and Web Bluetooth
  transport integration (connection, SAS confirmation dialog, encrypted session status,
  send/receive mode switch, incoming offer consent, receive progress, browser download
  save, send progress and errors).
- `website/web/ecosys-noise.js`: bundled local Noise/protocol module.
- `website/web/tools/src/ecosys-noise.js`, `website/web/tools/build.mjs`,
  `website/web/tools/package.json`, `website/web/tools/package-lock.json`: module
  source, pinned dependencies and build script.
- `website/web/tools/test/*.test.mjs`: Node protocol, interop and browser-flow tests.
- `website/index.html`, `website/README.md`: honest status text for `/web`.
- `docs/web-browser-transfer.md`: this document.
- `de/technology/web-browser.mdx`, `en/technology/web-browser.mdx`: German and English
  Mintlify documentation for the browser client.
- `windows/Ecosys.Windows/`, `ios/Ecosys/`: separate Browser send sections and
  instructions on the native clients.

The shared Rust core protocol and the Noise core are unchanged by the browser receive
feature; signed file checksum support comes from PR #165 (`docs/client-integrity.md`).
