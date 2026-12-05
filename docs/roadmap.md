# Ecosys roadmap

**Status snapshot: 5 December 2026.** This roadmap describes implementation visible in the repository. A completed code item does not automatically mean that every physical device combination has been tested or that a feature is ready for general release. The order below is a priority order, not a calendar promise.

## How to read this roadmap

| Status | Meaning |
| --- | --- |
| Implemented | The code path is present and integrated. Physical-device validation may still be open. |
| Validation open | The implementation exists, but real-device, interoperability or security checks remain. |
| Planned | The complete feature is not implemented or is intentionally disabled. Preparatory code does not count as a usable feature. |

## Where the project stands

Ecosys can establish authenticated Bluetooth sessions and exchange encrypted text messages on Android, Windows and iOS. The three native clients use a shared Rust security core. Users approve a new peer by comparing a short authentication string (SAS), and the applications send text only through the authenticated Noise session.

Automatic delivery receipts are also implemented on all three native platforms. A receipt means that the peer technically received, decrypted and validated a message. It is not a read receipt.

The main remaining gap is validation on real devices. In particular, the Android, Windows and iOS combinations still need a repeatable physical-device test matrix. BLE also rejects payloads larger than the negotiated ATT value. It does not fragment them yet.

## Implemented foundation

### Shared security and protocol core

- [x] Shared Rust Noise XX core, pairing and trust state machine.
- [x] Encrypted `SecureSession` API with fail-closed behavior on authentication or framing errors.
- [x] Encrypted frame helpers and a bounded incremental stream decoder.
- [x] Bounded `ecosys/1` message validation for hello, hello.ack, ping/pong, text and receipts.
- [x] Sender identity bound to the authenticated Noise static key.
- [x] Per-session replay protection for recent message IDs, bounded to 4,096 entries.
- [x] Bounded delivery-receipt ledger and shared Rust encoders for text and receipt messages.
- [x] Validated hello, text and receipt events routed into the native application UIs.
- [x] Seeded fuzz corpora for message validation, sender binding, replay protection, frame decoding and receipt-ledger capacity.
- [x] Pull-request fuzz smoke tests and scheduled/manual 10-minute campaigns.

### Native platform integration

| Platform | Implemented integration | Current transport |
| --- | --- | --- |
| Android | Kotlin/JNI binding, Noise XX and SAS pairing, Android Keystore-protected identity and peer pins, authenticated frames, validated text and receipts | Bluetooth Classic RFCOMM |
| Windows | .NET 8 client, C ABI, DPAPI CurrentUser-protected identity and peer pins, Noise XX and SAS pairing, authenticated frames, validated text and receipts | RFCOMM and BLE GATT |
| iOS / iPadOS | Swift facade over the Rust C ABI, device-only Keychain identity and peer pins, Noise XX and SAS pairing, authenticated frames, validated text and receipts | CoreBluetooth BLE |

The Web Bluetooth bridge currently supports local discovery and staging only. It does not have an integrated Noise session. The iOS Share Extension can stage content locally, but it does not yet send that content to another device.

## Next work, in priority order

### 1. Validate interoperability on physical devices

**Status: validation open. This is the first release-readiness gate.**

Test every native platform pair:

- Android ↔ Windows
- Android ↔ iOS
- Windows ↔ iOS

For each pair, verify first-time pairing, matching and mismatching SAS values, reconnection to a pinned peer, unexpected identity-key changes, encrypted text in both directions, delivery receipts, disconnects and recovery. Record device models, operating-system versions, transport, negotiated BLE MTU and test results so failures can be reproduced.

A successful unit test or CI build is not a substitute for this matrix.

### 2. Measure BLE limits, then implement bounded fragmentation

**Status: planned. This is the next major implementation task after measuring real-device behavior.**

Today, a BLE payload that exceeds the negotiated ATT value is rejected before encryption. This is intentional fail-closed behavior; it avoids attempting to send an incomplete frame. It also means larger messages cannot be transported over BLE.

The next implementation should define a bounded fragmentation and reassembly layer for encrypted frames. It must handle incomplete, duplicate, delayed and out-of-order fragments, enforce total-size and memory limits, expire incomplete transfers and fail closed on invalid sequences. The authenticated Noise session must remain the only layer that encrypts and authenticates application data. Platform code must not create a plaintext fallback.

Add automated tests for fragment ordering, missing pieces, duplicate pieces, invalid lengths, timeouts, resource limits and tampering. Then repeat the BLE tests on actual iOS and Windows devices.

### 3. Improve connection UX, reliability and accessibility

**Status: planned.**

Make discovery, connecting, security verification, trust approval, authenticated connection and failure states consistent across the native clients. Users should be able to tell which peer they selected and whether the secure session is authorized. Add clear recovery instructions, consistent loading and error states, and accessibility checks for controls, focus and status announcements.

Also test disconnect/reconnect behavior and cleanup of session state so stale sessions cannot be reused.

### 4. Add clipboard sharing with explicit per-peer consent

**Status: planned and disabled.**

Before clipboard data can move between devices, users must explicitly enable sharing for each peer and be able to stop it just as easily. The implementation needs size limits, a clear indication when sharing is active and loop prevention so two devices do not repeatedly echo the same clipboard value.

Do not enable clipboard transport until the consent UI, message validation, authenticated send/receive path and cross-platform tests are complete.

### 5. Complete secure file transfer and Share Extension sending

**Status: planned and disabled.**

The project has file-transfer schema groundwork and local Share Extension staging. These are not a working file-transfer feature.

The complete flow still needs offer and accept, bounded chunks, acknowledgements, completion, integrity verification, cancellation, safe temporary storage, path sanitization and a defined resume strategy. The sender and receiver must both enforce limits and clean up incomplete transfers. The iOS Share Extension must remain local-only until the app-data path is integrated end to end and tested.

### 6. Complete security and release validation

**Status: partially implemented; important checks remain open.**

The current fuzz workflow runs short 45-second campaigns per target on relevant pull requests and pushes, plus weekly or manually triggered 10-minute campaigns. Still outstanding:

- multi-hour or multi-day fuzz campaigns,
- a reviewed regression corpus for confirmed failures,
- independent cryptographic review,
- physical-device interoperability and real BLE MTU validation,
- negative tests for identity changes, malformed frames, interrupted sessions and resource exhaustion.

A green build or fuzz run means only that the checks explored in that run passed. It is not a security certification.

### 7. Expand platforms and transports

**Status: future work.**

After the secure flow is stable on the existing native clients, possible expansion areas are:

- a complete Noise-secured Web Bluetooth session,
- a native macOS client,
- Wi-Fi/LAN transport,
- USB transport.

These are not implemented and have no committed delivery dates. They should reuse the shared Rust security core rather than introduce separate platform-specific cryptographic implementations.

## Release-readiness checklist

Before describing the current Bluetooth messaging flow as broadly validated, complete these checks:

- [ ] All three physical-device platform pairs pass the documented pairing and messaging matrix.
- [ ] BLE MTU behavior is measured and documented on real devices.
- [ ] BLE fragmentation, once implemented, passes bounded reassembly and failure-path tests.
- [ ] Disconnect, reconnect, changed-key and malformed-frame cases fail safely.
- [ ] Multi-hour or multi-day fuzz campaigns have been run and reviewed.
- [ ] An independent cryptographic review has been completed and findings addressed.
- [ ] The user interface clearly communicates peer identity, trust state and feature consent.

Clipboard, images and file transfer remain disabled until their individual consent, protocol and end-to-end gates are complete. No plaintext fallback is permitted.
