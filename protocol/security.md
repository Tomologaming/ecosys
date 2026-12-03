# Ecosys Security and Pairing Protocol

**Status:** Normative target design for Ecosys v1. The implementation is not complete.
**Canonical architecture:** `VERSCHLÜSSLUNG.MD` and ADR-001.

## Security goals

- Bluetooth discovery and transport connectivity never imply identity or authorization.
- Application payloads are accepted only after an authenticated encrypted session exists.
- The same session protocol works over GATT, L2CAP, RFCOMM, Wi-Fi/LAN and USB.
- Unknown or incompatible peers fail closed. There is no plaintext fallback for sensitive data.

## Cryptographic protocol

Ecosys v1 uses the audited Noise implementation `snow` with the exact pattern and suite:

`Noise_XX_25519_ChaChaPoly_BLAKE2s`

Do not implement cryptographic primitives, Noise message processing, nonce management, or key derivation manually.

- Curve25519 ephemeral and static DH keys are provided by Noise.
- ChaCha20-Poly1305 protects handshake payloads and transport messages.
- BLAKE2s provides the Noise handshake hash and HKDF used by the specified SAS derivation.
- A fresh Noise handshake is required for every connection.
- The prologue is the UTF-8 bytes of `ecosys/1` followed by the canonical Ecosys service UUID bytes.
- The responder's and initiator's HELLO payloads are encrypted inside Noise handshake messages.
- Device names and other identifying metadata MUST NOT be included in BLE advertisements.

This replaces the earlier, incompatible ECDSA-P256/ECDH-P256/AES-GCM proposal in this document. Do not mix the two designs or introduce a second custom handshake.

## Handshake and authentication

Use Noise XX in the prescribed role order:

1. Initiator sends Noise message 1 (`e`).
2. Responder sends Noise message 2 (`e, ee, s, es`) with its encrypted HELLO payload.
3. Initiator sends Noise message 3 (`s, se`) with its encrypted HELLO payload.
4. Both sides complete the Noise handshake and obtain the remote static public key and handshake hash.
5. Each side checks the remote static public key against its local trust store.
6. A previously unknown key requires explicit user confirmation using the short authentication string below. A rejected or mismatched confirmation closes the connection and stores nothing.
7. Only after the handshake and required trust decision are complete may the session enter `authenticated`.

A Bluetooth address, advertised service UUID, local name, device ID string, or successful GATT connection is never proof of identity.

## First-time pairing and trust

For a new peer, derive the comparison code exactly as specified:

- Input key material: Noise handshake hash.
- KDF: HKDF-BLAKE2s.
- Info: UTF-8 `ecosys/sas/1`.
- Display: first four output bytes interpreted as an unsigned big-endian integer modulo 100,000,000, formatted as eight digits in two groups of four.

Both users must compare the codes and explicitly confirm. A mismatch, timeout, rejection, disconnect, or malformed handshake aborts pairing. Apply the specified 15-second per-step handshake timeout and maximum three pairing attempts per five minutes.

Trust is pinned to the remote Noise static public key (32 bytes), never to a Bluetooth address or display name. A changed key for a known device is a hard warning and MUST NOT silently replace the stored key. Store local static private material only in the platform's protected secret store; never log or export it.

## Encrypted transport

After Noise completes, use its two directional transport cipher states for every application message. Let the audited Noise implementation manage AEAD nonces and message counters.

- No application message is sent or accepted before authentication.
- No custom AES-GCM wrapper, ad-hoc nonce format, or plaintext compatibility fallback is permitted.
- Authentication-tag failure, replay/out-of-order state errors, malformed frames, size-limit violations, and protocol-version mismatch abort the session.
- A fresh handshake creates fresh ephemeral keys and transport state. Closing a session discards its cipher states and ephemeral secrets.
- Apply bounded message sizes and strict parser limits before allocating or processing payloads.

The transport adapter only moves opaque bytes. Framing and reassembly must not parse application payloads before the secure session layer authenticates and decrypts them.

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

Only `secure` sessions may exchange application-level messages. A failed or rejected transition closes the session. There is no transition from a failed handshake to plaintext operation.

## Required implementation safeguards

- Use the exact `snow` Noise suite; pin and audit dependencies.
- Keep long-term static private keys in Keychain, Android Keystore, Windows CNG/DPAPI-backed storage, or the corresponding platform secret store.
- Zeroize temporary secret material where supported by the selected library and platform.
- Never log private keys, session keys, SAS derivation material, file contents, or sensitive metadata.
- Enforce one active session per peer, handshake timeouts, rate limits, and bounded frame/message sizes.
- Fuzz frame and message parsers; test handshake failure, MITM, replay, truncation, tampering, disconnects, and key changes.
- Require a structured cryptographic review before production release.

## Implementation status

The Rust core implements the Noise XX handshake state, SAS derivation, encrypted mutual CONFIRM_PAIR, a trust-store interface, and an authorized SecureSession API. The M2 core slice adds encrypted frame helpers, a bounded incremental stream decoder for fragmented/coalesced input, and terminal session closure on malformed inbound frames or authentication failures. These APIs are not yet integrated into any live shipping-client transport.

The Android RFCOMM, Windows RFCOMM/BLE, iOS BLE and Web Bluetooth shells now run in fail-closed transport-only mode:
- Bluetooth discovery and socket/GATT connection remain available.
- Legacy plaintext JSON application sends are rejected.
- Incoming legacy payloads are discarded before JSON/application parsing.
- Hello and clipboard UI actions are disabled; clipboard receive handlers no longer apply plaintext content.
- Android and Windows include a shared state gate distinguishing transport connection, Noise handshake, authorization, and authenticated session. A pinned-key match or explicit SAS approval is required before the gate may become authenticated; no current platform integration can reach that state.
- The iOS BLE manager no longer writes or parses legacy Hello JSON. Its test action is disabled; incoming legacy BLE payloads are discarded before framing or JSON parsing.
- The Web Bluetooth bridge can discover/connect and queue files locally, but no longer sends legacy HELLO/file messages or parses incoming ECS1/JSON data. Its send handler exits before reading file chunks, and GATT writes to Windows/iOS servers are rejected until authenticated.
- Historical “trusted” flags represent only old local UI approval. They are not Noise static-key pins, are not cryptographic identity, and do not authorize any application message.

The platform-integrated encrypted frame writer/receive loop, live end-to-end handshakes, Windows and iOS native bindings, and Keychain/Windows protected identity adapters are still missing. Android JNI and Android Keystore-backed identity/trust persistence are present, but live RFCOMM orchestration and device-level validation remain outstanding. The in-memory Rust trust store is test-only. iOS Share Extension sending also remains disabled. The in-memory Rust trust store is test-only.

This fail-closed change is a deliberate compatibility break: clients on this branch cannot exchange application messages with older builds. Discovery and Bluetooth connection remain available; app data resumes only after a compatible authenticated Noise session is implemented on both peers.

Until the Rust core is integrated, platform keys are protected, and the Noise session is negotiated by both endpoints:

- Keep new user-content transfers disabled.
- Do not send files, shared text/images, notifications, or other new payload types.
- Do not describe a locally confirmed peer as cryptographically trusted.
- Keep any legacy behavior clearly marked as unencrypted and unsuitable for sensitive data.
- Never enable a send action merely because discovery or transport connection succeeded.

## Compatibility

Security protocol versioning is independent of the outer `ecosys/1` envelope. A peer that does not support the required security version MUST fail closed. A future incompatible Noise suite or handshake change requires an explicit security-version/upgrade decision and test vectors.
