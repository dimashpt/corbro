# Corbro Agent Rules

- After making any changes to `swift/`, build the native app bundle and install it to `/Applications/Corbro.app`:
  1. Run `bash scripts/build-swift.sh`
  2. Replace `/Applications/Corbro.app` with `dist/Corbro-Native.app` (e.g., `rm -rf /Applications/Corbro.app && cp -R dist/Corbro-Native.app /Applications/Corbro.app`)
  3. Restart the running app if active (`pkill -x Corbro || true; open -a /Applications/Corbro.app`)
