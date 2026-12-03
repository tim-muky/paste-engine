#!/usr/bin/env bash
# Compiles the app with ONE real UI folder (others replaced by stubs) — or all of them — and renders
# every screen with demo data to PNGs (light + dark) via `--snapshot`.
#
#   scripts/ui-snapshot.sh QuickPanel /path/to/out     # real QuickPanel UI, Library/Settings stubbed
#   scripts/ui-snapshot.sh all /path/to/out            # every real UI folder
#   SNAPSHOT_ONLY=panel-,settings-privacy scripts/ui-snapshot.sh all /path/to/out   # only matching shots
#
# The shots are declared by each UI folder's catalog (QuickPanelSnapshots / LibrarySnapshots /
# SettingsSnapshots); the stubs in scripts/ui-stubs provide empty catalogs.
#
# Uses a throwaway demo vault (own folder, Keychain item, defaults) that is deleted afterwards.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OWN="${1:?usage: ui-snapshot.sh <QuickPanel|Library|Settings|all> <outDir>}"
OUT="${2:?usage: ui-snapshot.sh <QuickPanel|Library|Settings|all> <outDir>}"
mkdir -p "$OUT"

SRCS=()
while IFS= read -r -d '' f; do SRCS+=("$f"); done < <(
  find "$ROOT/Sources/PasteEngine" -name '*.swift' -not -path '*/UI/*' -print0)
for ui in QuickPanel Library Settings; do
  if [[ "$OWN" == "all" || "$OWN" == "$ui" ]]; then
    while IFS= read -r -d '' f; do SRCS+=("$f"); done < <(
      find "$ROOT/Sources/PasteEngine/UI/$ui" -name '*.swift' -print0 2>/dev/null)
  else
    SRCS+=("$ROOT/scripts/ui-stubs/${ui}Stub.swift")
  fi
done
# Shared UI helpers (if any) live directly in UI/ or UI/Shared.
while IFS= read -r -d '' f; do SRCS+=("$f"); done < <(
  find "$ROOT/Sources/PasteEngine/UI" -maxdepth 1 -name '*.swift' -print0 2>/dev/null)
while IFS= read -r -d '' f; do SRCS+=("$f"); done < <(
  find "$ROOT/Sources/PasteEngine/UI/Shared" -name '*.swift' -print0 2>/dev/null)

# A minimal bundle around the binary, so renders get the app's accent color (Info.plist
# NSAccentColorName + the compiled asset catalog), like the real app.
BUNDLE="$OUT/PasteEngineSnapshot.app"
BIN="$BUNDLE/Contents/MacOS/PasteEngineSnapshot"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
echo "▸ Compiling ${#SRCS[@]} files…"
xcrun swiftc -target arm64-apple-macos26.0 -swift-version 5 -Onone -parse-as-library \
  -module-name PasteEngine -o "$BIN" "${SRCS[@]}"
cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>PasteEngineSnapshot</string>
	<key>CFBundleIdentifier</key><string>app.pasteengine.snapshot</string>
	<key>CFBundleName</key><string>Paste Engine Snapshot</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>LSUIElement</key><true/>
	<key>NSAccentColorName</key><string>AccentColor</string>
</dict>
</plist>
PLIST
if [[ -d "$ROOT/Resources/Assets.xcassets" ]] && xcrun --find actool >/dev/null 2>&1; then
  xcrun actool "$ROOT/Resources/Assets.xcassets" --compile "$BUNDLE/Contents/Resources" \
    --platform macosx --minimum-deployment-target 26.0 --accent-color AccentColor \
    --output-partial-info-plist "$OUT/.actool-partial.plist" --output-format human-readable-text >/dev/null \
    || echo "⚠︎ actool failed — renders use the system accent color" >&2
  rm -f "$OUT/.actool-partial.plist"
fi
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
  | grep -Eo '"(Developer ID Application|Apple Development)[^"]*"' | head -1 | tr -d '"' || true)"
codesign --force --sign "${IDENTITY:--}" -i app.pasteengine.snapshot "$BUNDLE" >/dev/null
echo "▸ Rendering snapshots into $OUT…"
perl -e 'alarm 300; exec { $ARGV[0] } @ARGV or die "exec failed: $!"' "$BIN" --demo --snapshot="$OUT"
ls -1 "$OUT"/*.png
