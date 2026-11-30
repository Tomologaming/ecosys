# Changelog

All notable changes to Ecosys are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project currently uses an Unreleased section until the first version is tagged.

## [Unreleased]

### Added
- Added live Bluetooth LE discovery to the iOS Share Extension using the same Ecosys service UUID, advertisement-name fallback, and unfiltered scan strategy as the main iOS app. Found devices are selectable and explicitly marked as not yet authenticated.

### Changed
- Reworked the iOS Share Extension into a standalone, animated share surface that handles the selected content in its own sandbox and no longer requires an App Group entitlement.
- Added a panic action that cancels the share flow and removes temporary imported content. Secure device transmission remains disabled until authenticated encryption is implemented.

### Added
- Introduced this changelog. Future changes should be recorded here under the
  appropriate category.
- Added an iOS Share Extension that accepts shared text and images from other apps,
  stores them in the shared Ecosys app-group inbox, and displays the pending items in the app.

### Security
- Authenticated, encrypted sessions are not implemented yet. Bluetooth traffic
  is currently unencrypted; clipboard sharing remains opt-in and should not be
  used for sensitive information. See [protocol/security.md](protocol/security.md).
