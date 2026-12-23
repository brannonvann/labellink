#!/bin/sh
# Builds labellink and puts it in ~/Applications. Replaces an earlier copy of labellink.
set -eu
cd "$(dirname "$0")"
./build.sh
DEST="$HOME/Applications/labellink.app"
mkdir -p "$HOME/Applications"
pkill -f "$DEST/Contents/MacOS/labellink" 2>/dev/null || true
rm -rf "$DEST"
cp -R dist/labellink.app "$DEST"
echo "Installed $DEST"
echo "Command line tool: $DEST/Contents/Helpers/labellink"
