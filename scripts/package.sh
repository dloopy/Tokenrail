#!/usr/bin/env bash
# Builds Tokenrail.app and zips it for a release:
#   build/Tokenrail-<version>.zip and its .sha256
set -euo pipefail

cd "$(dirname "$0")/.."
scripts/build-app.sh

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
ZIP="Tokenrail-$VERSION.zip"

# Never ship a build that carries paths from the machine that made it.
if strings -a build/Tokenrail.app/Contents/MacOS/Tokenrail | grep -E '/Users/[^/]+/' >&2; then
  echo "The binary contains home folder paths (above). Not packaging it." >&2
  exit 1
fi

cd build
rm -f "$ZIP" "$ZIP.sha256"
ditto -c -k --norsrc --noextattr --keepParent Tokenrail.app "$ZIP"
shasum -a 256 "$ZIP" > "$ZIP.sha256"

# Check the download the way a user gets it.
CHECK="$(mktemp -d)"
trap 'rm -rf "$CHECK"' EXIT
ditto -x -k "$ZIP" "$CHECK"
codesign --verify --strict "$CHECK/Tokenrail.app"
cat "$ZIP.sha256"
