#!/bin/bash
# Builds "Naimer Keyboard.app" from these sources into build/ and zips it (Apple silicon, macOS 14 or later, the Xcode command
# line tools for swiftc).
#   ./build.sh VERSION [IDENTITY]
# IDENTITY is a code-signing identity from your keychain. Without one the app is signed ad hoc, and macOS then asks for
# the Accessibility permission again after every rebuild. The releases are signed with the keyboard's own certificate instead
# (see docs/TESTING.md).
set -euo pipefail
cd "$(dirname "$0")"
VERSION=${1:?usage: build.sh VERSION [IDENTITY]}
IDENTITY=${2:--}
APP="build/Naimer Keyboard.app"
command -v swiftc >/dev/null 2>&1 || { echo "error: swiftc not found; install the Xcode command line tools: xcode-select --install" >&2; exit 1; }
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target arm64-apple-macos14.0 -module-name NaimerKeyboard \
  Sources/Core/*.swift Sources/Tap/*.swift Sources/App/*.swift \
  -framework Cocoa -framework Carbon -framework ApplicationServices -o "$APP/Contents/MacOS/Naimer Keyboard"
sed -e "s/@VERSION@/$VERSION/g" Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --options runtime --entitlements entitlements.plist --sign "$IDENTITY" --identifier com.jacknaimer.naimer-keyboard "$APP"
codesign --verify --strict "$APP"
(cd build && ditto -c -k --keepParent "Naimer Keyboard.app" naimer-keyboard-app.zip)
echo "built build/naimer-keyboard-app.zip"
