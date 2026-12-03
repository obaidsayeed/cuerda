#!/bin/bash
# Builds Cuerda.app into ./build with Apple's Swift tools (Xcode or the Command Line Tools).
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Cuerda.app"
VERSION="2.1"

swift build -c release --product Cuerda
BIN="$(swift build -c release --product Cuerda --show-bin-path)/Cuerda"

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
  <key>CFBundleVersion</key><string>21</string>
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

# Signed with your Apple Development certificate when you have one: macOS
# then keeps Cuerda's permissions, like Accessibility, across rebuilds.
# Otherwise it's signed for this Mac only ("ad hoc"), and macOS asks again
# after each rebuild.
IDENTITY="$( (security find-identity -v -p codesigning 2>/dev/null || true) \
  | awk '/Apple Development/ && !found { found = $2 } END { print found }')"
if [ -n "$IDENTITY" ] && codesign --force --sign "$IDENTITY" "$APP"; then
  echo "SIGNED_WITH=developer"
else
  codesign --force --sign - "$APP" >/dev/null
  echo "SIGNED_WITH=adhoc"
fi

echo "Built $APP"
