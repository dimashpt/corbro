#!/bin/bash
# Packs dist/Corbro.app into dist/Corbro-<version>-arm64.dmg with an Applications shortcut for drag-install.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=$(node -p "require('./package.json').version")
DMG="dist/Corbro-$VERSION-arm64.dmg"
STAGE=$(mktemp -d)
ditto dist/Corbro.app "$STAGE/Corbro.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -volname "Corbro" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"
echo "Built $DMG"
