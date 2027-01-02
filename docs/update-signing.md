# Signed Updates and Release Attestations

Ecosys uses one Ed25519 **project release key** for three things:

1. signing the Windows update manifest (`ecosys-update.json`) and the update package (`*.zip`),
2. signing official build attestations (`ecosys-build.json`) that a client embeds at build time,
3. creating detached signatures for other release assets (APK, IPA).

Clients verify every signature locally with the public half of the project key
that is committed in [`security/ecosys-release-public-key.txt`](../security/ecosys-release-public-key.txt)
and embedded in the shared Rust core (`PROJECT_PUBLIC_KEY_HEX` in `core/src/security.rs`).
The private key is never stored in the repository.

## Key material

| Item | Value / location |
|---|---|
| Project public key (64 lowercase hex) | `security/ecosys-release-public-key.txt`, embedded in `core` |
| Private key (32-byte seed, 64 hex) | GitHub Actions secret `ECOSYS_RELEASE_SIGNING_KEY` only |
| Signing tool | `core/src/bin/ecosys-release.rs` (`cargo run --manifest-path core/Cargo.toml --bin ecosys-release -- ...`) |
| Signing algorithm | Ed25519 (RFC 8032, `ed25519-dalek` strict verification) |

Rules for the private key:

- Never commit it, paste it into an issue or PR, or write it into the repository.
- Store it only as the repository secret `ECOSYS_RELEASE_SIGNING_KEY`
  (Settings → Secrets and variables → Actions).
- Whenever a new public key is committed, also update `PROJECT_PUBLIC_KEY_HEX`
  in `core/src/security.rs` and rebuild the clients. The release workflow checks
  that the secret belongs to the committed public key before it signs anything.
- Keep an offline backup of the private key outside the repository. Losing it
  means a new key pair and new client builds (the old builds only trust the old key).

### Generate a key pair

```bash
cargo run --manifest-path core/Cargo.toml --bin ecosys-release -- keygen \
  --public-out security/ecosys-release-public-key.txt \
  --private-out /secure/offline/ecosys-release-key.private
```

Copy the contents of the private-key file into the `ECOSYS_RELEASE_SIGNING_KEY`
secret, then delete the local file. `keygen` without `--private-out` prints the
private key to stderr; use that only on a machine you control.

### Rotate the key

1. Generate a new key pair and commit the new public key plus the updated
   `PROJECT_PUBLIC_KEY_HEX`.
2. Ship a client release signed with the **old** key (because existing clients
   only trust the old public key).
3. Only then switch the secret and sign future manifests with the new key; all
   clients from step 2 trust the new key.

A client that has not received a build with the new public key cannot verify
updates signed by the new key. There is no multi-key fallback in the current
implementation.

## Signed release artifacts

The signing tool has these commands:

| Command | Purpose |
|---|---|
| `sign --in FILE --out FILE.sig` | Detached signature over the exact file bytes |
| `verify --in FILE --sig FILE.sig --public-key security/ecosys-release-public-key.txt` | Local check |
| `manifest --version V --asset-name NAME --asset-sha256 HEX --asset-size N [--asset-url URL] --out ecosys-update.json` | Writes the manifest and `ecosys-update.json.sig` |
| `build-attestation --platform P --version V [--artifact-sha256 HEX] --out ecosys-build.json` | Writes a signed official build attestation |
| `file-manifest --device-private-hex HEX --file FILE --out FILE.ecosys-manifest.json` | Offline file companion manifest (device key, see `docs/client-integrity.md`) |
| `verify-file-manifest --manifest FILE --file FILE [--public-key-hex HEX]` | Offline verification |

A detached signature file contains 128 lowercase hex characters. Leading/trailing
whitespace and an optional `ed25519:` prefix are ignored by the verifier; any
change to the signed bytes invalidates the signature.

### Update manifest (`ecosys-update.json`)

```json
{
  "format": "ecosys-update/1",
  "version": "1.2.0",
  "platform": "windows",
  "channel": "stable",
  "publishedAt": "",
  "assets": [
    {
      "name": "Ecosys-Windows-v1.2.0.zip",
      "sha256": "<64 lowercase hex>",
      "size": 12345678,
      "url": "https://github.com/Tomologaming/ecosys/releases/download/v1.2.0/Ecosys-Windows-v1.2.0.zip",
      "signatureUrl": "https://github.com/Tomologaming/ecosys/releases/download/v1.2.0/Ecosys-Windows-v1.2.0.zip.sig"
    }
  ]
}
```

The detached signature covers the **exact bytes** of `ecosys-update.json`
(`ecosys-update.json.sig`). Version numbers use the plain form without the `v`
prefix (matching the Windows assembly version). `publishedAt` may be empty.
`url` and `signatureUrl` are optional; when omitted, the Windows updater looks
up the assets in the GitHub release by file name and appends `.sig` for the
package signature.

### Update package

Every update package asset is the Windows ZIP produced by the release workflow
(`Ecosys-Windows-<version>.zip`). It has:

- a detached `<name>.sig` signed with the project key,
- an entry in the signed manifest with its SHA-256 and size.

