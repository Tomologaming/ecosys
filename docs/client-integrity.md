# Client Integrity and Signed File Verification

This document describes the defence-in-depth layer against modified or foreign
clients and manipulated files. It builds on the existing Noise XX encrypted
session, SAS pairing and pinned Noise static keys (`protocol/security.md`).

## Device signing key

Each device derives a deterministic Ed25519 signing key from its long-term Noise
static private key:

```text
seed = SHA-256("ecosys/device-signing-key/1" || 0x00 || noise_static_private_key)
```

The private seed stays inside the platform's protected identity handling; the
64-character lowercase hex Ed25519 public key is the device's **signing key**.
It is derived inside the shared Rust core, so Windows, iOS, Android and the web
bundle produce the same key for the same Noise key.

## `device.announce`

After a Noise session is authorized, both clients automatically send one
`device.announce` envelope inside the authenticated encrypted session:

```json
{
  "deviceName": "Momos Laptop",
  "platform": "windows",
  "signingKey": "<64 lowercase hex Ed25519 public key>",
  "signingKeySignature": "<128 lowercase hex>",
  "official": true,
  "officialVersion": "1.2.0",
  "officialArtifactSha256": "",
  "officialSignature": "<128 lowercase hex>"
}
```

- `signingKeySignature` signs
  `ecosys/device-announce/1\n<deviceId>\n<signingKey>` with the device signing
  key. `deviceId` is the `noise-…` ID derived from the Noise static public key,
  and the Rust validator requires the signature to belong to the authenticated
  envelope sender.
- `official` is `true` only if the client embedded a valid project-signed
  `ecosys-build.json` (see `docs/update-signing.md`). The `officialSignature`
  covers `ecosys/build-attestation/1\n<platform>\n<officialVersion>\n<officialArtifactSha256>`
  and is verified against the project public key embedded in core. The message
  stays syntactically valid if the project signature is forged; peers then
  treat the build as **unofficial** and show a warning instead of dropping the
  session.
- Peers pin the announced signing key per `noise-…` device ID (Windows:
  `%LOCALAPPDATA%\Ecosys\peer-signing-keys.json`, iOS/Android: protected
  preferences/UserDefaults). A changed signing key for a known device raises a
  warning and must not be silently trusted.
- A peer that never announces (old build) is treated as unofficial for file
  offers and for the strict setting.

### Only allow official clients

Every client has a persisted setting:

- Windows: **Nur offizielle Clients zulassen** in the settings page,
- iOS/Android: **Nur offizielle Clients zulassen** in the client-protection card,
- Web: **Nur offizielle Clients zulassen** checkbox in `/web`.

Default is off: unofficial peers get a clear warning banner/toast and the
connection stays usable, because sideloaded/free-Apple-ID or debug builds have no
official attestation. When enabled, a peer without a valid official claim is
disconnected immediately (or after a 5-second announce timeout) and file
transfers are refused.

## Signed file checksums

Every `file.offer` (and legacy `file.start`) carries two additional fields:

```json
{
  "transferId": "t-…",
  "fileName": "bericht.pdf",
  "size": 184320,
  "chunks": 6,
  "sha256": "<64 lowercase hex>",
  "signer": "<64 lowercase hex Ed25519 device signing key>",
  "signature": "<128 lowercase hex>"
}
```

The signature covers:

```text
ecosys/file-sha256/1
<transferId>
<fileName>
<size>
<chunks>
<sha256>
```

The receiver:

1. validates the signature with `signer` (the Rust core rejects unsigned or
   modified offers fail-closed),
2. compares `signer` with the signing key pinned for the authenticated Noise
   peer from `device.announce`,
3. accepts chunks only after consent and the existing sequential validation,
4. recomputes SHA-256 (and size) over the quarantined bytes before publishing.

A signature mismatch, missing pinned key, digest mismatch or size mismatch is
shown clearly in German as **„Die Datei ist beschädigt oder manipuliert“** (or
„Signatur ungültig“) and the partial file is deleted. A valid signature binds the
checksum to the paired device key even if a file is later copied out of the
session.

## Offline file verification

An offline companion manifest (`ecosys-file-manifest/1`) lets a file be checked
without a live session, for example from USB:

```json
{
  "format": "ecosys-file-manifest/1",
  "transferId": "offline",
  "fileName": "foto.jpg",
  "size": 12345,
  "chunks": 1,
  "sha256": "<64 lowercase hex>",
  "senderDeviceId": "noise-…",
  "signer": "<64 lowercase hex>",
  "signature": "<128 lowercase hex>"
}
```

The signature covers the same file descriptor as online offers. Offline checks:

1. decode and verify the signature with `signer`,
2. require `signer` to match a **previously known/pinned** signing key of the
   device (unknown devices are rejected; there is no TOFU offline),
3. recompute SHA-256 and size of the file.

Any mismatch reports the file as damaged or manipulated. The manifest can be
generated with `ecosys-release file-manifest` (see `docs/update-signing.md`).
Windows offers **Datei offline prüfen…**, iOS and Android offer equivalent
two-step pickers; the verify helpers live in the shared Rust core and the
platform integrity modules.

## Platform status

| Feature | Windows | iOS | Android | Web |
|---|---|---|---|---|
| Signed file offers | yes | yes | yes | yes |
| `device.announce` + official check | yes | yes | yes | yes |
| Warning for unofficial peers | yes | yes | yes | yes |
| Setting „Nur offizielle Clients zulassen“ | yes | yes | yes | yes (localStorage) |
| Embedded `ecosys-build.json` | embedded/adjacent; generated by release workflow | bundle resource; generated by release workflow | `assets/ecosys-build.json`; generated by release workflow | `ecosys-build.json` next to `/web`; not generated by release-safe |
| Offline update install | yes (file/USB) | OS/Sideloadly | OS/APK | — |
| Offline file verify | yes (UI) | helper + two-step UI | helper + two-step UI | — |

iOS builds installed with Sideloadly and a free Apple ID use no paid
entitlements, no App Group and no additional Keychain/network entitlement for
this feature; the build attestation is a bundled JSON file and verification uses
the shared Rust core.

## Limits and remaining verification

- The check identifies the *declared* build. A modified client can strip the
  check or copy an official attestation; enabling the strict setting and checking
  the shown build version are user-visible mitigations, not runtime DRM.
- First-announce signing-key pinning is TOFU after Noise pairing. A changed key
  is warned about; the Noise static-key pin remains the primary identity anchor.
- Compiled and tested in this workspace: Rust core tests (`cargo test
  --all-targets`, 82 tests), Windows `dotnet build` with `EnableWindowsTargeting`
  (0 warnings/errors), web crypto tooling tests and bundle build (`npm test`,
  `npm run build`). Not compiled/tested here: Swift/Xcode, Kotlin/Gradle/Android
  SDK, physical iPhone/Android devices, a real Windows 11 auto-update/USB install,
  and a real browser↔device session.
