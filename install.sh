#!/bin/bash
# Builds Cuerda from the source in this folder, puts it in the Applications
# folder in your home folder, and opens it. The first build takes a minute or two.
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

step() { printf "\n\033[1m%s\033[0m\n" "$*"; }
fail() { printf "\n%s\n\n" "$*"; exit 1; }

step "Installing Cuerda"

# Apple's build tools: Xcode, or the free Command Line Tools.
if ! xcrun --find swift >/dev/null 2>&1; then
  xcode-select --install >/dev/null 2>&1 || true
  fail "Cuerda needs Apple's build tools. Install the Command Line Tools from the window that opened (or install Xcode), then run this script again."
fi

step "Building (the first build takes a minute or two)"
if ! bash "$HERE/scripts/build-app.sh" >"$HERE/build.log" 2>&1; then
  tail -n 20 "$HERE/build.log"
  fail "The build failed. The whole log is in $HERE/build.log."
fi

# Quit a running copy first, so the new one can take its place.
# Cuerda quits as it does from its menu: hidden windows go back on the screen,
# and the new copy puts their cards back on the rope.
if pgrep -x Cuerda >/dev/null 2>&1; then
  step "Quitting the running Cuerda"
  pkill -x Cuerda || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -x Cuerda >/dev/null 2>&1 || break
    sleep 1
  done
fi

step "Putting Cuerda in ~/Applications"
mkdir -p "$HOME/Applications"
rm -rf "$HOME/Applications/Cuerda.app"
cp -R "$HERE/build/Cuerda.app" "$HOME/Applications/Cuerda.app"

step "Opening Cuerda"
open "$HOME/Applications/Cuerda.app"

printf "\nCuerda is running. Look for the rope in the menu bar.\n"
printf "Drag a file to the top of the screen to hang it on the rope.\n\n"
