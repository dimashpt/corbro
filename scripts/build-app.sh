#!/bin/bash
# Builds dist/Corbro.app: a copy of Electron with its own bundle id, name, icon and signature.
# macOS only lists an app in System Settings > Notifications (and delivers banners)
# when it has its own signed identity; the stock "Electron" dev binary does not.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC=node_modules/electron/dist/Electron.app
OUT=dist/Corbro.app
BUNDLE_ID=id.corbro.app

rm -rf "$OUT"; mkdir -p dist
cp -R "$SRC" "$OUT"

mv "$OUT/Contents/MacOS/Electron" "$OUT/Contents/MacOS/Corbro"
PLIST="$OUT/Contents/Info.plist"
set_key() { /usr/libexec/PlistBuddy -c "Set :$1 $2" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Add :$1 string $2" "$PLIST"; }
set_key CFBundleExecutable Corbro
set_key CFBundleIdentifier "$BUNDLE_ID"
set_key CFBundleName Corbro
set_key CFBundleDisplayName Corbro
/usr/libexec/PlistBuddy -c "Add :LSUIElement bool true" "$PLIST" 2>/dev/null || /usr/libexec/PlistBuddy -c "Set :LSUIElement true" "$PLIST"

# Native addon
bash scripts/build-native.sh

# App code
APP="$OUT/Contents/Resources/app"
mkdir -p "$APP" "$APP/native"
cp package.json "$APP/"
cp -R src assets "$APP/"
cp native/macos_notify.node "$APP/native/"
cp package-lock.json "$APP/"
(cd "$APP" && npm ci --omit=dev --ignore-scripts --no-audit --no-fund >/dev/null)

# Icon
ICONSET=$(mktemp -d)/corbro.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  rsvg-convert -w $s -h $s assets/icon.svg -o "$ICONSET/icon_${s}x${s}.png"
  rsvg-convert -w $((s*2)) -h $((s*2)) assets/icon.svg -o "$ICONSET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/electron.icns"

# Ad-hoc signature, but with a designated requirement that names only the bundle id. The default
# requirement pins the exact binary hash, so macOS forgets the Screen Recording / Camera / Microphone
# grants after every rebuild or update; this keeps them valid across builds.
codesign --force --deep --sign - "$OUT"
codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$OUT" # outer bundle only; helpers keep their own
echo "Built $OUT"
