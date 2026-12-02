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

### Changed
- Standardized the v1 security design on Noise_XX_25519_ChaChaPoly_BLAKE2s; the earlier ECDSA-P256/ECDH-P256/AES-GCM proposal is no longer the target session protocol.
- Moved Android RFCOMM, Windows RFCOMM/BLE, iOS BLE and the Web Bluetooth bridge into transport-only mode. Bluetooth discovery and connection remain available, but legacy app-message and file-transfer sends are blocked and incoming legacy payloads are discarded before application parsing.
- Changed Windows and iOS GATT servers to explicitly reject unauthenticated write requests instead of acknowledging discarded payloads.
- Disabled legacy Hello and clipboard-sharing controls and removed the old Android clipboard listener/handlers and Windows clipboard polling/sender. The web bridge keeps local file selection/preview but removes the legacy file sender and incoming JSON/file parser; the Windows ECS1/JSON passthrough assembler and iOS legacy ECS1 send/reassembly paths were removed.
- Re-labelled historical device approvals as local-only UI choices. They are not Noise static-key pins and are not cryptographic proof of device identity.
- Marked Android/Windows P-256 identity helpers as legacy display identity material, not the Ecosys v1 Noise identity.

### Security
- A Bluetooth socket, GATT subscription, device name, address, service UUID, local device ID or historical approval never authorizes application data.
- A new peer requires explicit SAS approval; a known peer requires a matching pinned Noise static public key. Only after authorization and completed Noise session establishment may the app-data gate open.
- No plaintext fallback is permitted. The encrypted transport writer/receive decoder, native Rust bindings, protected platform Noise-key storage, persistent Noise-key trust stores and live end-to-end handshakes are still missing.
- The Rust M1 core is an initial implementation slice, not a production security certification. Its tests and the Android NDK/JNI build and all platform builds/tests for the fail-closed migration have not yet been verified; independent cryptographic review, fuzzing and physical-device interoperability validation are still required.
- The iOS Share Extension may stage selected content locally, but it must not transmit until both endpoints use the authenticated encrypted session.
