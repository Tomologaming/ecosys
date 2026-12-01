# ADR-001: Shared Rust security core and Noise XX

- **Status:** Accepted as the target architecture for Ecosys v1
- **Date:** 2026-11-30
- **Decision owners:** Ecosys project

## Context

The repository currently has native Bluetooth and protocol implementations in Swift, Kotlin, and C#. The authenticated encrypted session is not implemented. The current `protocol/security.md` also described an ECDSA-P256/ECDH-P256/AES-GCM handshake that conflicts with the newer `VERSCHLÜSSLUNG.MD` implementation plan.

Implementing cryptography independently in each platform would multiply the number of security-sensitive implementations and increase the risk of behavioral drift.

## Decision

Use one transport-independent Rust crate (`ecosys-core`) for framing, Noise handshake/session state, pairing/SAS, trust decisions, and transfer state. Use thin native platform adapters for Bluetooth, UI, file access, and protected secret storage.

The v1 handshake is exactly:

`Noise_XX_25519_ChaChaPoly_BLAKE2s`

Use the audited Rust `snow` crate for Noise. Use only audited standard implementations for supporting primitives. Platform bindings are planned through UniFFI for Swift/Kotlin and an appropriate C# binding for Windows.

The first implementation uses Noise XX for all peers. Do not introduce the older ECDSA-P256/ECDH-P256/AES-GCM custom handshake or silently mix its identity model with Noise static keys.

## Consequences

- A single core and shared test vectors define security behavior across platforms.
- Each platform still needs a native BLE transport and secure secret-store adapter.
- Existing clients remain unencrypted until the core is integrated on both ends. New user data types remain blocked until then.
- The current iOS Share Extension cannot send securely by itself; it must use the same authenticated session implementation as the receiving peer.
- An initial M1 Rust crate now exists with the Noise handshake, SAS derivation, mutual encrypted pairing confirmation, encrypted transport API, framing, and in-memory tests. The native clients do not use it yet.
- The SAS display is a confirmation aid for the first pairing, not a substitute for Noise authentication.

## Required follow-up milestones

1. Finish M1: run cargo tests, add fixed protocol test vectors, property/fuzz tests, and validate failure paths.
2. M2: integrate the same core with Android and Windows BLE/GATT adapters and protected secret stores.
3. M4/M6: add iOS Keychain and Share Extension integration, followed by macOS and Linux.
4. Do not enable file or share sending until both communicating endpoints pass authenticated-session and negative security tests.
