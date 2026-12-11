#!/bin/bash
# Packages the unsigned build from "make iphoneos" into Signer.ipa and a rootless .deb.
# Usage: scripts/package.sh <version>
set -euo pipefail
VERSION="${1:?version required}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

SRC_APP="_build/Payload/Feather.app"
[ -d "$SRC_APP" ] || { echo "missing $SRC_APP (run make iphoneos first)"; exit 1; }
ENT="Feather/Supporting Files/Feather.entitlements"
DEB_ENT="packaging/Signer-deb.entitlements"

OUT="$ROOT/packages"
STAGE="$ROOT/_stage"
rm -rf "$STAGE" "$OUT"
mkdir -p "$OUT" "$STAGE"

# ---------- IPA ----------
mkdir -p "$STAGE/ipa/Payload"
ditto "$SRC_APP" "$STAGE/ipa/Payload/Signer.app"
codesign --force --sign - --timestamp=none "$STAGE/ipa/Payload/Signer.app"
(cd "$STAGE/ipa" && zip -qry9 "$OUT/Signer.ipa" Payload)

# ---------- rootless deb ----------
DEB="$STAGE/deb"
mkdir -p "$DEB/DEBIAN" "$DEB/var/jb/Applications" "$DEB/var/jb/usr/share/signer"
ditto "$STAGE/ipa/Payload/Signer.app" "$DEB/var/jb/Applications/Signer.app"
cp "$DEB_ENT" "$DEB/var/jb/usr/share/signer/Signer.entitlements"
# Ad-hoc sign with the entitlements so it is usable even where ldid is missing on device.
codesign --force --sign - --timestamp=none --entitlements "$DEB_ENT" "$DEB/var/jb/Applications/Signer.app"
SIZE=$(du -sk "$DEB/var" | cut -f1)
sed -e "s/@VERSION@/$VERSION/" -e "s/@SIZE@/$SIZE/" packaging/debian/control > "$DEB/DEBIAN/control"
for s in postinst prerm; do
  cp "packaging/debian/$s" "$DEB/DEBIAN/$s"
  chmod 0755 "$DEB/DEBIAN/$s"
done
find "$DEB" -name .DS_Store -delete
dpkg-deb -Zxz --root-owner-group -b "$DEB" "$OUT/com.geegeekoby.signer_${VERSION}_iphoneos-arm64.deb"

ls -la "$OUT"
