#!/bin/bash
# Builds dist/Corbro-Native.app from swift/ (no Electron, no Node).
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID=id.corbro.app
OUT=dist/Corbro-Native.app

(cd swift && swift build -c release)
BIN=$(cd swift && swift build -c release --show-bin-path)/Corbro

rm -rf "$OUT"; mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN" "$OUT/Contents/MacOS/Corbro"

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Corbro</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>Corbro</string>
  <key>CFBundleDisplayName</key><string>Corbro</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2.3</string>
  <key>CFBundleVersion</key><string>5</string>
  <key>CFBundleIconFile</key><string>corbro</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSCameraUsageDescription</key><string>Web apps in your spaces may use the camera.</string>
  <key>NSMicrophoneUsageDescription</key><string>Web apps in your spaces may use the microphone.</string>
</dict></plist>
PLIST

ICONSET=$(mktemp -d)/corbro.iconset
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  rsvg-convert -w $s -h $s assets/icon.svg -o "$ICONSET/icon_${s}x${s}.png"
  rsvg-convert -w $((s*2)) -h $((s*2)) assets/icon.svg -o "$ICONSET/icon_${s}x${s}@2x.png"
done
iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/corbro.icns"

# A real certificate keeps the code identity stable across rebuilds, so the Keychain ("WebCrypto
# Master Key"), notifications and camera/mic grants are not asked for again. Falls back to ad-hoc.
SIGN="${CORBRO_SIGN:-Apple Development: Dimas Pratama}"
if security find-identity -v -p codesigning | grep -q "$SIGN"; then
  codesign --force --sign "$SIGN" "$OUT"
else
  echo "Signing identity '$SIGN' not found; using ad-hoc (Keychain prompts return after every rebuild)"
  codesign --force --sign - -r="designated => identifier \"$BUNDLE_ID\"" "$OUT"
fi
echo "Built $OUT"
