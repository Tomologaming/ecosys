#!/usr/bin/env python3
"""Keep the Safe-channel Windows release workflow aligned with the shared Rust Noise core.

Safe intentionally keeps its own release workflow and installer definition. Main-to-Safe promotion
can therefore preserve the Safe workflow when Git reports a conflict. This idempotent patch makes
sure either the Safe-specific or main-style workflow builds/packages ecosys_core.dll and runs the
native smoke test.
"""
from pathlib import Path

workflow = Path(".github/workflows/release-safe.yml")
content = workflow.read_text(encoding="utf-8")


def insert_before(marker: str, sentinel: str, block: str) -> None:
    global content
    if sentinel in content:
        return
    if marker not in content:
        raise SystemExit(f"Cannot update Safe release workflow: marker not found: {marker!r}")
    content = content.replace(marker, block + marker, 1)


rust_steps = """      - name: Set up Rust
        uses: dtolnay/rust-toolchain@stable
        with:
          targets: x86_64-pc-windows-msvc

      - name: Test shared Rust core
        run: cargo test --manifest-path core/Cargo.toml

      - name: Build shared Rust Noise core for Windows
        run: cargo build --manifest-path core/Cargo.toml --release --target x86_64-pc-windows-msvc

      - name: Verify native Rust library
        shell: pwsh
        run: |
          $dll = "core/target/x86_64-pc-windows-msvc/release/ecosys_core.dll"
          if (-not (Test-Path $dll)) { throw "Rust Noise DLL is missing: $dll" }

"""
insert_before(
    "      - name: Set up .NET\n",
    "Build shared Rust Noise core for Windows",
    rust_steps,
)

self_test_step = """      - name: Run Windows Noise ABI and DPAPI self-test
        run: dotnet run --project windows/Ecosys.SelfTest/Ecosys.SelfTest.csproj --configuration Release

"""
insert_before(
    "      - name: Publish self-contained Windows app\n",
    "Run Windows Noise ABI and DPAPI self-test",
    self_test_step,
)

verify_published_step = """      - name: Verify published Rust Noise core
        shell: pwsh
        run: |
          if (-not (Test-Path "dist/publish/ecosys_core.dll")) {
            throw "Rust Noise core DLL is missing from the Safe publish output."
          }

"""
if "Smoke test Windows application startup" in content:
    verify_marker = "      - name: Smoke test Windows application startup\n"
elif "Create Safe application archive" in content:
    verify_marker = "      - name: Create Safe application archive\n"
else:
    raise SystemExit("Cannot update Safe release workflow: publish verification marker not found.")
insert_before(
    verify_marker,
    "Verify published Rust Noise core",
    verify_published_step,
)

workflow.write_text(content, encoding="utf-8")
print("Safe release workflow includes Rust Noise build, native self-test and published DLL verification.")
