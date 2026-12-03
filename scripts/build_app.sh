#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/ScrollCraft.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building ScrollCraft (release)..."
swift build --disable-sandbox -c release --package-path "$ROOT_DIR"

BIN_PATH="$(swift build --disable-sandbox -c release --package-path "$ROOT_DIR" --show-bin-path)/ScrollCraft"

rm -rf "$APP_DIR" "$DIST_DIR/AutoScroll.app"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/ScrollCraft"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
chmod +x "$MACOS_DIR/ScrollCraft"

# Ad-hoc sign so macOS Accessibility / Input Monitoring track the bundle identity consistently
codesign --force --deep --sign - "$APP_DIR"

echo "Built bundle at: $APP_DIR"
