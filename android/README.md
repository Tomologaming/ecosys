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

## Design system

The UI uses a dark emerald liquid-glass design system that matches the Ecosys app icon.

- `res/values/colors.xml` — colour tokens (deep emerald page, glass surfaces, light green
  accents, success/warning/error tones, text and border colours).
- `res/values/dimens.xml` — spacing scale, corner radii, touch target sizes and type sizes.
- `res/values/styles.xml` — dark `AppTheme` and matching `EcosysDialogTheme`.
- `res/drawable/` — glass card, hero, button, input, status pill, dialog, focus ring and
  vector icons (including the phone/tablet/computer sync illustration).
- `StatusMessage.kt` — maps technical transport states to short German messages and a status
  tone. Raw technical details stay in the activity log.
- Launcher icons are generated from `icon/ecosys-appicon-1024.png` for all densities and for
  the adaptive icon (full-bleed background layer).

The activity keeps all existing Bluetooth, Noise XX, SAS pairing, secure text and peer-history
logic. Clipboard and file transfer remain disabled behind the fail-closed session gate.

## Live RFCOMM pairing

The live RFCOMM transport now drives the shared Rust Noise XX initiator/responder handshake using
bounded two-byte big-endian message lengths. First-time peers display the Rust-derived SAS and
require explicit local approval, followed by encrypted mutual `CONFIRM_PAIR`; reconnects require a
matching pinned static key and encrypted proof of possession. Handshake timeout, rejection,
transport failure and disconnect paths close in-memory state and keep the application-data gate
closed.

## Secure text messaging and remaining boundaries

The live RFCOMM reader now decrypts complete frames through the Rust session, validates the bounded `ecosys/1` envelope, binds `sender` to the authenticated Noise static key and applies replay protection before invoking the app callback. The Activity routes validated hello, text and receipt events into its UI. User-initiated text sends use the shared Rust envelope encoder and authorized Noise frame API; received text triggers a Rust-encoded delivery receipt. Clipboard and file transfer remain disabled. A generated identity or connected RFCOMM socket is not an authenticated peer.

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
