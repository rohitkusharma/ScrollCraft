#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/AutoScroll.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building AutoScroll (release)..."
swift build --disable-sandbox -c release --package-path "$ROOT_DIR"

BIN_PATH="$(swift build --disable-sandbox -c release --package-path "$ROOT_DIR" --show-bin-path)/AutoScroll"

rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

cp "$BIN_PATH" "$MACOS_DIR/AutoScroll"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
chmod +x "$MACOS_DIR/AutoScroll"

# Ad-hoc sign so macOS Accessibility (TCC) tracks the bundle identity consistently
codesign --force --deep --sign - "$APP_DIR"

echo "Built bundle at: $APP_DIR"
