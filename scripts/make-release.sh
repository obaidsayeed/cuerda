#!/bin/bash
# Makes the download for a GitHub release: build/Cuerda-<version>.zip.
# The app in it runs on Apple silicon and Intel Macs, and it's signed with the
# "Cuerda" certificate (see make-signing-certificate.sh). Apple doesn't check
# (notarize) it, so macOS asks people to allow it the first time they open it.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ -n "$(git status --porcelain)" ]; then
  echo "Commit your changes first: a release is built from a clean tree." >&2
  exit 1
fi

# No fallback: without the Cuerda certificate, the build fails.
CUERDA_SIGN_IDENTITY="Cuerda" bash scripts/build-app.sh --universal

APP="build/Cuerda.app"
VERSION="$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"

ARCHS="$(lipo -archs "$APP/Contents/MacOS/Cuerda")"
for arch in arm64 x86_64; do
  case " $ARCHS " in
    *" $arch "*) ;;
    *) echo "The app has no $arch code. It has: $ARCHS" >&2; exit 1 ;;
  esac
done

codesign --verify --strict "$APP"
REQUIREMENT="$(codesign -d -r- "$APP" 2>&1 | grep 'designated =>')"
case "$REQUIREMENT" in
  *"certificate leaf"*) ;;
  *) echo "The signature isn't tied to the Cuerda certificate: $REQUIREMENT" >&2; exit 1 ;;
esac

ZIP="build/Cuerda-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Made $ZIP ($ARCHS)"
shasum -a 256 "$ZIP"
