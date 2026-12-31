# NFC in Ecosys (Pairing and Transfer Trigger)

Status: source implementation for Android, iOS/iPadOS and Windows (30 December 2026).
Physical NFC hardware tests are still required (see "Limits and verification").

## Goal

NFC is a **proximity proof and explicit trigger**, not a bulk transport:

1. **Pairing / SAS replacement ("Mit NFC authentifizieren")**: while a Noise XX
   handshake is waiting for the SAS comparison, the user holds the two devices
   together. Both devices exchange a token that contains the current SAS and a
   fresh nonce. Each side accepts only when the peer token carries the same SAS
   as its own active pairing session. On success both apps confirm the pairing
   automatically (the same effect as tapping "Code stimmt überein" on both
   devices). No SAS comparison is skipped without an explicit user action.
2. **Transfer trigger ("Mit NFC senden")**: the sender arms NFC with a `send`
   token. Holding the devices together exchanges the token; after the exchange
   the file goes over the **existing** transport (RFCOMM, BLE or WLAN/LAN) and
   the existing encrypted file protocol. NFC never carries file bytes because
   its real-world throughput is far too low (typically a few kbit/s to a few
   hundred kbit/s, with large per-exchange latency, and no usable streaming
   socket).

Nothing NFC-related runs in the background. The Android HCE service answers
only while the app is in the foreground and an NFC mode was armed by the user.
The iOS Core NFC sheet and the Windows PC/SC reader poll start only after the
user taps an NFC button and stop when the view/dialog closes or the arm times
out (60 seconds).

## Platform matrix

| Platform | NFC role | Pairing (SAS) | Transfer trigger | Notes |
|---|---|---|---|---|
| Android | ISO-DEP **reader** (reader mode) and **card emulation** (Host Card Emulation) | Yes, with Android HCE as peer | Yes, app button and share-sheet entry "Mit NFC senden" | Exchange is bidirectional in one tap (reader token goes in the APDU, HCE token comes back). |
| iOS / iPadOS | ISO 7816 **reader only** (Core NFC) | Yes, against an Android HCE phone | Yes, against an armed Android phone (app only) | Core NFC needs a physical iPhone 7+ (iOS 13+), the `NFCReaderUsageDescription` key in `Info.plist`, the ISO 7816 select identifier in `Info.plist` and the `com.apple.developer.nfc.readersession.formats` entitlement (`TAG`, `NDEF`). Both Debug and Release build configurations must reference `Ecosys/Ecosys.entitlements`. Simulator has no NFC. **No card emulation**: another phone/writer cannot read an iPhone. |
| Windows | **Reader only** via PC/SC (`winscard.dll`) | Yes, against an Android HCE phone | Yes, against an armed Android phone | Needs a PC/SC NFC reader (e.g. ACR122U, PN532-based reader) with a vendor driver. Most PCs have no NFC hardware. No card emulation on Windows. |

Resulting peer combinations for NFC:

- Android ↔ Android: both roles available; one phone reads, the other emulates in the same tap.
- Android ↔ iOS: iPhone reads, Android emulates.
- Android ↔ Windows: PC/SC reader reads, Android emulates.
- iOS ↔ iOS, iOS ↔ Windows, Windows ↔ Windows: **not supported** over NFC
  (no card emulation on either side). These pairs keep the SAS code and use
  the existing transport; no NFC prompt is shown.

## User flows

- **Pairing mode**: each platform has an NFC section/button. Android has a
  "NFC-Pairing-Modus" switch that arms reader mode and HCE while the app is
  visible; it also auto-arms when a SAS dialog appears. iOS and Windows show
  "Mit NFC authentifizieren" in the SAS surface. Arming never connects to a
  device on its own; the existing transport handshake must already be active.
- **SAS auto-confirmation**: on a matching `pair` token both sides call the
  same local confirm path as the manual SAS button. The manual button stays
  available. A mismatching or malformed token is rejected and shown as a
  status message; pairing stays pending.
