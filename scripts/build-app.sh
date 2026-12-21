#!/bin/zsh
# Builds Chell.app into ./build.
#   Usage: scripts/build-app.sh [debug|release]
#   Env:   VERSION       marketing version, e.g. 2026.12.21   (CFBundleShortVersionString)
#          BUILD_NUMBER  build number, e.g. 202612211430      (CFBundleVersion)
#          CODESIGN_IDENTITY  signing identity (default: ad-hoc "-")
set -euo pipefail
cd "${0:A:h}/.."
CONFIG=${1:-release}

# Use full Xcode when xcode-select points at the Command Line Tools.
if [[ -z ${DEVELOPER_DIR-} && $(xcode-select -p 2>/dev/null) == /Library/Developer/CommandLineTools ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build -c "$CONFIG"
BIN=$(swift build -c "$CONFIG" --show-bin-path)/Chell

APP=build/Chell.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Chell"
cp Resources/Info.plist "$APP/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/"; fi

PLIST="$APP/Contents/Info.plist"
if [[ -n ${VERSION-} ]]; then /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"; fi
if [[ -n ${BUILD_NUMBER-} ]]; then /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"; fi

codesign --force --sign "${CODESIGN_IDENTITY:--}" --entitlements Resources/Chell.entitlements \
  --options runtime "$APP"
echo "Built $APP ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST") build $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST"))"
