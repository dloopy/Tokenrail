#!/usr/bin/env bash
# Builds a release Tokenrail.app into ./build, signed ad-hoc with the
# hardened runtime. Usage: scripts/build-app.sh [--install]
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/Tokenrail.app"

swift build -c release --arch arm64 --product Tokenrail
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Tokenrail"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Tokenrail"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns" \
  && /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"

# Ad-hoc signature + hardened runtime. No entitlements are requested.
codesign --force --options runtime --timestamp=none --sign - "$APP"
codesign --verify --strict "$APP"
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x Tokenrail 2>/dev/null || true
  # Opening the new copy while the old one is still quitting fails (error -600).
  for _ in {1..50}; do pgrep -x Tokenrail >/dev/null || break; sleep 0.1; done
  rm -rf /Applications/Tokenrail.app
  cp -R "$APP" /Applications/
  open /Applications/Tokenrail.app
  echo "Installed to /Applications and launched"
fi
