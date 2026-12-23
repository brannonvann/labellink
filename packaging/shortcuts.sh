#!/bin/sh
# Adds the description of the Shortcuts and Siri actions to an app. Xcode does this for its own projects;
# a Swift package has to ask for it. Needs Xcode: with only the command line tools, the app works without the actions.
# Usage: shortcuts.sh BUILD_PRODUCTS_FOLDER APP_CONTENTS_FOLDER
set -eu
trap '[ $? = 0 ] || echo "The Shortcuts actions could not be added. Everything else works."; exit 0' EXIT
BIN=$1; APP=$2
TOOL=$(xcrun -f appintentsmetadataprocessor 2>/dev/null) || { echo "Skipped the Shortcuts actions: they need Xcode."; exit 0; }
TMP=$(mktemp -d)
SDK=$(xcrun --sdk macosx --show-sdk-path); TARGET="$(uname -m)-apple-macosx14.0"
cat > "$TMP/protocols.json" <<'J'
["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider"]
J
find "$PWD/Sources/LabelLinkApp" -name '*.swift' > "$TMP/sources"
xcrun swiftc -c -wmo -parse-as-library -swift-version 5 -module-name LabelLinkApp -sdk "$SDK" -target "$TARGET" -I "$BIN" -I "$BIN/Modules" \
  -emit-const-values-path "$TMP/LabelLinkApp.swiftconstvalues" -Xfrontend -const-gather-protocols-file -Xfrontend "$TMP/protocols.json" \
  -suppress-warnings -o "$TMP/app.o" $(cat "$TMP/sources")
echo "$TMP/LabelLinkApp.swiftconstvalues" > "$TMP/values"
"$TOOL" --output "$APP/Resources" --toolchain-dir "$(dirname "$(dirname "$(dirname "$TOOL")")")" --module-name LabelLinkApp --sdk-root "$SDK" \
  --xcode-version "$(xcodebuild -version | sed -n 's/Build version //p')" --platform-family macOS --deployment-target 14.0 --target-triple "$TARGET" \
  --source-file-list "$TMP/sources" --swift-const-vals-list "$TMP/values" --force --no-app-shortcuts-localization --quiet-warnings
rm -rf "$TMP"
