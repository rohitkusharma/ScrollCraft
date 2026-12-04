#!/usr/bin/env bash
# File: scripts/build_app.sh
# Compiles the ScrollCraft Swift package in release mode and packages dist/ScrollCraft.app.
set -euo pipefail

# Resolve repository root and bundle output directory structure.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_DIR="$DIST_DIR/ScrollCraft.app"
CONTENTS_DIR="$APP_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

# Compile the release binary via Swift Package Manager.
echo "Building ScrollCraft (release)..."
swift build --disable-sandbox -c release --package-path "$ROOT_DIR"

# Locate the compiled executable path produced by SPM.
BIN_PATH="$(swift build --disable-sandbox -c release --package-path "$ROOT_DIR" --show-bin-path)/ScrollCraft"

# Recreate a clean .app bundle directory layout (removing any legacy AutoScroll bundle).
rm -rf "$APP_DIR" "$DIST_DIR/AutoScroll.app"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# Copy executable, Info.plist metadata, and application icon into the macOS bundle.
cp "$BIN_PATH" "$MACOS_DIR/ScrollCraft"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
chmod +x "$MACOS_DIR/ScrollCraft"

# Prefer explicit CODESIGN_IDENTITY, then local Keychain "ScrollCraft Local" cert (preserves TCC across rebuilds), else ad-hoc "-"
SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [ -z "$SIGN_IDENTITY" ]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -q '"ScrollCraft Local"'; then
        SIGN_IDENTITY="ScrollCraft Local"
    else
        SIGN_IDENTITY="-"
    fi
fi

# Sign the entire .app bundle deeply so its designated requirement matches the chosen identity.
echo "Signing bundle with identity: $SIGN_IDENTITY"
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP_DIR"

echo "Built bundle at: $APP_DIR"
