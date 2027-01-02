# Contributing to Ecosys

Thanks for your interest in Ecosys! Ecosys is a source-available, serverless
device-to-device project for Windows, Android, iOS/iPadOS and the browser. It
uses a shared Rust security core and has no cloud, account or relay server.

This guide explains how to set up the project, run the checks and contribute
changes. By participating, you agree to follow the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Before you start

- **Security issues do not belong in public issues or pull requests.** Read
  [SECURITY.md](SECURITY.md) and report vulnerabilities privately through
  GitHub Security Advisories.
- Read the [documentation](https://ecosys.devs.surf/) and the project
  [website](https://tomologaming.github.io/ecosys/).
- Keep changes focused. Do not mix unrelated refactors, formatting changes or
  app code with documentation or tooling changes.
- Never commit secrets, private keys, tokens, keystores, provisioning profiles,
  signing certificates, local build output, crash dumps or logs that contain
  clipboard text or message content.

## Development environment

The repository contains these parts:

| Part | Path | Toolchain |
|------|------|-----------|
| Shared Rust security core | `core/` | Rust stable, edition 2021, minimum Rust 1.75 |
| Windows client | `windows/` | .NET 8.0.425, Rust MSVC target, Inno Setup 7 (installers) |
| Android app | `android/` | JDK 17, Android SDK 35, NDK 27.2.12479018, Rust stable, cargo-ndk |
| iOS/iPadOS app | `ios/` | macOS, Xcode 15+, Rust stable with Apple targets |
| macOS app | `macos/` | macOS 14+, Xcode 15+, Swift 5.9+, Rust stable with `aarch64-apple-darwin` and `x86_64-apple-darwin` |
| Website and `/web` app | `website/` | Static HTML/JS; browser tools use Node.js and npm |
| Protocol docs | `protocol/`, `docs/`, `en/`, `de/` | Markdown/MDX |

### Clone

```bash
git clone https://github.com/Tomologaming/ecosys.git
cd ecosys
```

Install Rust with [rustup](https://rustup.rs/). The Rust core pins its
dependencies in `core/Cargo.toml`.

## Build and test per platform

### Shared Rust core

```bash
cargo test --manifest-path core/Cargo.toml --all-targets
```

Fuzz targets live in `core/fuzz/`:

```bash
cargo install cargo-fuzz --locked
cd core/fuzz
cargo fuzz run message_parse
cargo fuzz run frame_decode
cargo fuzz run receipt_ledger
```

Fuzz smoke tests are regression checks, not an independent security audit.

### Windows

Requirements: Windows, .NET SDK 8.0.425, Rust stable with the
`x86_64-pc-windows-msvc` target.

```powershell
cargo test --manifest-path core/Cargo.toml
cargo build --manifest-path core/Cargo.toml --release --target x86_64-pc-windows-msvc
dotnet build windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release
dotnet run --project windows/Ecosys.SelfTest/Ecosys.SelfTest.csproj -c Release
dotnet publish windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release -r win-x64 --self-contained true -o dist/publish
```

The build copies `ecosys_core.dll` beside the app. Verify it exists in the
build and publish output. On Linux the projects can be compiled with
`-p:EnableWindowsTargeting=true`, but the WinForms UI and SelfTest executable
must be checked on Windows.

Installers (Inno Setup 7, generated artwork first):

```powershell
./installer/create-wizard-assets.ps1
& "$env:LOCALAPPDATA\Programs\Inno Setup 7\ISCC.exe" /DOfflineMode /FEcosys-Offline-Setup installer/Ecosys.iss
& "$env:LOCALAPPDATA\Programs\Inno Setup 7\ISCC.exe" installer/Ecosys.iss
```

See [docs/windows-installer.md](docs/windows-installer.md) for the release flow.

### Android

Requirements: JDK 17, Android SDK 35, NDK 27.2.12479018, Rust stable and
`cargo-ndk`.

```bash
rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android
cargo install cargo-ndk --locked
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/27.2.12479018"
cargo test --manifest-path core/Cargo.toml

cd core
cargo ndk -t arm64-v8a -t armeabi-v7a -t x86_64 \
  -o ../android/app/src/main/jniLibs \
  build --release
cd ..

cd android
gradle assembleDebug
gradle testDebugUnitTest
```

The debug APK is written to `android/app/build/outputs/apk/debug/`. CI runs
`gradle assembleDebug` and `gradle testDebugUnitTest`. Native libraries must be
present for all three ABIs (`arm64-v8a`, `armeabi-v7a`, `x86_64`).

### iOS and iPadOS

Requirements: macOS, Xcode 15 or newer, Rust stable with the Apple targets.

```bash
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios

export CARGO_TARGET_DIR="$PWD/target"
cargo build --manifest-path core/Cargo.toml --release --target aarch64-apple-ios
cargo build --manifest-path core/Cargo.toml --release --target aarch64-apple-ios-sim
cargo build --manifest-path core/Cargo.toml --release --target x86_64-apple-ios

mkdir -p ios/NativeCore/lib/iphoneos ios/NativeCore/lib/iphonesimulator
cp target/aarch64-apple-ios/release/libecosys_core.a \
  ios/NativeCore/lib/iphoneos/libecosys_core.a
lipo -create \
  target/aarch64-apple-ios-sim/release/libecosys_core.a \
  target/x86_64-apple-ios/release/libecosys_core.a \
  -output ios/NativeCore/lib/iphonesimulator/libecosys_core.a

xcodebuild test -project ios/Ecosys.xcodeproj -scheme EcosysTests \
  -destination 'platform=iOS Simulator,name=iPhone 16'
```

The CI workflow builds the static libraries, runs the tests on an available
iPhone simulator and packages an unsigned IPA for Sideloadly. Local builds
include the Share Extension and Widgets targets. Physical-device behavior is
not covered by simulator tests.

### macOS app

Requirements: macOS 14 or newer, Xcode 15 or newer (Swift 5.9+) and Rust
stable with the macOS targets.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
macos/scripts/build-app.sh --universal
swift test --package-path macos --disable-sandbox \
  -Xlinker -L"$PWD/macos/NativeCore/lib"
```

The script builds the shared Rust core, the Swift package and
`macos/dist/Ecosys.app` (ad-hoc signed for local test builds). The
`build-macos.yml` workflow builds a universal library, runs the Swift tests and
uploads an `Ecosys-macOS.zip` artifact. See [docs/macos-app.md](docs/macos-app.md).

### Website and `/web` app

The website in `website/` is static and has no build step. It is published from
`./website` by GitHub Pages (`.github/workflows/static.yml`). Keep links relative
so they work under `/ecosys/`.

The `/web` browser app uses local tooling for its bundled Noise module:

```bash
cd website/web/tools
npm install
npm run build
npm test
```

`npm run build` updates `website/web/ecosys-noise.js`. Commit the rebuilt bundle
with any source change in `website/web/tools/src/`. Do not add third-party
scripts, fonts or network uploads to the website.

## Branch and commit conventions

Branches are created from `main`. Observed naming patterns in this repository:

- `feat/<short-name>` or `feature/<short-name>` for new features
- `fix/<short-name>` for bug fixes
- `docs/<short-name>` for documentation
- `freebuff/<id>` for automated agent branches

Use short, lowercase, hyphen-separated names. Keep one topic per branch.

Commit messages follow a conventional style, mostly imperative English
sentences with an optional type prefix. Examples from the repository:

- `Add encrypted browser file sending with Noise XX and SAS on /web`
- `Fix Android build: make LanTransport internal`
- `Redesign the iOS app, Share Extension and Live Activity`
- `docs: ...`, `fix: ...`, `feat: ...` are acceptable when they make the
  intent clearer.

Guidelines:

- Write the subject in the imperative mood, keep it under about 72 characters
  and explain the why in the body when it is not obvious.
- Reference related issues (for example `Fixes #123`).
- Do not commit generated build output, `node_modules`, logs, local
  configuration or secrets.
- Do not push directly to `main` or the release branch `Safe`. Open a pull
  request from your branch.

## Checks before opening a pull request

Run the checks for the parts you changed. At minimum:

- **Rust core:** `cargo test --manifest-path core/Cargo.toml --all-targets`
- **Windows:** Rust DLL build, `dotnet build` of `Ecosys.Windows` and
  `Ecosys.SelfTest`, and the SelfTest run on Windows if possible
- **Android:** `gradle assembleDebug` and `gradle testDebugUnitTest`
- **iOS:** `xcodebuild test` with the `EcosysTests` scheme (or let CI run it)
- **Website/`/web`:** `npm run build` and `npm test` in `website/web/tools`
- **YAML/JSON:** parse workflow and issue-form files after editing them

CI workflows live in `.github/workflows/`:

- `rust-core-tests.yml` — shared Rust core tests
- `build-windows.yml` — Windows build, self-test and publish checks
- `build-android.yml` — Android APK and JVM unit tests
- `build-ios.yml` — iOS static libraries, Swift tests and unsigned IPA
- `build-macos.yml` — universal Rust library, Swift tests and unsigned macOS app bundle
- `fuzz-core.yml` — fuzzing smoke and extended campaigns
- `static.yml` — GitHub Pages deployment

Report in the PR which checks you ran and which you could not run (for example
on a platform you do not own). Do not weaken tests or skip checks to make a PR
pass. A green build is not a security audit.

## Issues

Use the issue templates under `.github/ISSUE_TEMPLATE/`:

- **Bug report** — describe the platform and version, exact steps to reproduce,
  expected and actual behavior, and relevant logs or screenshots. Remove
  secrets, clipboard content and private message text from logs.
- **Feature request** — describe the problem, the proposed behavior, who
  benefits and any platform limits or security impact.

Check existing issues first. For questions and usage help, use the
[documentation](https://ecosys.devs.surf/) or the
[website](https://tomologaming.github.io/ecosys/). Do not open a public issue
for a security vulnerability; use [SECURITY.md](SECURITY.md).

## Pull requests

1. Fork the repository or create a branch from `main` in the repository.
2. Make focused changes and add or update tests where the project already has
   tests for that area.
3. Update documentation when behavior, protocol, build steps or limits change.
4. Run the checks for the affected platforms.
5. Open a pull request against `main` with a clear title and description:
   what changed, why, which issue it closes, how it was tested and any open
   risks or device-validation gaps.
6. Keep the PR open for review and respond to feedback. The maintainer decides
   when a change is merged and promoted to the `Safe` release branch.

There is currently no pull-request template. A short, structured description
in the PR body is enough.

## Security and privacy expectations

- All application data must go through the authenticated Noise XX session in
  the shared Rust core. Do not add plaintext fallbacks, alternative
  cryptography or platform-side protocol reimplementations.
- Keep identity keys and trust pins in the platform-protected stores (Android
  Keystore, iOS Keychain, Windows DPAPI).
- Do not log message text, clipboard text, file contents, keys or hashes.
- File transfers must keep explicit recipient consent, private quarantine and
  SHA-256 verification before publication.
- Physical-device validation, fuzzing and independent cryptographic review are
  still open release gates. Be explicit about what was only compiled or tested
  in simulation.
- Read the security notes in `docs/`: `docs/security-m2-fail-closed.md`,
  `docs/secure-session-engine-m2.md`, `docs/nfc-pairing.md`,
  `docs/clipboard-sync.md`, `docs/web-browser-transfer.md` and
  `docs/ios-share-sheet-file-transfer.md`.

## License

Ecosys is licensed under the [Ecosys Community License 1.0](LICENSE), a
source-available license with conditions. It is not an OSI-approved open-source
license. Individuals and Non-Profit Organizations may use Ecosys free of charge.
Small commercial entities (fewer than 10 employees and annual gross revenue of
at most EUR 1,000,000, together with affiliates) may use it; larger commercial
entities need prior written permission from the maintainer Momo
(tomolo.gaming@outlook.de). Forks and modifications are allowed for permitted
users under the same license, selling the Software or a Derivative Work is not,
and donations are limited to documented cost recovery.

By contributing, you agree that your contributions are licensed under the same
terms. You may not relicense the project or your contributions under different
terms.
