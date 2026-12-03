#!/usr/bin/env bash
# Builds "Paste Engine.app" from the Swift package, signs it, and optionally installs it.
#
#   scripts/build.sh                 # release build → build/Paste Engine.app
#   CONFIG=debug scripts/build.sh    # debug build
#   INSTALL=1 scripts/build.sh       # also copy to /Applications (quits a running copy first)
#   SIGN_IDENTITY="-" scripts/build.sh   # force ad-hoc signing
#
# A stable signing identity (Apple Development / Developer ID) matters: macOS ties the
# Accessibility permission and the Keychain item ACL to the code signature, so ad-hoc
# signatures would lose both on every rebuild.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${CONFIG:-release}"
APP_NAME="Paste Engine"
EXECUTABLE="PasteEngine"
APP="$ROOT/build/$APP_NAME.app"

echo "▸ Building ($CONFIG)…"
swift build -c "$CONFIG" --package-path "$ROOT" --arch arm64
BIN_DIR="$(swift build -c "$CONFIG" --package-path "$ROOT" --arch arm64 --show-bin-path)"

echo "▸ Assembling bundle…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$EXECUTABLE" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Asset catalog → Assets.car: the brand accent color (Info.plist NSAccentColorName) for switches,
# checkboxes, focus rings and selections. Without actool the app falls back to the system accent.
if [[ -d "$ROOT/Resources/Assets.xcassets" ]]; then
  if xcrun --find actool >/dev/null 2>&1; then
    PARTIAL_PLIST="$(mktemp -t pasteengine-actool)"
    if ! xcrun actool "$ROOT/Resources/Assets.xcassets" --compile "$APP/Contents/Resources" \
        --platform macosx --minimum-deployment-target 26.0 --accent-color AccentColor \
        --output-partial-info-plist "$PARTIAL_PLIST" --output-format human-readable-text >/dev/null; then
      echo "⚠︎ actool failed — using the system accent color" >&2
    fi
    rm -f "$PARTIAL_PLIST"
  else
    echo "⚠︎ actool not found (install Xcode) — using the system accent color" >&2
  fi
fi

if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | grep -Eo '"(Developer ID Application|Apple Development)[^"]*"' | head -1 | tr -d '"' || true)"
  SIGN_IDENTITY="${SIGN_IDENTITY:--}"
fi
echo "▸ Signing with: $SIGN_IDENTITY"
codesign --force --options runtime --timestamp=none \
  --entitlements "$ROOT/Resources/PasteEngine.entitlements" \
  --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"

if [[ "${INSTALL:-0}" == "1" ]]; then
  DEST="/Applications/$APP_NAME.app"
  echo "▸ Installing to $DEST…"
  osascript -e "tell application id \"app.pasteengine.mac\" to quit" >/dev/null 2>&1 || true
  pkill -x "$EXECUTABLE" >/dev/null 2>&1 || true
  sleep 0.5
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  echo "✓ Installed $DEST"
fi

echo "✓ Built $APP"
