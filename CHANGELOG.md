# Changelog

All notable changes to Ecosys are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project currently uses an Unreleased section until the first version is tagged.

## [Unreleased]

### Security
- Aligned the normative security protocol with the v1 Noise XX design in `VERSCHLÜSSLUNG.MD`, replacing the conflicting ECDSA-P256/ECDH-P256/AES-GCM proposal.
- Recorded ADR-001: use a shared Rust security core with the audited `snow` Noise implementation; explicitly keep new user-content transfers disabled until both endpoints authenticate and encrypt sessions.

### Added
- Added live Bluetooth LE discovery to the iOS Share Extension using the same Ecosys service UUID, advertisement-name fallback, and unfiltered scan strategy as the main iOS app. Found devices are selectable and explicitly marked as not yet authenticated.
- Introduced this changelog. Future changes should be recorded here under the appropriate category.
- Added an iOS Share Extension that accepts shared text and images from other apps and handles them locally in its own sandbox.

### Changed
- Reworked the iOS Share Extension into a standalone, animated share surface that handles selected content in its own sandbox and no longer requires an App Group entitlement.
- Added a panic action that cancels the share flow and removes temporary imported content. Secure device transmission remains disabled until authenticated encryption is implemented.

### Security
- Authenticated, encrypted sessions are not implemented yet. Existing Bluetooth traffic is not fully protected by an Ecosys authenticated session; clipboard sharing remains opt-in but is still unencrypted. Do not use legacy sharing for sensitive information.