- **File transfer**: "Mit NFC senden" arms the NFC exchange with a `send`
  token. The file is chosen first (or in the same action). After the NFC
  exchange succeeded, the app continues the existing consented file flow over
  the authenticated transport. The receiver still sees the normal file offer
  and still has to accept it. On Android the share sheet exposes
  "Mit NFC senden" (`NfcShareActivity`), which passes the shared file URIs to
  the main app for the same armed-NFC path. iOS Share Extensions cannot use
  Core NFC (Apple restricts NFC sessions to the main app), so the iOS Share
  Sheet has no NFC entry; the main app has the button. Windows has the button
  on the files page.

## Token format (shared by all platforms)

ASCII/UTF-8, exactly 109 characters, no whitespace:

```
ecosys-nfc/1|<kind>|<fp>|<sas>|<nonce>|<mac>
```

| Field | Rule |
|---|---|
| `ecosys-nfc/1` | literal protocol version |
| `kind` | `pair` or `send` |
| `fp` | 16 lowercase hex chars: first 8 bytes of the sender's Noise static public key |
| `sas` | 8 decimal digits, no space (`"1234 5678"` → `"12345678"`); `00000000` for `send` |
| `nonce` | 32 lowercase hex chars (16 random bytes), new for every arming of an NFC action |
| `mac` | 32 lowercase hex chars: first 16 bytes of `HMAC-SHA256(key, message)` |

MAC inputs:

```
key     = UTF8("ecosys-nfc/1|mac|" + sas + "|" + fp)
message = UTF8("ecosys-nfc/1|" + kind + "|" + fp + "|" + sas + "|" + nonce)
```

Validation on every platform (fail closed, constant-time MAC compare, bounded
parser, exact field count):

1. Reject anything that is not exactly six `|`-separated fields (109 characters)
   with the fixed lengths and lowercase hex/digits above.
2. Recompute and compare the MAC.
3. For `pair`: the token SAS must equal the locally armed SAS of the active
   pairing session. The `fp` is shown as device identity and is not used as a
   trust anchor (a MAC cannot make the fingerprint a secret; the SAS from the
   Noise handshake is the shared secret).
4. For `send`: accepted as a handoff trigger only while a send/receive NFC
   action is armed locally. It carries no trust decision; the transport still
   runs Noise XX and SAS as before.
5. Replay protection: remember accepted peer nonces for 5 minutes (bounded
   table, max 256 entries) and reject duplicates.
6. Tokens with a different `kind` than the local armed action are rejected.
   A `send` token never confirms a SAS; a `pair` token never starts a transfer.

The SAS is derived by the Rust Noise XX core as before. Because the SAS is
only known to the two devices that finished the same handshake, receiving a
valid `pair` token with the same SAS proves that the peer knows the same
handshake; the physical tap provides proximity and explicit user intent. This
matches the assurance of comparing the SAS on both screens.

Test vectors (must be reproduced by the unit tests on every platform):

```
pair: ecosys-nfc/1|pair|0011223344556677|12345678|000102030405060708090a0b0c0d0e0f|86292302cb6b1f37ae6515cbcefe96db
send: ecosys-nfc/1|send|8899aabbccddeeff|00000000|f0e0d0c0b0a090807060504030201000|bf12cb0e347d408f0658dfe5d9ffcb7c
```

## NFC wire protocol (ISO-DEP / HCE)

Android HCE (`EcosysHceService`) emulates an ISO 7816-4 card with:

- AID: `F045434F5359534E4643` (`F0` + ASCII `ECOSYSNFC`), 10 bytes.
- `SELECT` APDU: `00 A4 04 00 0A F045434F5359534E4643`.
  - Armed: returns `9000`.
  - Disarmed / wrong AID: returns `6A82` (no such app); no token is disclosed.
- `EXCHANGE` APDU (custom instruction `0x10`):
  `80 10 00 00 <Lc> <UTF8 reader token>`; `Lc` is 109 (`0x6D`).
  - HCE validates the reader token (format, MAC, kind, replay) before any
    reply.
  - `pair`: accepted only when the incoming SAS equals the armed local SAS.
  - `send`: accepted only while a send/receive action is armed.
  - Mismatch or invalid token: `6985` (conditions not satisfied), empty data.
  - Success: HCE token (same kind, own fingerprint, own nonce) as response
    data + `9000`.
- Readers (Android reader mode, iOS `NFCISO7816Tag`, Windows PC/SC) send the
  same two APDUs and validate the response token with the same rules.

Both sides of one tap therefore receive and validate the other side's token
before any confirmation happens.