The Windows updater verifies the manifest signature, then the package signature,
then the SHA-256/size **before** it extracts or starts the helper process. A
package without a valid signature or with a mismatching digest is never installed.

### Official build attestation (`ecosys-build.json`)

```json
{
  "format": "ecosys-build/1",
  "platform": "windows",
  "version": "1.2.0",
  "artifactSha256": "",
  "signature": "<128 lowercase hex>"
}
```

The signature covers the UTF-8 bytes of:

```text
ecosys/build-attestation/1
<platform>
<version>
<artifactSha256>
```

`platform` is `windows`, `ios`, `android` or `web`; `version` is the plain version
without `v`; `artifactSha256` is either empty or the SHA-256 of the release
artifact. A client that has no `ecosys-build.json`, or whose file is forged or
malformed, treats itself as **unofficial** and announces `official: false`.

## Windows auto-update

- On startup (unless disabled) the Windows client requests
  `https://api.github.com/repos/Tomologaming/ecosys/releases/latest`, finds
  `ecosys-update.json` and `ecosys-update.json.sig`, verifies both the manifest
  and the newer package, and starts the install helper only if the version is
  newer than the running assembly version.
- Installation extracts into `%LOCALAPPDATA%\Ecosys\Updates\<version>\staging`
  and starts `Ecosys.Windows.exe --apply-update <staging> <appDir> <parentPid>`.
  The helper waits for the old process to exit, copies the verified files over
  the app directory and restarts the app.
- The setting **Automatische Updates** in the settings page turns the startup
  channel off; nothing is downloaded or installed while it is off. Manual checks
  are still user-initiated and go through the same signature checks.
- The GitHub API has an unauthenticated rate limit (60 requests per hour per IP).
  A failed check is logged and does not interrupt the app.
- The Windows online/offline **installer** (Inno Setup) is separate from the
  in-app updater. Its downloads are covered by the same release signing assets;
  the in-app updater installs the ZIP package.

## Offline updates (file/USB)

In Settings → build protection/updates, **Update aus Datei installieren…** accepts
either `ecosys-update.json` or the ZIP from a local folder (for example USB):

- `ecosys-update.json` plus `ecosys-update.json.sig`, the package named in the
  manifest plus `<package>.sig` in the same folder, or
- the package ZIP plus `<package>.sig` and an `ecosys-update.json`/`.sig` in the
  same folder.

All files are verified locally with the same project key, SHA-256 and version
checks. No network connection is needed. A missing or invalid signature aborts
the installation. Deleting or replacing a `*.sig` file invalidates the update.

## Release workflow

`.github/workflows/sign-release.yml` signs an existing GitHub release:

1. It downloads the release assets.
2. It verifies that the secret `ECOSYS_RELEASE_SIGNING_KEY` matches the
   committed public key (and fails if the secret is missing or different).
3. It writes `<asset>.sig` for every Windows/Android/iOS release asset (skipping
   `.sha256`, `.sig` and manifest files).
4. It builds `ecosys-update.json` and `ecosys-update.json.sig` from the Windows
   ZIP and uploads all new assets to the release.

`.github/workflows/release-safe.yml` additionally generates and embeds the
official build attestations for Windows (`windows/Ecosys.Windows/Assets/ecosys-build.json`),
iOS (`ios/Ecosys/ecosys-build.json`) and Android
(`android/app/src/main/assets/ecosys-build.json`) before compiling, using the
same secret and the plain release version. If `ECOSYS_RELEASE_SIGNING_KEY` is
missing, the release build fails before publishing unsigned "official" builds.
The static website under `website/` is published separately from `main` and is
not built by `release-safe.yml`; a web attestation is only present if a
`website/web/ecosys-build.json` is generated and deployed with the site.

## Limits

- **No runtime attestation.** Signatures prove who produced a build or update
  file and that the bits were not changed afterwards. A modified or forked client
  can still claim anything about itself. Live detection only checks the signed
  `ecosys-build.json` that a peer presents; an attacker who extracts the key from
  an official client can present a copied attestation. Enable
  **Nur offizielle Clients zulassen** and compare the displayed build version.
- **First connection trust.** Peer signing keys are pinned on first announce
  (TOFU) after the Noise pairing. A changed key is warned about, not silently
  replaced. The Noise static-key pin and SAS confirmation remain the identity
  anchor.
- **Project key compromise.** Anyone with the private key can sign updates and
  attestations for all clients until a new key ships in a client build. Keep the
  key offline/backed up and in the CI secret only.
- **GitHub availability.** Auto-update depends on the GitHub Releases API and
  download URLs. Offline updates via file/USB are the fallback.
- **Platform coverage.** The full auto-updater and offline update import exist in
  the Windows client. iOS and Android bundles carry an attestation and exchange
  official/unofficial state, but update installation itself is handled by the OS
  (Sideloadly/App Store/APK install); the web client has no updater.
- **Tests.** Rust core tests (82, including Ed25519 signing/verification and
  manifest round trips) pass with `cargo test --all-targets`; the Windows
  projects build with `-p:EnableWindowsTargeting=true`; the web crypto tooling
  and its Node tests pass. Real Windows 11 update installation, physical iOS and
  Android devices and a real browser↔device run were not available in the
  development environment.
