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

## Not connected yet

The JNI handshake/session API is not yet driven by the live RFCOMM reader/writer. The Android
screen does not yet present the live Noise SAS confirmation flow, and no authenticated frame
decoder or encrypted application-message path is connected. Text, clipboard and file sending
remain disabled. A generated identity or connected RFCOMM socket is not an authenticated peer.

## Build and tests

~~~bash
gradle assembleDebug
gradle testDebugUnitTest
cargo test --manifest-path core/Cargo.toml
~~~

See [the Android Noise integration notes](../docs/android-noise-jni.md) for key handling,
trust ordering and the remaining integration gates.
