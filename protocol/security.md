# Ecosys Security and Pairing Protocol

**Status:** Normative target design, partially implemented. The implementation snapshot below is
as of 3 December 2026.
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

The shared Rust core implements Noise XX, SAS derivation, encrypted mutual CONFIRM_PAIR, pinned-key authorization, an authorized SecureSession, authenticated frame helpers, bounded stream framing, ecosys/1 schema validation, sender binding to the remote Noise static key, replay protection, bounded text/receipt/file encoders, the consent-gated `FileTransferReceiver` and a bounded delivery-receipt ledger.

- Android: JNI + Android Keystore; live RFCOMM Noise XX/SAS and authenticated encrypted-frame I/O. Incoming envelopes are validated in Rust and routed to the Android UI only after sender binding and replay checks. RFCOMM connection attempts are throttled per Bluetooth address.
- iOS/iPadOS: Swift C ABI + device-only Keychain; live CoreBluetooth Noise XX/SAS and authenticated encrypted-frame I/O. Missing identity records fail closed if trust pins remain; BLE connection attempts are throttled per CoreBluetooth peer UUID.
- Windows: C ABI + .NET wrapper + DPAPI CurrentUser; live RFCOMM/BLE GATT Noise XX/SAS and authenticated encrypted-frame I/O. Incoming envelopes are validated and routed to the Windows UI. Consent-gated file transfer is implemented in both directions over RFCOMM and fragmented BLE: offers need explicit approval, chunks are validated and hashed by Rust before quarantine writes, SHA-256 and byte count are verified before publishing under a safe local name, and partial files are deleted on rejection, protocol error or disconnect. Authenticated BLE application frames are fragmented/reassembled with the shared Rust transport framing; handshake/control messages stay raw. RFCOMM and GATT connection attempts are throttled per OS device identifier.
- Web Bluetooth: no Noise binding and no secure application-data path.

Only validated receive-side hello, text and delivery-receipt messages are displayed on all native clients. User-initiated encrypted text sending is implemented on Android, Windows and iOS. Android, Windows and iOS implement consent-gated file transfer (Android RFCOMM, Windows RFCOMM/BLE, iOS BLE with shared Rust fragmentation); clipboard sharing remains disabled everywhere. Physical-device validation, cross-platform file-transfer interoperability tests, fuzzing and independent cryptographic review remain outstanding. This is not a production security certification.

## Compatibility

This is an intentional compatibility break: clients on the fail-closed branch cannot exchange
application messages with older builds. Discovery and Bluetooth connection remain available; app
data resumes only after a compatible authenticated Noise session and encrypted frame path are
implemented on both peers. Never enable a send action merely because discovery, transport
connection, local history approval or a successful build succeeded.
