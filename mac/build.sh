#!/bin/bash
# Builds build/VibeQuota.app (macOS 13+) and installs it to ~/Applications.
#   ./build.sh            build for this Mac, install, open
#   ./build.sh --release  universal app zipped as build/VibeQuota-mac.zip (the release asset the updater looks for)
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(sed -n 's/^let VERSION = "\(.*\)".*/\1/p' Sources/vibequota.swift)
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" Info.plist

APP=build/VibeQuota.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/*.png "$APP/Contents/Resources/"

build() {  # $1 = arch
  swiftc -O -swift-version 5 -target "$1-apple-macos13.0" \
    -framework AppKit -framework ServiceManagement -framework UserNotifications \
    Sources/*.swift -o "build/VibeQuota-$1"
}

if [[ "${1:-}" == "--release" ]]; then
  build arm64; build x86_64
  lipo -create build/VibeQuota-arm64 build/VibeQuota-x86_64 -output "$APP/Contents/MacOS/VibeQuota"
  codesign --force --sign - "$APP" >/dev/null
  (cd build && rm -f VibeQuota-mac.zip && ditto -c -k --keepParent VibeQuota.app VibeQuota-mac.zip)
  echo "Release: mac/build/VibeQuota-mac.zip"
  exit 0
fi

build "$(uname -m)"
mv "build/VibeQuota-$(uname -m)" "$APP/Contents/MacOS/VibeQuota"
codesign --force --sign - "$APP" >/dev/null
mkdir -p "$HOME/Applications"
pkill -x VibeQuota 2>/dev/null && sleep 0.5 || true
rm -rf "$HOME/Applications/VibeQuota.app"
cp -R "$APP" "$HOME/Applications/"
echo "Installed: $HOME/Applications/VibeQuota.app"
[[ "${1:-}" == "--no-open" ]] || open "$HOME/Applications/VibeQuota.app"
