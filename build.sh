#!/bin/sh
# Builds dist/labellink.app with the command line tool inside it.
# SIGN_IDENTITY picks a code signing identity. The default, "-", signs for this Mac only,
# and macOS may then ask for Bluetooth access again after each rebuild.
set -eu
cd "$(dirname "$0")"
swift build -c release
BIN=$(swift build -c release --show-bin-path)
APP=dist/labellink.app/Contents
mkdir -p "$APP/MacOS" "$APP/Helpers" "$APP/Resources"
cp packaging/AppIcon.icns "$APP/Resources/"
cp packaging/Info.plist "$APP/Info.plist"
cp "$BIN/LabelLinkApp" "$APP/MacOS/labellink"
cp "$BIN/labellink-cli" "$APP/Helpers/labellink"
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP/Helpers/labellink"
codesign --force --sign "${SIGN_IDENTITY:--}" dist/labellink.app
echo "Built $(pwd)/dist/labellink.app"
