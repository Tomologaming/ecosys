# M2 security migration: fail-closed native and browser transports

**Status:** The fail-closed migration and Android JNI/Keystore integration are merged. The M2 Rust Secure Session Engine additions are under review and awaiting CI validation.
**Decision:** See [ADR-002](adr/ADR-002-fail-closed-legacy-transports.md).

## Result

The native clients and browser bridge now distinguish a Bluetooth transport from an authenticated Ecosys session.
A successful RFCOMM socket, GATT subscription, or BLE connection is not a trusted peer and does
not permit application messages. GATT server writes are explicitly rejected with an
insufficient-authentication error until the secure session exists.

| Platform | Discovery / connection | Legacy app send | Legacy app receive | User-content UI |
|---|---|---|---|---|
| Android | Available via RFCOMM | Always rejected | Bytes discarded before JSON parsing | Hello and clipboard disabled |
| Windows | Available via RFCOMM and BLE | Failed task; no plaintext writer | Bytes discarded before message parsing | Hello and clipboard disabled |
| iOS | Available via BLE central/peripheral | Hello sender disabled | Bytes discarded before ECS1/JSON parsing | Hello test disabled; Share Extension sending disabled |
| Web | Available via Web Bluetooth GATT | HELLO/file sends blocked | Bytes discarded before ECS1/JSON parsing | Local queue/preview only; send disabled |

## Security state model

The Android and Windows shells define the following states:

`disconnected → transport_connected → handshaking → pairing_pending → authorization_granted → authenticated`

Only `authenticated` enables application data. Current platform code can reach only
`disconnected` and `transport_connected`: Rust FFI bindings and platform handshake drivers have
not yet been added. On disconnect, the state resets to `disconnected`.

The state gate is a guardrail, not a cryptographic primitive. The Rust core now also exposes an authorized encrypted session and bounded frame decoder, but no live platform transport invokes them yet. The gate has separate authorization paths:
an existing peer must match its pinned Noise static key, while a new peer must complete the local
SAS approval. Both paths move to `authorization_granted`; only then may the Rust core finish the
authenticated session and transition to `authenticated`.

## Removed insecure assumptions

- A Bluetooth name, address, service UUID or transport connection is not peer identity.
- A previous local “trust” / confirmation toggle is not a Noise public-key pin.
- Clipboard consent is not a substitute for confidentiality or integrity.
- ECS1 framing is transport framing, not encryption.
- A plaintext HELLO is not permitted as a compatibility handshake.
- No platform should automatically fall back to plaintext if the secure session fails.

Existing peer history is retained to avoid deleting user data, but its old `trusted` bit is treated
as **local UI approval only**. The UI labels this distinction explicitly.

## Remaining M2 work: integrate the core into live transports

1. Produce stable Rust FFI surfaces for Kotlin, C# and Swift.
2. Add protected static Noise key persistence per platform.
3. Add a persistent trust store keyed by the remote Noise static public key.
4. Implement Noise XX over live RFCOMM/GATT BLE transport bytes; do not reuse the old JSON envelope.
5. Exchange HELLO only inside encrypted Noise handshake payloads.
6. Wire the Rust encrypted-frame API and incremental decoder into bounded live transport read/write loops.
7. Make UI states reflect handshake, SAS comparison, accepted/rejected pairing and authenticated status.
8. Add cross-platform test vectors and negative tests; test physical devices and reconnects.
9. Only then enable clipboard, file transfer, Web Bluetooth sending and Share Extension sending.

## Validation status

The merged PR #95 passed its Android, Windows and iOS CI checks, including the Android Rust core
tests, NDK native builds and APK packaging. The new M2 Rust session/framing changes in this branch
have not yet been run in CI and are not presented as build-verified or production-ready.
