#!/bin/sh
# Makes dist/labellink.zip, the download for people without developer tools. Runs on Intel and Apple silicon Macs.
# Signed for no one in particular ("-") unless SIGN_IDENTITY is set, so macOS asks before opening it the first time.
set -eu
cd "$(dirname "$0")"
# Leaves the folders of the Mac it was built on out of the download.
SWIFT_FLAGS="--arch arm64 --arch x86_64 -Xswiftc -file-prefix-map -Xswiftc $(pwd)=." STRIP=1 ./build.sh
rm -f dist/labellink.zip
ditto -c -k --keepParent dist/labellink.app dist/labellink.zip
rm -rf dist/labellink.app
echo "Packed $(pwd)/dist/labellink.zip"
