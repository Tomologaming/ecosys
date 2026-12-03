# Changelog

All notable changes to Ecosys are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project currently uses an Unreleased section until the first version is tagged.

## [Unreleased]

### Fixed
- Removed obsolete iOS BLE frame-accumulator reset calls after legacy frame reassembly was removed; incoming unauthenticated payloads continue to be discarded before parsing.

### Added
- Added an Android JNI facade for Rust Noise XX covering static identity generation, three-message handshake operations, SAS retrieval, encrypted mutual pairing confirmation, trust authorization, and session encrypt/decrypt. Opaque native handles are owned and freed by typed Kotlin wrappers.
- Added Android Keystore AES-256-GCM wrapping for the persistent Noise static private key and authenticated storage for pinned remote Noise public keys. Private-key plaintext is unwrapped only for the duration of a handshake callback and cleared afterward.
- Added Android NDK build automation for arm64-v8a, armeabi-v7a and x86_64, plus host Rust core tests on pull requests.
- Added the transport-independent Rust core with Noise_XX_25519_ChaChaPoly_BLAKE2s, zeroizing identity-key handling, HKDF-BLAKE2s SAS derivation, encrypted mutual pairing confirmation, a trust-store interface, encrypted session messages, bounded framing, and an encrypted HELLO codec.
- Added Android and Windows secure-session gates with separate transport, handshake, pairing/authorization and authenticated states.
- Added Android regression tests for transport-only connections, known-peer key-pin authorization, first-time SAS approval, and disconnect reset; added Windows self-test assertions for the closed-by-default gate.
- Added ADR-001 for the shared Rust security core, ADR-002 for the fail-closed migration, and a platform-by-platform M2 security status document.
- Added a terminally fail-closed SecureSession API with encrypted frame helpers, explicit close/active state, and zeroizing temporary plaintext buffers.
- Added a bounded incremental stream FrameDecoder for fragmented and coalesced frames, with a 64-frame per-feed limit and reset-on-invalid-input behavior.
- Added regression tests for fragmented/coalesced framing, encrypted-frame round trips, malformed-frame closure, and terminal closure after ciphertext tampering.
- Added M2 Secure Session Engine implementation notes and updated README, core documentation, protocol status and roadmap.

### Changed
- Standardized the v1 security design on Noise_XX_25519_ChaChaPoly_BLAKE2s; the earlier ECDSA-P256/ECDH-P256/AES-GCM proposal is no longer the target session protocol.
- Moved Android RFCOMM, Windows RFCOMM/BLE, iOS BLE and the Web Bluetooth bridge into transport-only mode. Bluetooth discovery and connection remain available, but legacy app-message and file-transfer sends are blocked and incoming legacy payloads are discarded before application parsing.
- Changed Windows and iOS GATT servers to explicitly reject unauthenticated write requests instead of acknowledging discarded payloads.
- Disabled legacy Hello and clipboard-sharing controls and removed the old Android clipboard listener/handlers and Windows clipboard polling/sender. The web bridge keeps local file selection/preview but removes the legacy file sender and incoming JSON/file parser; the Windows ECS1/JSON passthrough assembler and iOS legacy ECS1 send/reassembly paths were removed.
- Re-labelled historical device approvals as local-only UI choices. They are not Noise static-key pins and are not cryptographic proof of device identity.
- Marked Android/Windows P-256 identity helpers as legacy display identity material, not the Ecosys v1 Noise identity.
- Kept the platform send gates closed: the new Rust framing/session APIs are not yet wired into Android, Windows, iOS or Web Bluetooth transports.

### Security
- A Bluetooth socket, GATT subscription, device name, address, service UUID, local device ID or historical approval never authorizes application data.
- A new peer requires explicit SAS approval; a known peer requires a matching pinned Noise static public key. Only after authorization and completed Noise session establishment may the app-data gate open.
- No plaintext fallback is permitted. The shared Rust core now provides encrypted session/frame APIs and bounded incremental frame decoding, but live platform transport adapters, end-to-end handshakes, Windows/iOS native bindings and protected identity/trust adapters are still incomplete.
- The Rust M1/M2 core remains an implementation slice, not a production security certification. The Android/Windows/iOS CI checks for merged PR #95 passed; the new M2 core changes still require CI validation. Independent cryptographic review, fuzzing and physical-device interoperability validation remain outstanding.
- The iOS Share Extension may stage selected content locally, but it must not transmit until both endpoints use the authenticated encrypted session.
