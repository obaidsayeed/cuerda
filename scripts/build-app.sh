#!/bin/bash
# Builds Cuerda.app into ./build with Apple's Swift tools (Xcode or the Command Line Tools).
#   bash scripts/build-app.sh               for this Mac
#   bash scripts/build-app.sh --universal   for Apple silicon and Intel Macs
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Cuerda.app"
VERSION="2.2"

ARCH_FLAGS=""
if [ "${1:-}" = "--universal" ]; then
  ARCH_FLAGS="--arch arm64 --arch x86_64"
fi

swift build -c release --product Cuerda $ARCH_FLAGS
BIN="$(swift build -c release --product Cuerda $ARCH_FLAGS --show-bin-path)/Cuerda"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Cuerda"

# The icon, in every size macOS asks for, from one 1024-pixel picture.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/Cuerda.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" scripts/cuerda-icon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" scripts/cuerda-icon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Cuerda.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Cuerda</string>
  <key>CFBundleDisplayName</key><string>Cuerda</string>
  <key>CFBundleIdentifier</key><string>app.cuerda.Cuerda</string>
  <key>CFBundleExecutable</key><string>Cuerda</string>
  <key>CFBundleIconFile</key><string>Cuerda</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>22</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key>
  <string>Cuerda hangs your new screenshots on the rope, and shows pictures of the files you hang on it.</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>Cuerda shows pictures of the files you hang on its rope.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>Cuerda shows pictures of the files you hang on its rope.</string>
</dict>
</plist>
PLIST

# Signing. macOS keeps Cuerda's permissions, like Accessibility, across rebuilds
# and updates only when each build is signed with the same certificate. Cuerda
# is signed with the first of these:
#   1. CUERDA_SIGN_IDENTITY, when it's set ("-" means ad hoc). If signing with
#      it fails, the build fails.
#   2. A certificate named "Cuerda" in your keychain. Make one with
#      scripts/make-signing-certificate.sh.
#   3. Your Apple Development certificate.
# Otherwise it's signed for this Mac only ("ad hoc"), and macOS asks for the
# permissions again after each rebuild.
if [ -n "${CUERDA_SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$CUERDA_SIGN_IDENTITY" "$APP"
  if [ "$CUERDA_SIGN_IDENTITY" = "-" ]; then echo "SIGNED_WITH=adhoc"; else echo "SIGNED_WITH=$CUERDA_SIGN_IDENTITY"; fi
else
  # Without -v: Apple doesn't count a self-signed certificate as valid, but it signs.
  CUERDA_CERT="$( (security find-identity -p codesigning 2>/dev/null || true) \
    | awk '$3 == "\"Cuerda\"" && !found { found = $2 } END { print found }')"
  DEVELOPMENT_CERT="$( (security find-identity -v -p codesigning 2>/dev/null || true) \
    | awk '/Apple Development/ && !found { found = $2 } END { print found }')"
  if [ -n "$CUERDA_CERT" ] && codesign --force --sign "$CUERDA_CERT" "$APP"; then
    echo "SIGNED_WITH=Cuerda"
  elif [ -n "$DEVELOPMENT_CERT" ] && codesign --force --sign "$DEVELOPMENT_CERT" "$APP"; then
    echo "SIGNED_WITH=developer"
  else
    codesign --force --sign - "$APP" >/dev/null
    echo "SIGNED_WITH=adhoc"
  fi
fi

echo "Built $APP"
