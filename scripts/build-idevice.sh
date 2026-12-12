#!/usr/bin/env bash
# Builds jkcoxson/idevice (MIT) from source for aarch64-apple-ios and wraps it as
# IDeviceKitten/IDevice.xcframework, which the vendored IDeviceKit Swift package links.
# Needs macOS with Xcode and rustup. Usage: scripts/build-idevice.sh [--with-catalyst]
set -euo pipefail

IDEVICE_REPO="https://github.com/jkcoxson/idevice"
# Pinned: includes device-initiated pairing (pairable host, iOS 27) and the RUSTSEC-2026-0620 fix.
IDEVICE_REV="${IDEVICE_REV:-49e95846aede47a819177fcd51fcfbf92f1087a1}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/.idevice-src"
OUT="$ROOT/IDeviceKitten/IDevice.xcframework"
STAMP="$OUT/.rev"

if [[ -f "$STAMP" && "$(cat "$STAMP")" == "$IDEVICE_REV" ]]; then
  echo "IDevice.xcframework already built at $IDEVICE_REV"
  exit 0
fi

if [[ ! -d "$SRC/.git" ]]; then
  git clone --filter=blob:none "$IDEVICE_REPO" "$SRC"
fi
git -C "$SRC" fetch --depth 1 origin "$IDEVICE_REV" 2>/dev/null || git -C "$SRC" fetch origin
git -C "$SRC" checkout -q --force "$IDEVICE_REV"

rustup target add aarch64-apple-ios
FEATURES="full,ring"

cd "$SRC/ffi"
export IPHONEOS_DEPLOYMENT_TARGET=16.0
BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk iphoneos --show-sdk-path)" \
  cargo build --release --locked --target aarch64-apple-ios --no-default-features --features "$FEATURES"

HDRS="$SRC/build-headers"
rm -rf "$HDRS"
mkdir -p "$HDRS"
cp "$SRC/ffi/idevice.h" "$HDRS/idevice.h"
cat > "$HDRS/module.modulemap" <<'EOF'
module IDevice {
    header "idevice.h"
    export *
}
EOF

ARGS=(-library "$SRC/target/aarch64-apple-ios/release/libidevice_ffi.a" -headers "$HDRS")

if [[ "${1:-}" == "--with-catalyst" ]]; then
  rustup target add aarch64-apple-ios-macabi x86_64-apple-ios-macabi
  for T in aarch64-apple-ios-macabi x86_64-apple-ios-macabi; do
    BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk macosx --show-sdk-path)" \
      cargo build --release --locked --target "$T" --no-default-features --features "$FEATURES"
  done
  mkdir -p "$SRC/libs"
  lipo -create -output "$SRC/libs/idevice-maccatalyst.a" \
    "$SRC/target/aarch64-apple-ios-macabi/release/libidevice_ffi.a" \
    "$SRC/target/x86_64-apple-ios-macabi/release/libidevice_ffi.a"
  ARGS+=(-library "$SRC/libs/idevice-maccatalyst.a" -headers "$HDRS")
fi

rm -rf "$OUT"
xcodebuild -create-xcframework "${ARGS[@]}" -output "$OUT"
echo "$IDEVICE_REV" > "$STAMP"
echo "Built $OUT"
