#!/bin/sh
# Build Pulldown in release mode and wrap it in an ad-hoc signed .app bundle.
set -eu

cd "$(dirname "$0")/.."

swift build -c release --product Pulldown
BIN_DIR="$(swift build -c release --show-bin-path)"

APP="build/Pulldown.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN_DIR/Pulldown" "$APP/Contents/MacOS/Pulldown"
cp Resources/Info.plist "$APP/Contents/Info.plist"

codesign --force --sign - "$APP"
codesign --verify "$APP"

echo "$(pwd)/$APP"
