#!/usr/bin/env bash
# File: scripts/build_dmg.sh
# Builds ScrollCraft.app and wraps it into a compressed UDZO macOS disk image (.dmg).
set -euo pipefail

# Locate project root, distribution folder, and Info.plist for version lookup.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/ScrollCraft.app"
PLIST_PATH="$ROOT_DIR/Resources/Info.plist"

# Build and sign ScrollCraft.app first.
"$ROOT_DIR/scripts/build_app.sh"

# Read version string from Info.plist to name the output DMG consistently.
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST_PATH")"
DMG_NAME="ScrollCraft-${VERSION}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"

# Create a temporary staging folder containing ScrollCraft.app and an /Applications symlink.
STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

ditto "$APP_DIR" "$STAGE_DIR/ScrollCraft.app"
ln -s /Applications "$STAGE_DIR/Applications"

# Remove any prior DMG with the same version name and create a compressed UDZO disk image.
rm -f "$DMG_PATH"
echo "Creating $DMG_NAME..."
hdiutil create \
  -volname "ScrollCraft" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

# Verify DMG checksums and layout before reporting completion.
hdiutil verify "$DMG_PATH"
echo "Built DMG at: $DMG_PATH"
