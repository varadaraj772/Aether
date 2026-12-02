#!/bin/sh
# Build an unsigned (ad-hoc signed) Aether-Apple-Native.dmg for local/open-source distribution.
#
# No Apple Developer account is required. Recipients will see a macOS Gatekeeper
# prompt on first launch and can open the app via Right-click -> Open (or
# System Settings -> Privacy & Security -> Open Anyway).
#
# Note: Python, site-packages, and model weights remain external unless a
# relocatable venv is placed in Contents/Resources/Backend/venv.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_SRC="$ROOT/build/Package/Build/Products/Release/Aether.app"
STAGE_DIR="$ROOT/build/dmg-stage"
DMG_PATH="$ROOT/build/Aether-Apple-Native.dmg"

"$ROOT/Scripts/package-app.sh"

if [ ! -d "$APP_SRC" ]; then
  echo "error: Built app not found at $APP_SRC" >&2
  exit 1
fi

echo "==> Preparing DMG staging directory…"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
cp -R "$APP_SRC" "$STAGE_DIR/Aether.app"
ln -s /Applications "$STAGE_DIR/Applications"

echo "==> Ad-hoc signing Aether.app…"
codesign --force --deep --sign - "$STAGE_DIR/Aether.app"

echo "==> Creating ${DMG_PATH}…"
rm -f "$DMG_PATH"
hdiutil create \
  -volname "Aether" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

rm -rf "$STAGE_DIR"

echo ""
echo "Unsigned DMG created:"
echo "  $DMG_PATH"
echo ""
echo "First-launch note for recipients (unsigned/unnotarized):"
echo "  Right-click Aether.app -> Open (or System Settings -> Privacy & Security -> Open Anyway)."
echo "  Self-contained native Swift build: no Python or external dependencies required."
