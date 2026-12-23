#!/bin/sh
# Builds labellink and puts it in Applications. Replaces an earlier copy of labellink.
set -eu
cd "$(dirname "$0")"
./build.sh
DIR=/Applications
# Without admin rights, use the Applications folder in your home folder.
[ -w "$DIR" ] || { DIR="$HOME/Applications"; mkdir -p "$DIR"; }
pkill -f "Applications/labellink.app/Contents/MacOS/labellink" 2>/dev/null || true
# Two copies would confuse macOS, so an earlier one in the other folder goes too.
rm -rf "/Applications/labellink.app" "$HOME/Applications/labellink.app"
mv dist/labellink.app "$DIR/labellink.app"
echo "Installed $DIR/labellink.app"
echo "Command line tool: $DIR/labellink.app/Contents/Helpers/labellink"
