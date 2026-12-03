# Ecosys Android

Kotlin app with Classic Bluetooth RFCOMM transport (server and client), Android Bluetooth
permissions, discovery/connection UI and the shared Rust Noise XX core through JNI.

## Implemented

- Rust JNI operations for Noise identity generation, the three-message Noise XX handshake,
  SAS lookup, encrypted mutual pairing confirmation, pinned-key authorization and encrypted
  frame operations.
- Android Keystore AES-256-GCM wrapping for the static Noise private key and authenticated
  storage for remote Noise static-key pins.
- Fail-closed Bluetooth transport and application-data gate.

## Live RFCOMM pairing

The live RFCOMM transport now drives the shared Rust Noise XX initiator/responder handshake using
bounded two-byte big-endian message lengths. First-time peers display the Rust-derived SAS and
require explicit local approval, followed by encrypted mutual `CONFIRM_PAIR`; reconnects require a
matching pinned static key and encrypted proof of possession. Handshake timeout, rejection,
transport failure and disconnect paths close in-memory state and keep the application-data gate
closed.

## Not connected yet

The authenticated Rust session is retained, but the post-handshake reader still discards incoming
bytes. The bounded encrypted application-frame decoder and encrypted application-message path are
not connected. Text, clipboard and file sending
remain disabled. A generated identity or connected RFCOMM socket is not an authenticated peer. Pairing success alone does not enable application data.

## Build and tests

~~~bash
gradle assembleDebug
gradle testDebugUnitTest
cargo test --manifest-path core/Cargo.toml
~~~

PR #100 Android CI passed on implementation commit `adc4dcd`: Rust tests, native builds for
arm64-v8a/armeabi-v7a/x86_64, APK build, JVM tests and native-library packaging.

See [the Android Noise integration notes](../docs/android-noise-jni.md) for key handling,
trust ordering and the remaining integration gates.
