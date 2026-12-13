#!/bin/bash
# Build natif sur macOS (runner GitHub Actions ou Mac) : binaire universel arm64 + x86_64, DMG via hdiutil.
# Usage : tools/build_mac.sh [version] [build]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; OUT="$ROOT/out"; APPNAME="MindFlow Studio"
[ -n "${1:-}" ] && echo "$1" > "$ROOT/VERSION"; [ -n "${2:-}" ] && echo "$2" > "$ROOT/BUILD"
VERSION="$(cat "$ROOT/VERSION")"; BUILD="$(cat "$ROOT/BUILD")"
mkdir -p "$OUT"; bash "$ROOT/tools/mkweb.sh"
python3 -c "import PIL" 2>/dev/null || python3 -m pip install --quiet --break-system-packages pillow || python3 -m pip install --quiet --user --break-system-packages pillow
python3 "$ROOT/tools/make_icon.py" >/dev/null
clang -arch arm64 -arch x86_64 -mmacosx-version-min=10.15 -fobjc-arc -O2 -Wall -Wno-deprecated-declarations \
  -framework Cocoa -framework WebKit -framework Security "$ROOT"/src/native/AppDelegate.m "$ROOT"/src/native/main.m -o "$OUT/MindFlowStudio"
STAGE="$OUT/dmgroot"; rm -rf "$STAGE"; APP="$STAGE/$APPNAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web/assets"
cp "$OUT/MindFlowStudio" "$APP/Contents/MacOS/MindFlowStudio"; chmod 755 "$APP/Contents/MacOS/MindFlowStudio"
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/$BUILD/" "$ROOT/src/native/Info.plist" > "$APP/Contents/Info.plist"; printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"; cp "$ROOT/src/web/index.html" "$APP/Contents/Resources/web/index.html"; cp "$ROOT"/src/web/assets/* "$APP/Contents/Resources/web/assets/"
cp "$ROOT/src/Lisez-moi.txt" "$STAGE/Lisez-moi.txt"; ln -s /Applications "$STAGE/Applications"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true   # signature ad hoc (non notarisée)
rm -f "$OUT/MindFlow_Studio.dmg"
hdiutil create -volname "$APPNAME" -srcfolder "$STAGE" -ov -format UDZO "$OUT/MindFlow_Studio.dmg" >/dev/null
echo "OK -> $OUT/MindFlow_Studio.dmg (v$VERSION build $BUILD)"
