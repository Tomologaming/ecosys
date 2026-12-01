# Changelog

All notable changes to Ecosys are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project currently uses an Unreleased section until the first version is tagged.

## [Unreleased]

### Added
- Added the initial transport-independent Rust core crate with the Noise XX handshake, zeroizing persistent identity-key type, HKDF-BLAKE2s pairing-code derivation, encrypted mutual pairing confirmation, a trust-store interface, encrypted session messages, bounded framing, and the encrypted HELLO payload codec.
- Added in-memory handshake tests covering identity-key generation, matching pairing codes, encrypted round-trips, rejection of unconfirmed peers, trusted-peer reconnects, and modified ciphertext.

### Changed
- Aligned the normative security protocol with VERSCHLÜSSLUNG.MD: Noise_XX_25519_ChaChaPoly_BLAKE2s is the single v1 handshake suite; the conflicting ECDSA-P256/ECDH-P256/AES-GCM proposal is no longer the target design.
- Recorded ADR-001 for a shared Rust security core with thin native platform shells.

### Security
- The Rust core is an initial M1 slice only. Platform bindings, protected persistent secret stores, native transports, timeouts/rate limits, transfer/resume, fuzzing, and an independent cryptographic review are not complete.
- The iOS Share Extension send action must remain disabled until both endpoints use the authenticated encrypted session and platform trust storage.
- Existing app traffic has not yet been migrated to the secure core. Legacy Bluetooth traffic, including clipboard paths, must not be treated as end-to-end encrypted or used for sensitive information.
