#!/usr/bin/env bash
# File: scripts/build_extension.sh
# Validates the Chromium extension unit tests and packages extension/ into dist/ScrollCraft-Chromium-<version>.zip.
set -euo pipefail

# Resolve repository root, extension source directory, and distribution output folder.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXT_DIR="$ROOT_DIR/extension"
DIST_DIR="$ROOT_DIR/dist"
MANIFEST_PATH="$EXT_DIR/manifest.json"

# Extract extension version from manifest.json using python3 or node.
VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "$MANIFEST_PATH")"
ZIP_NAME="ScrollCraft-Chromium-${VERSION}.zip"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"

# Run Node extension unit tests before packaging.
echo "Running Chromium extension unit tests..."
node --test "$EXT_DIR/tests/scrollcraft_extension.test.mjs"

# Stage clean runtime files (manifest, icons, src) excluding test files into the release archive.
mkdir -p "$DIST_DIR"
rm -f "$ZIP_PATH"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp "$MANIFEST_PATH" "$STAGE_DIR/manifest.json"
cp -R "$EXT_DIR/icons" "$STAGE_DIR/icons"
cp -R "$EXT_DIR/src" "$STAGE_DIR/src"

echo "Packaging $ZIP_NAME..."
(cd "$STAGE_DIR" && zip -qr "$ZIP_PATH" .)

echo "Built extension archive at: $ZIP_PATH"
