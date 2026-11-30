# Changelog

All notable changes to Ecosys are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and the project currently uses an Unreleased section until the first version is tagged.

## [Unreleased]

### Added
- Introduced this changelog. Future changes should be recorded here under the
  appropriate category.
- Added an iOS Share Extension that accepts shared text and images from other apps,
  stores them in the shared Ecosys app-group inbox, and displays the pending items in the app.

### Security
- Authenticated, encrypted sessions are not implemented yet. Bluetooth traffic
  is currently unencrypted; clipboard sharing remains opt-in and should not be
  used for sensitive information. See [protocol/security.md](protocol/security.md).
