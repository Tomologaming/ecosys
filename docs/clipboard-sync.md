# Encrypted Clipboard Sync (Text v1)

Status: 30 December 2026. Source implementation is complete on Windows, Android and iOS;
Rust core tests and Windows builds pass. Android/iOS compilation and physical-device
validation are outstanding. This is not a production security certification.

## Scope and design

Ecosys copies text between the user's own paired devices without a cloud, account or relay.
Only `text/plain` is supported in v1; images and other clipboard types are ignored.

The flow uses the existing authenticated Noise session and encrypted application frames:

1. A device that is allowed to share with the current peer announces
   `clipboard.state { enabled: true, maxChars: 65536 }`.
2. While the app is active/foreground, the client detects a local text clipboard change and
   builds a `clipboard.set` message with Rust. The Rust encoder derives the sender ID from the
   local Noise public key and computes the hash and UTF-8 byte count.
3. The envelope is sent only when the Noise session is authenticated, application frames are
   ready, the peer is locally allowlisted, the peer has announced `enabled: true` and the text
   fits the peer's `maxChars`.
4. The receiver accepts the message only if it passed Noise authentication, sender binding,
   schema validation, replay protection and local peer allowlisting. It applies the text to the
   local clipboard, remembers its hash/change marker and does not echo it back.

Each platform derives the authenticated peer ID (`noise-…`) directly from the remote Noise
static key through the shared Rust core. This works immediately after pairing, without waiting
for a hello or text message.

## Wire rules

`clipboard.state` payload: `{ "enabled": bool, "maxChars": 0..=65536 }`.
`clipboard.set` payload:

```json
{ "text": "hallo", "format": "text/plain", "hash": "sha256:d3751d33f9cd5049", "bytes": 5 }
```

- Text must be non-empty and at most 65,536 Unicode code points.
- `hash` is `sha256:` plus the first 16 lowercase hex characters of SHA-256 over the UTF-8
  text. `bytes` is the exact UTF-8 byte length.
- The 60 KiB envelope limit still applies. Text with many multi-byte characters can reach the
  code-point limit but exceed the envelope limit; encoding then fails, and the client shows a
  non-content error instead of sending.
- `format` is a bounded printable string. Unknown formats remain structurally valid in Rust so
  a future format does not break the session, but platform dispatchers must ignore them.
- Invalid hash, byte count, empty text, oversized text or out-of-range state fields are rejected
  in Rust and never reach the UI.
- No clipboard message is sent before the Noise session and application-frame gate are ready.
  There is no plaintext fallback.

## Consent and privacy

Consent is explicit per authenticated peer. The user toggles sharing for the currently
connected peer; the client stores only that peer's Noise-bound `noise-…` ID:

- Windows: `%LOCALAPPDATA%\Ecosys\clipboard-peers.json` (versioned allowlist; corrupt files
  fail closed to empty).
- Android: SharedPreferences string set `clipboardPeers`.
- iOS: UserDefaults string array under `ecosys.clipboard.allowedPeerIDs.v1` (main app only;
  the Share Extension never reads or writes the pasteboard or the allowlist).

A changed peer key produces a new device ID and requires fresh consent. Disconnecting clears
the active session state but keeps the allowlist; the toggle shows off/unavailable until the
peer connects again.

Clipboard text and its hash are kept in memory only. They are never written to preferences,
allowlist files, logs, crash reports or other storage. Received values that arrive while the
iOS app is inactive are kept as at most one volatile pending value and dropped on session end
or peer change. Managed/Swift string memory cannot be guaranteed to be zeroized.

## Echo suppression and manual send

Normal polling sends each distinct local value once and suppresses the value just applied from
the peer. The explicit "Jetzt senden" action may resend one unchanged value, including a value
just received, without permanently disabling echo suppression. A failed automatic send is
retried at most once on the next poll. Disabling sharing, a peer change or session end clears
the send/pending state.

## Platform limits

- Windows: detects changes with a WinForms timer on the STA/UI thread while the app runs and
  the secure channel is ready. Access can fail transiently when another app holds the
  clipboard; such errors are ignored. Background operation requires the app to be running.
- Android: uses `ClipboardManager.addPrimaryClipChangedListener` only between `onResume` and
  `onPause`. Android 10+ blocks clipboard reads for apps without focus, so automatic sync works
  only while Ecosys is visible; "Jetzt senden" is the reliable manual path. No foreground
  service or background clipboard reader is added.
- iOS/iPadOS: `UIPasteboard` has no change notification, so the app polls `changeCount` only
  while active. Reading the pasteboard may trigger the system paste-permission prompt. The app
  writes incoming values only while active; background reception is best effort in volatile
  memory and can be lost if iOS suspends the app. There is no background clipboard mode or
  entitlement.
- All platforms: clipboard access is inherently visible to the operating system and other
  clipboard-aware apps. Ecosys does not claim to protect the clipboard from the OS.

## Test status

- Rust core: 74 tests pass, including clipboard hash/byte/limit validation, unknown formats,
  state bounds, encoders, FFI exports and peer-ID derivation. Run with
  `cargo test --manifest-path core/Cargo.toml`.
- Windows: `Ecosys.Windows` and `Ecosys.SelfTest` build with 0 warnings and 0 errors on Linux
  with `-p:EnableWindowsTargeting=true`. Pure clipboard rule/coordinator checks passed in a
  temporary Linux harness. The Windows SelfTest executable and WinForms app were not run here.
- Android: source and JVM tests were added, but no JDK/Gradle/Kotlin toolchain was available in
  the implementation workspace, so nothing was compiled or executed. The new JNI peer-ID
  export must be validated at runtime on a device.
- iOS: source and XCTest files were added and registered in the Xcode project, but Swift/Xcode
  was unavailable, so nothing was compiled or executed.
- No physical-device or cross-platform (Windows ↔ Android ↔ iOS) clipboard test has been run.

## Remaining device checks

1. Compile Android (`gradle assembleDebug`, `gradle testDebugUnitTest`) and iOS (Xcode build,
   `EcosysTests`), including all new files and JNI/C exports.
2. Pair real devices on each transport (RFCOMM, BLE, LAN) and verify that peer IDs derived from
   the Noise key match the sender IDs in validated envelopes.
3. Verify explicit consent on both sides, rejection without consent, toggle persistence across
   restarts and required re-consent after a peer key change.
4. Copy ASCII, emoji/CJK, multi-line text, near-limit text and oversized text; verify UTF-8
   byte counts, envelope-limit errors and no clipboard content in logs or storage.
5. Verify echo suppression, manual resend, failed-send retry, disconnect/peer-change cleanup
   and no stale value applied on reconnect.
6. On Android, check Android 10+ focus restrictions and resume/pause listener behavior. On iOS,
   check the system paste-permission prompt, foreground/background transitions, pending-value
   handling and that the Share Extension never touches the pasteboard. On Windows, check STA
   clipboard contention and WinForms UI state.
7. Run sustained multi-device and reconnect tests, then review privacy behavior before release.
