#!/usr/bin/env bash
# Install the Ecosys command-line client on macOS or Linux.
#
# Usage:
#   scripts/install-ecosys-cli.sh [--prefix <dir>] [--binary <path>]
#
# Without --binary the script builds cli/ from source with Cargo (Rust stable
# required). With --binary it installs an existing release binary, for example
# the artifact from the "Build Ecosys CLI" GitHub Actions workflow.
set -euo pipefail

prefix="${HOME}/.local/bin"
binary=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --prefix)
      [ "$#" -ge 2 ] || { echo "error: --prefix needs a directory" >&2; exit 2; }
      prefix="$2"
      shift 2
      ;;
    --binary)
      [ "$#" -ge 2 ] || { echo "error: --binary needs a path" >&2; exit 2; }
      binary="$2"
      shift 2
      ;;
    -h|--help)
      sed -n '2,10p' "$0"
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      exit 2
      ;;
  esac
done

repo_root="$(cd "$(dirname "$0")/.." && pwd)"

if [ -z "${binary}" ]; then
  if ! command -v cargo >/dev/null 2>&1; then
    echo "error: cargo is not installed. Install Rust stable from https://rustup.rs or pass --binary." >&2
    exit 1
  fi
  echo "Building ecosys CLI from source ..."
  cargo build --release --manifest-path "${repo_root}/cli/Cargo.toml"
  binary="${repo_root}/cli/target/release/ecosys"
fi

if [ ! -f "${binary}" ]; then
  echo "error: binary not found: ${binary}" >&2
  exit 1
fi

mkdir -p "${prefix}"
install -m 0755 "${binary}" "${prefix}/ecosys"
echo "Installed ${prefix}/ecosys"

case ":${PATH}:" in
  *":${prefix}:"*) ;;
  *)
    echo "Note: ${prefix} is not in PATH. Add it with:"
    echo "  export PATH=\"${prefix}:\$PATH\""
    ;;
esac
