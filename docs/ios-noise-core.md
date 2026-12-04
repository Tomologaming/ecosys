# iOS Rust Noise Core Integration

**Scope:** iOS/iPadOS Swift binding and protected identity/trust persistence.
**Status:** Rust/Swift bridge, device-only Keychain identity/trust storage and live CoreBluetooth Noise XX/SAS pairing are merged on main (PRs #97 and #98). The corrected PR #98 iOS build passed CI; signed physical-device validation remains pending.
**Current status (4 December 2026):** The live BLE receive path uses Rust authenticated frame decryption, `ecosys/1` validation, sender binding and replay protection, then routes validated hello/text/receipt messages into the SwiftUI surface. User-initiated text sending and automatic delivery receipts are integrated; clipboard and file transfer remain disabled.

## Architecture

- The shared Rust crate is built as a static library for iOS device arm64 and simulator arm64/x86_64.
- `ios/NativeCore/include/ecosys_core.h` defines the narrow C ABI.
- `ios/Ecosys/Ecosys-Bridging-Header.h` exposes that ABI to Swift.
- `IOSNoiseCore.swift` owns native handles and releases them deterministically.
- The Rust core remains the only implementation of Noise XX, SAS derivation, encrypted pairing confirmation, trust authorization and authenticated frame encryption/decryption.

The Swift facade exposes the three-message Noise XX handshake, handshake completion, remote static-key inspection, SAS display, encrypted mutual pairing confirmation, authorization against Keychain-pinned keys, and encrypted frame operations. Native buffers are released through `ecosys_ios_buffer_free`, which zeroizes their bytes before freeing them.

## Keychain storage

The iOS app stores one versioned identity record under the generic-password service
`com.tomologaming.ecosys.noise.identity.v1`, account `static-keypair`:

- byte 0: record version (currently 1)
- bytes 1–32: Noise static public key
- bytes 33–64: Noise static private key

The item uses `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`. The private key is not stored in UserDefaults, the app container, logs, or source control. It is copied into a temporary Swift byte buffer only for a synchronous Rust handshake-construction call, then overwritten.

Remote Noise static public-key pins are separate Keychain generic-password items under
`com.tomologaming.ecosys.noise.trust.v1`, keyed by the lowercase hex representation of the 32-byte public key. Existing local history approvals are not imported as Noise pins.

**Platform limitation:** X25519 static keys are not generated as non-exportable Secure Enclave keys by this implementation. The private key is protected at rest by the device-only Keychain, but must be present briefly in process memory for the Rust Noise library to use it.

## Authorization boundary

- Swift loads the Keychain pin set and passes the concatenated 32-byte public keys to Rust.
- Rust compares a completed peer's remote static key against those pins.
- A new peer still requires local SAS approval and an authenticated encrypted `CONFIRM_PAIR` from the remote peer.
- After Rust authorizes the session, Swift persists the remote key pin. If persistence fails, Swift immediately closes and frees the new session.
- A transport connection or a successful Rust library build does not authenticate a peer.

## Build

The iOS workflow installs the Rust Apple targets and runs the host Rust tests. It then builds:

- `aarch64-apple-ios` for physical iPhone/iPad devices
- `aarch64-apple-ios-sim` and `x86_64-apple-ios` for simulator architectures

The simulator archives are combined with `lipo` into a universal static library. Xcode links the appropriate archive from `ios/NativeCore/lib/$(PLATFORM_NAME)`.

The Swift simulator tests inject an in-memory implementation of the persistence contract. GitHub's unsigned simulator build has no Keychain access-group entitlement (`errSecMissingEntitlement`), so these tests deliberately do not claim to validate the real Keychain service. The production app uses `IOSKeychainBackend` by default; its identity creation, restart persistence and trust-pin storage must be verified on a signed physical iPad/iPhone build.

## Live CoreBluetooth handshake

`BluetoothManager` now assigns the CoreBluetooth central role as the Noise initiator and the peripheral role as the Noise responder. The initiator sends Noise message 1 after the RX notification subscription is active; the responder returns message 2; the initiator returns message 3. Handshake payloads must be empty, so no application data can be smuggled in the clear during negotiation.

The Rust pending-session API derives the same SAS on both sides. A first-time peer sees a confirmation surface and must compare the code locally, then approve. Each side sends the encrypted `CONFIRM_PAIR`; Rust authorizes only after local and remote confirmation and Swift persists the remote static-key pin in Keychain. A previously pinned static key can reconnect without repeating first-pairing confirmation. Handshake and SAS approval each have a bounded timeout, and disconnect/rejection drops the in-memory handshake/session state.

The BLE adapter checks CoreBluetooth's current write/notification payload limit before sending each Noise message. It does not fragment Noise messages yet: if the negotiated ATT payload is too small, the handshake fails closed and the user must reconnect using a compatible transport configuration. Peripheral notifications are scoped to the active subscribed central; only one peripheral-side peer can be paired at a time.

The iOS BLE central and peripheral receive paths now pass complete encrypted frames to `IOSNoiseSecureSession.decryptFrame`; plaintext reaches only the synchronous `onSecurePayloadReceived` callback and its temporary buffer is cleared on return. `sendSecurePayload` uses `encryptFrame` and sends the resulting frame through the active CoreBluetooth role, respecting the negotiated ATT value limit. The separate `areApplicationFramesReady` state becomes true only after Noise mutual authorization and both BLE directions are present. User-facing `canSend` is enabled only while the authorized encrypted frame path is ready. Text envelopes are encoded by the Rust core, size-checked against the negotiated ATT write limit before encryption, and tracked for receipts only after successful writes.
- The Share Extension does not use this facade and must continue to keep its send action disabled.
- Authenticated frame I/O, user-initiated encrypted text and automatic delivery receipts are integrated; clipboard, images and file transfer remain disabled pending consent and their dedicated end-to-end gates.

This is an integration foundation, not a production security certification. Physical iPhone/iPad Keychain persistence and iOS ↔ iOS BLE pairing tests, cross-platform Android/Windows interoperability, physical cross-platform text/receipt interoperability, fuzzing and independent cryptographic review remain required.
