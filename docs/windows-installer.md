# Windows Installer and Safe Release

Ecosys has a development branch (`main`) and a release branch (`Safe`). The Safe release remains
a deliberate promotion rather than an automatic release from every development commit.

## Promotion and release flow

1. Run **Promote Main to Safe** and enter `PROMOTE`.
2. The workflow merges `main` into `Safe`, keeps the Safe-specific Inno Setup script and release
   workflow when those files conflict, and refreshes this installation documentation from `main`.
3. The promotion workflow runs `.github/scripts/ensure-safe-release-noise.py` against the retained
   Safe release workflow. This makes the Safe release build/test the shared Rust core, ship
   `ecosys_core.dll`, and run the native Noise/.NET/DPAPI smoke test before packaging.
4. Pushing the promoted branch to `Safe` triggers the Safe-specific Windows release workflow.
   It publishes the ZIP payload, SHA-256 checksum, online installer and offline installer.

The main branch also contains a manually dispatchable **Safe Windows Release** workflow. It uses
the same Rust build, native-DLL verification and .NET/DPAPI smoke-test gates as a manual fallback
or rerun.

## Release contents and integrity

- **Ecosys-Setup.exe** — small online installer. It downloads the newest published build from the
  GitHub Safe release channel.
- **Ecosys-Offline-Setup.exe** — self-contained installer containing the exact Safe build used to
  create that release.
- **Ecosys-windows-safe.zip** — published application payload.
- **Ecosys-windows-safe.zip.sha256** — checksum for the application archive.

The online installer downloads the checksum first, validates its format and verifies the payload
before extraction. The offline installer contains the exact payload from that release.

Both installers are built with Inno Setup 7. The release workflow locates `ISCC.exe` and refuses
to continue unless it reports version 7. The Windows runner image only ships Inno Setup 6, which
rejects `SetupArchitecture`, so the workflow installs the pinned official 7.1.1 build (checked
against its SHA-256) when no version 7 compiler is present. The installer runs with the documented
default location first and then with `/CURRENTUSER` and `/ALLUSERS`, writes its own log, and the
workflow waits up to two minutes for any version 7 compiler to appear in the usual install roots.
If the pinned download fails, the workflow falls back to `winget install JRSoftware.InnoSetup` and
still refuses any compiler that is not version 7. When no compiler is found, the step writes the
installer exit codes, the end of the installer log and the compilers it did find into GitHub error
annotations and the job summary, so the cause is readable without administrator rights.

The online installer extracts the ZIP with `ExtractArchive` at runtime, which needs
`ArchiveExtraction=full` in `[Setup]`. Because Inno Setup cannot track files written by Pascal code,
`[UninstallDelete]` removes the whole `{app}` directory, so uninstalling leaves nothing behind.

The installer installs per user into `%LOCALAPPDATA%\\Programs\\Ecosys` and does not require
administrator rights. SmartScreen cannot be disabled by the application; public distribution
should use a trusted code-signing identity.

## Wizard flow and visual design

Both installer variants use Inno Setup 7's dark modern style with branded page backgrounds
generated from the existing Ecosys logo:

1. Welcome page with logo, tagline and device artwork.
2. Installation options page with folder selection, a desktop-shortcut toggle and a note about
   local, account-free installation. The tasks and ready pages are skipped; the Next button reads
   "Install".
3. Preparing and installation page with progress.
4. Finish page with the launch option.

`installer/create-wizard-assets.ps1` renders four 1788x1296 PNG backgrounds (150 % of the
1192x864 design surface so high-DPI screens stay sharp) plus a transparent 110x110 header mark.
`installer/assets/` is generated output and is ignored by Git. The backgrounds are embedded with
`dontcopy` and switched per page with `WizardSetBackImage`, so they are never installed into the
application directory. The custom controls use `ScaleX`/`ScaleY` and remain keyboard reachable
through Tab order and `FocusControl`.

The online payload download starts when the user leaves the options page. It keeps the existing
integrity checks: download and parse the SHA-256 file, validate that it has 64 hex digits, pass
that hash to the archive download, extract the archive with `ExtractArchive`, and verify that
`Ecosys.Windows.exe` exists. The offline installer keeps the `build/windows-publish` payload.

Silent installs do not run `NextButtonClick`, so the online installer requires the interactive
wizard. The offline installer supports `/VERYSILENT`.

## Verification status of the Liquid Glass redesign

- The Windows app and the self-test project compile on Linux with .NET SDK 8.0.425 and
  `EnableWindowsTargeting=true` (0 warnings, 0 errors).
- The WinForms UI and custom controls could not be started in this Linux environment. Visual
  layout, DPI scaling, keyboard navigation, pairing, message transfer and the new dialogs still
  need a manual Windows check.
- `installer/create-wizard-assets.ps1` and `installer/Ecosys.iss` could not be compiled or run
  in this environment. The artwork generator ran through an equivalent Python preview to inspect
  the layout, but the PowerShell script and both installer variants still need a Windows build,
  then an install, upgrade and uninstall check.

## Local build

Build the Windows Rust shared library before the .NET app. MSBuild copies `ecosys_core.dll` into
the application and publish output; the self-test project copies it beside its test executable.

~~~powershell
cargo test --manifest-path core/Cargo.toml
cargo build --manifest-path core/Cargo.toml --release --target x86_64-pc-windows-msvc
dotnet build windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release
dotnet run --project windows/Ecosys.SelfTest/Ecosys.SelfTest.csproj -c Release
dotnet publish windows/Ecosys.Windows/Ecosys.Windows.csproj -c Release -r win-x64 --self-contained true -o dist/publish
if (-not (Test-Path "dist/publish/ecosys_core.dll")) { throw "ecosys_core.dll is missing from publish output." }
~~~

Generate the branded wizard backgrounds from the repository's Ecosys logo with the existing
Windows PowerShell or PowerShell 7 installation, then build the installers with Inno Setup 7:

~~~powershell
./installer/create-wizard-assets.ps1
& "$env:LOCALAPPDATA\Programs\Inno Setup 7\ISCC.exe" /DOfflineMode /FEcosys-Offline-Setup installer/Ecosys.iss
& "$env:LOCALAPPDATA\Programs\Inno Setup 7\ISCC.exe" installer/Ecosys.iss
~~~

Output lands in `installer/Output`. The release workflow generates the same artwork before compiling both installer variants.

## Verified install cycle

The offline installer was installed, started and uninstalled on Windows 11:

1. `Ecosys-Offline-Setup.exe /VERYSILENT /SUPPRESSMSGBOXES /NORESTART` installs to
   `%LOCALAPPDATA%\\Programs\\Ecosys` and creates the start-menu entry.
2. `Ecosys.Windows.exe` starts, initializes or loads the DPAPI-protected Noise identity and
   advertises the BLE service. On an RFCOMM or BLE GATT connection, the Windows client now runs Noise XX, shows the SAS approval dialog for first-time peers and requires encrypted mutual confirmation. This does not enable app-data transfer.
3. `unins000.exe /VERYSILENT` removes the shortcuts, the uninstall registry key and — through
   `[UninstallDelete]` — the complete application directory.

The Windows native Noise binding, identity storage and ABI smoke test passed the PR #99 Windows
CI workflow on 3 December 2026. Authenticated app-frame routing, physical-device interoperability, fuzzing and independent cryptographic review remain release gates. The live Windows RFCOMM/GATT Noise handshake and SAS UI are implemented in PR #101 but still require physical-device validation. Text, clipboard and file transfer remain disabled until both endpoints use the authenticated
Rust session/frame API end to end.
