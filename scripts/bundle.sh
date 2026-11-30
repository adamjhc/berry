#!/bin/bash
# Builds berry.app (universal), signs it, and zips it.
#
#   scripts/bundle.sh                 # ad-hoc signed build in build/
#   SIGN_IDENTITY="Developer ID Application: …" scripts/bundle.sh
#   NOTARY_PROFILE=<keychain profile> scripts/bundle.sh   # also notarise + staple
#   ARCHS="arm64" scripts/bundle.sh   # faster single-arch build
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.1.0}"
BUILD="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
ARCHS="${ARCHS:-arm64 x86_64}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
OUT="$ROOT/build"
APP="$OUT/berry.app"

arch_flags=()
for a in $ARCHS; do arch_flags+=(--arch "$a"); done

echo "▸ Building berry $VERSION ($BUILD) for: $ARCHS"
swift build -c release "${arch_flags[@]}" --product Berry
swift build -c release "${arch_flags[@]}" --product berryctl
BIN_DIR="$(swift build -c release "${arch_flags[@]}" --show-bin-path)"

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/Berry" "$APP/Contents/MacOS/Berry"
cp "$BIN_DIR/berryctl" "$APP/Contents/MacOS/berryctl"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"

echo "▸ Rendering icon"
ICONSET="$OUT/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
"$APP/Contents/MacOS/Berry" --render-icon "$OUT/icon-1024.png"
for size in 16 32 128 256 512; do
  sips -z $size $size "$OUT/icon-1024.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  double=$((size * 2))
  sips -z $double $double "$OUT/icon-1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "▸ Signing with: $SIGN_IDENTITY"
sign_flags=(--force --timestamp=none --sign "$SIGN_IDENTITY")
if [ "$SIGN_IDENTITY" != "-" ]; then sign_flags=(--force --timestamp --options runtime --sign "$SIGN_IDENTITY"); fi
codesign "${sign_flags[@]}" "$APP/Contents/MacOS/berryctl"
codesign "${sign_flags[@]}" "$APP"
codesign --verify --strict "$APP"

ZIP="$OUT/berry-$VERSION-macos.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "▸ Notarising"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
fi

echo "✓ $APP"
echo "✓ $ZIP"
