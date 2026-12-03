#!/usr/bin/env python3
"""Ensure the Safe-channel Windows release builds and ships the Rust Noise core.

The Safe branch has a release workflow that intentionally differs from main. During promotion,
Git may keep the Safe-specific workflow to resolve a merge conflict. This idempotent patch makes
sure that retained workflow still builds/packages ecosys_core.dll and runs the native smoke test.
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
insert_before(
    "      - name: Smoke test Windows application startup\n",
    "Verify published Rust Noise core",
    verify_published_step,
)

workflow.write_text(content, encoding="utf-8")
print("Safe release workflow includes Rust Noise build, native self-test and published DLL verification.")