## Code map

- Android: `NfcToken.kt`, `NfcPairingCoordinator.kt`, `EcosysHceService.kt`,
  `NfcShareActivity.kt`, `res/xml/nfc_hce_service.xml`, entry points in
  `AndroidManifest.xml` and `MainActivity.kt`; tests in
  `android/app/src/test/kotlin/com/tomologaming/ecosys/NfcTokenTest.kt`.
- iOS: `ios/Ecosys/NfcToken.swift`, `ios/Ecosys/NfcAvailability.swift`,
  `ios/Ecosys/NfcCoordinator.swift`, entry points in `ContentView.swift`,
  `BluetoothManager.swift`, `Info.plist`, `Ecosys.entitlements`,
  `ios/Ecosys.xcodeproj/project.pbxproj`; tests in
  `ios/EcosysTests/NfcTokenTests.swift`.
- Windows: `windows/Ecosys.Windows/Nfc/NfcToken.cs`,
  `windows/Ecosys.Windows/Nfc/NfcPcscReader.cs`,
  `windows/Ecosys.Windows/Nfc/NfcPairingService.cs`; entry points in
  `UI/EcosysForm.cs` and `UI/Dialogs.cs`; checks in
  `windows/Ecosys.SelfTest/Program.cs`.
- Shared Rust core: unchanged (SAS derivation and pairing confirmation stay in
  the existing Noise implementation).

## Verification status (30 December 2026)

- Android: `gradle testDebugUnitTest --no-daemon` passed (52 tests, 10 of them in
  `NfcTokenTest`), `gradle assembleDebug --no-daemon` passed.
- Windows: `dotnet build windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release`
  and `dotnet build windows/Ecosys.SelfTest/Ecosys.SelfTest.csproj -c Release`
  passed with 0 warnings and 0 errors. The SelfTest executable is WinForms-based
  and was not run on Linux; the `NfcToken` checks were run separately in a plain
  .NET 8 console project (34 checks passed).
- iOS: no Xcode/Swift toolchain on the Linux build machine. The Swift sources
  and tests were not compiled; plist/entitlement parsing and pbxproj structure
  were checked statically. The CI iOS job must build and run `NfcTokenTests`.
- Not tested anywhere: real NFC hardware (Android ↔ Android, Android ↔ iPhone,
  Android ↔ Windows PC/SC reader), GUI runtime of the NFC buttons on Windows and
  iOS, and iOS NFC signing with the `TAG` entitlement.
- iOS availability diagnostics (31 December 2026): the app target's Release
  build configuration was missing `CODE_SIGN_ENTITLEMENTS`, so the shipped
  Release IPA had no NFC entitlement and `NFCTagReaderSession.readingAvailable`
  returned false even on a current iPhone. Release now uses the same
  `Ecosys/Ecosys.entitlements` as Debug. Before blaming the device, the app now
  checks simulator, `NFCReaderUsageDescription` and the ISO 7816 select
  identifier in the app bundle, and names the concrete cause. iOS public API
  cannot read the signed entitlement at runtime (the private `SecTask` calls
  failed to compile in CI), so `NFCTagReaderSession.readingAvailable == false`
  reports both remaining causes in one message: missing NFC entitlement in the
  signing profile or NFC restricted on the device. The provisioning profile used
  to sideload the unsigned CI IPA must still have the NFC Tag Reading capability
  enabled; free personal profiles may not include it.

## Limits and verification

- Real NFC hardware is required for end-to-end validation. This change was
  built/tested where tooling was available; physical Android ↔ Android,
  Android ↔ iPhone and Android ↔ Windows taps were not executed in this
  environment.
- iOS Core NFC cannot run in the Share Extension and cannot emulate a card;
  iOS NFC pairing/transfer therefore always needs an Android phone in NFC
  mode. Android Keystore/Keychain/DPAPI handling and the transport handshake
  are unchanged.
- Windows needs a PC/SC reader; without one the NFC action is disabled with a
  clear message. Android needs NFC hardware (the apps stay installable without
  it, `<uses-feature android:name="android.hardware.nfc" android:required="false"/>`).
- NFC token transmission is one shot per tap. If the NFCC drops the field the
  user taps again; no automatic retries happen in the background.
