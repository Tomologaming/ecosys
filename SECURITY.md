# Security Policy

Ecosys takes security seriously. It is a direct device-to-device application
with no cloud, account or relay server, and its security model depends on
authenticated encryption, explicit user consent and platform-protected keys.
This policy explains which versions receive fixes, how to report a
vulnerability and what to expect.

## Supported versions

Ecosys is under active development and has **no stable release yet**. Only the
current `main` branch receives security fixes. The `Safe` branch and CI
artifacts are test builds for the release process and are not separately
supported for security updates. Older commits, forks, third-party builds and
locally modified clients are not supported.

| Version | Supported |
|---------|-----------|
| `main` (current development) | Yes |
| `Safe` release branch, CI artifacts | Test builds only, no separate security support |
| Older commits, forks, local builds | No |

## How to report a vulnerability

**Do not open a public issue, discussion or pull request for a security
vulnerability.** Public disclosure before a fix puts users at risk.

Report privately through GitHub Security Advisories:

1. Open the repository's **Security** tab on GitHub.
2. Choose **Report a vulnerability**.
3. Describe the issue in the private advisory form.

Direct link:
[https://github.com/Tomologaming/ecosys/security/advisories/new](https://github.com/Tomologaming/ecosys/security/advisories/new)

If GitHub Advisories is not available to you, contact the maintainer Momo
(@Tomologaming) through GitHub or at **tomolo.gaming@outlook.de** (contact
taken from the repository's public commit history) and ask for a private
channel. Do not include vulnerability details or exploit material in a public
message.

## What to include

A useful report includes:

- **Summary:** a short description of the vulnerability and its impact.
- **Affected component and version:** for example Windows client, Android app,
  iOS app, `/web` browser app, the shared Rust core, the protocol or a
  specific commit/branch.
- **Platform and environment:** operating system, device model where relevant,
  transport used (RFCOMM, BLE GATT, WLAN/LAN TCP port 53318, Web Bluetooth),
  and app or commit version.
- **Steps to reproduce:** exact steps, preconditions (for example paired vs.
  unknown peer) and whether physical devices are required.
- **Expected and actual behavior:** what the security model promises and what
  happened instead.
- **Proof of concept or logs:** minimal test code, packet captures or redacted
  logs. Remove real private keys, clipboard text, message contents, file
  contents and personal data.
- **Suggested fix or mitigation:** optional, but helpful.
- **Disclosure preference:** whether you plan to publish and any deadline you
  propose.

Please give us a reasonable chance to fix the issue before public disclosure.
We will coordinate the disclosure timeline with you in the advisory.

## Response targets

These are targets, not guarantees. The project is maintained by a small team.

| Stage | Target |
|-------|--------|
| Acknowledge receipt | within 3 business days |
| Initial assessment and severity triage | within 10 business days |
| Fix or mitigation plan | after triage, depending on severity and complexity |

We will keep you updated in the private advisory and credit you in the fix or
advisory unless you ask to stay anonymous.

## Coordinated disclosure

- Work with us in the private GitHub Security Advisory until a fix or
  mitigation is available.
- We prefer to publish a GitHub Security Advisory together with the fix and a
  release or branch update.
- Do not publish exploit details, proof-of-concept files or unpatched issue
  reports publicly before the coordinated disclosure date.
- If you believe a vulnerability is being exploited in the wild, say so in
  the report so we can prioritize accordingly.

## Scope and security model

In scope are the code in this repository, especially:

- the shared Rust core (`core/`) and its Noise XX / SAS / frame / message /
  file / clipboard logic,
- the Windows, Android and iOS clients (`windows/`, `android/`, `ios/`),
- the `/web` browser app (`website/web/`) and its Noise Web Bluetooth path,
- platform identity and trust storage, pairing, file transfer and clipboard
  sharing.

The intended security model, documented in more detail in `docs/`,
`protocol/` and the documentation site, is:

- **No plaintext fallback.** A transport connection (Bluetooth RFCOMM, BLE
  GATT, WLAN/LAN TCP, Web Bluetooth) is not authentication. Application data
  is allowed only after the Noise XX handshake, SAS comparison and encrypted
  mutual confirmation complete. Authentication or framing failures close the
  session.
- **Noise XX with a shared Rust core.** Sessions use
  `Noise_XX_25519_ChaChaPoly_BLAKE2s` with the `ecosys/1` prologue. The Rust
  core owns the handshake, SAS derivation, encrypted frame operations, bounded
  frame decoding, `ecosys/1` validation, sender binding and replay protection.
  Platforms must not reimplement the cryptographic protocol.
- **SAS pairing and trust pins.** New peers require both sides to compare and
  confirm an eight-digit SAS. Known peers are pinned by their Noise static
  public key. A Bluetooth name, address, service UUID or previous local
  approval flag is not peer identity.
- **Protected key storage.** Android uses an Android Keystore AES-256-GCM
  wrapping key. iOS uses device-only Keychain records (Secure Enclave
  non-exportability is not claimed). Windows uses DPAPI CurrentUser. The
  browser identity is memory-only and not persisted, so every browser
  connection is a new peer and always needs SAS confirmation.
- **File transfer consent.** Incoming files require explicit user acceptance
  and are written only to private quarantine. They are published only after
  byte count and SHA-256 verification succeed; partial files are deleted on
  rejection, error, verification failure or disconnect.
- **Clipboard sync limits.** Only `text/plain` up to 65,536 Unicode code
  points and the 60 KiB envelope limit is supported. Sharing requires explicit
  per-peer consent on both sides. Clipboard text and hashes are kept in memory
  only and are never stored or logged. Polling is foreground/active only and
  is subject to OS clipboard restrictions. Images are not supported.
- **NFC is a proximity proof and trigger.** NFC tokens carry the active SAS
  and a nonce, are MAC-checked, bounded and replay-protected. A token never
  replaces the Noise handshake and NFC never carries file bytes. NFC works
  only with an Android HCE phone as the emulated side; iOS and Windows are
  readers only.
- **Browser `/web` limits.** The browser is a sender-only Noise XX initiator
  over Web Bluetooth. Incoming offers are rejected. There is no protected OS
  key store, no persistent identity and no plaintext fallback.

Out of scope or not claimed:

- Attacks that require a compromised, rooted or jailbroken device, a
  compromised operating system, or access to the user's unlocked clipboard.
- Physical access, malicious NFC readers beyond the documented token checks,
  or denial of service from radio jamming.
- Third-party apps, websites, modified builds or app stores.
- Weaknesses in the operating system, browser, Bluetooth stack or pinned
  third-party libraries without a project-specific impact.

## What Ecosys does not claim

- **Ecosys has no formal security certification.** It has not received an
  independent cryptographic audit or a production security certification.
  Passing builds, fuzzing smoke tests and unit tests do not change that.
- Physical-device pairing and cross-platform interoperability validation,
  physical NFC tests, device validation of clipboard sync and some file
  transfer paths are still outstanding. Check `docs/` for the current
  verification status of each area.
- Local approval history, the "known devices" list and clipboard allowlists
  are UI and consent state, not cryptographic proof of trust.
- Managed/Swift string memory cannot be guaranteed to be zeroized.

## Safe harbor and good-faith research

We welcome good-faith security research that follows this policy. Do not test
against devices or accounts you do not own or have explicit permission to use.
Do not access, modify or destroy other people's data, and do not run
denial-of-service or spam campaigns. Keep testing local and stop as soon as
you confirm a vulnerability. We will not pursue legal action against
researchers who follow this policy and report findings promptly and privately.

## Security updates

Fixes are made on `main` and announced through the GitHub repository release
notes or a GitHub Security Advisory when appropriate. Watch the repository or
advisory page for updates.
