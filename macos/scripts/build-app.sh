#!/usr/bin/env bash
# Build the Ecosys macOS app bundle.
#
# Usage: macos/scripts/build-app.sh [--universal] [--debug]
#
#   1. Builds the shared Rust core (core/) for the host architecture (or as a
#      universal arm64+x86_64 static library with --universal).
#   2. Builds the Swift package and links libecosys_core.a.
#   3. Assembles dist/Ecosys.app with Info.plist and AppIcon.icns.
#
# Requirements: macOS 14+, Xcode command line tools (Swift 5.9+), Rust stable
# with the matching Apple targets (rustup target add x86_64-apple-darwin
# aarch64-apple-darwin). No network access is needed at runtime.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MACOS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$MACOS_DIR/.." && pwd)"
APP_NAME="Ecosys"
CONFIGURATION="release"
UNIVERSAL=0

for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=1 ;;
    --debug) CONFIGURATION="debug" ;;
    -h|--help)
      sed -n '2,14p' "$0"
      exit 0
      ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "The Ecosys macOS app can only be built on macOS." >&2
  exit 1
fi

export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$REPO_ROOT/target}"
RUST_LIB_DIR="$MACOS_DIR/NativeCore/lib"
mkdir -p "$RUST_LIB_DIR"

build_rust_arch() {
  local target="$1"
  echo "==> Building shared Rust core for $target"
  cargo build --manifest-path "$REPO_ROOT/core/Cargo.toml" --release --target "$target"
}

if [[ "$UNIVERSAL" -eq 1 ]]; then
  build_rust_arch aarch64-apple-darwin
  build_rust_arch x86_64-apple-darwin
  lipo -create \
    "$CARGO_TARGET_DIR/aarch64-apple-darwin/release/libecosys_core.a" \
    "$CARGO_TARGET_DIR/x86_64-apple-darwin/release/libecosys_core.a" \
    -output "$RUST_LIB_DIR/libecosys_core.a"
else
  HOST_ARCH="$(uname -m)"
  if [[ "$HOST_ARCH" == "arm64" ]]; then
    HOST_TARGET="aarch64-apple-darwin"
  else
    HOST_TARGET="x86_64-apple-darwin"
  fi
  build_rust_arch "$HOST_TARGET"
  cp "$CARGO_TARGET_DIR/$HOST_TARGET/release/libecosys_core.a" \
    "$RUST_LIB_DIR/libecosys_core.a"
fi
lipo -info "$RUST_LIB_DIR/libecosys_core.a"

echo "==> Building Swift package ($CONFIGURATION)"
swift build \
  --package-path "$MACOS_DIR" \
  -c "$CONFIGURATION" \
  --disable-sandbox \
  -Xlinker -L"$RUST_LIB_DIR"

BIN_DIR="$(swift build --package-path "$MACOS_DIR" -c "$CONFIGURATION" --show-bin-path)"
BINARY="$BIN_DIR/$APP_NAME"
if [[ ! -x "$BINARY" ]]; then
  echo "Swift build did not produce $BINARY" >&2
  exit 1
fi

echo "==> Assembling app bundle"
APP_BUNDLE="$MACOS_DIR/dist/$APP_NAME.app"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BINARY" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$MACOS_DIR/Support/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

# Build AppIcon.icns from the shared 1024 px app icon when iconutil is present.
ICON_SRC="$REPO_ROOT/icon/ecosys-appicon-1024.png"
if [[ -s "$ICON_SRC" ]] && command -v iconutil >/dev/null 2>&1; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$ICON_SRC" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
  rm -rf "$(dirname "$ICONSET")"
fi

if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$APP_BUNDLE/Contents/Info.plist"
fi

# Ad-hoc signature for local test builds. Not a Developer ID signature and not
# notarized.
if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || \
    echo "Warning: ad-hoc codesign failed; the app can still be built but Gatekeeper may warn." >&2
fi

echo "==> App bundle ready: $APP_BUNDLE"
echo "    Open with: open \"$APP_BUNDLE\""
