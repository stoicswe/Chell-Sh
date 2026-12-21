#!/bin/zsh
# Builds Chell.app into ./build. Usage: scripts/build-app.sh [debug|release]
set -euo pipefail
cd "${0:A:h}/.."
CONFIG=${1:-release}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

swift build -c "$CONFIG"
BIN=$(swift build -c "$CONFIG" --show-bin-path)/Chell

APP=build/Chell.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Chell"
cp Resources/Info.plist "$APP/Contents/Info.plist"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"

codesign --force --sign "${CODESIGN_IDENTITY:--}" --entitlements Resources/Chell.entitlements \
  --options runtime "$APP"
echo "Built $APP"
