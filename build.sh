#!/bin/bash
# Construit MindFlow Studio.app + .dmg depuis Linux (cross-compilation x86_64, macOS 10.15+).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"; OUT="$ROOT/out"; APPNAME="MindFlow Studio"
SDK="${SDK:-/home/claude/sdkroot/MacOSX11.3.sdk}"; TOOLS="${TOOLS:-/home/claude/tools}"
export PATH=/usr/lib/llvm-18/bin:$PATH
VERSION="$(cat "$ROOT/VERSION")"; BUILD="$(cat "$ROOT/BUILD")"
bash "$ROOT/tools/mkweb.sh"
python3 -I "$ROOT/tools/make_icon.py" >/dev/null
clang -target x86_64-apple-macos10.15 -isysroot "$SDK" -fobjc-arc -O2 -Wall -Wno-deprecated-declarations -fuse-ld=lld \
  -framework Cocoa -framework WebKit -framework Security "$ROOT"/src/native/AppDelegate.m "$ROOT"/src/native/main.m -o "$OUT/MindFlowStudio"
STAGE="$OUT/dmgroot"; rm -rf "$STAGE"; APP="$STAGE/$APPNAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
cp "$OUT/MindFlowStudio" "$APP/Contents/MacOS/MindFlowStudio"; chmod 755 "$APP/Contents/MacOS/MindFlowStudio"
sed -e "s/@VERSION@/$VERSION/" -e "s/@BUILD@/$BUILD/" "$ROOT/src/native/Info.plist" > "$APP/Contents/Info.plist"; printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$OUT/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"; cp "$ROOT/src/web/index.html" "$APP/Contents/Resources/web/index.html"; mkdir -p "$APP/Contents/Resources/web/assets"; cp "$ROOT"/src/web/assets/* "$APP/Contents/Resources/web/assets/"
cp "$ROOT/src/Lisez-moi.txt" "$STAGE/Lisez-moi.txt"
KB=$(du -sk "$STAGE" | cut -f1); SIZE=$(( (KB * 14 / 10) / 1024 + 10 ))
IMG="$OUT/MindFlow_Studio.hfs"; rm -f "$IMG" "$OUT/MindFlow_Studio.dmg"
dd if=/dev/zero of="$IMG" bs=1M count=$SIZE status=none
mkfs.hfsplus -v "$APPNAME" "$IMG" >/dev/null
HFS="$TOOLS/planetbeing/build/hfs/hfsplus"
"$HFS" "$IMG" addall "$STAGE" >/dev/null
"$HFS" "$IMG" symlink /Applications /Applications >/dev/null
"$HFS" "$IMG" chmod 755 "/$APPNAME.app/Contents/MacOS/MindFlowStudio" >/dev/null
"$TOOLS/libdmg-hfsplus/build/dmg/dmg" "$IMG" "$OUT/MindFlow_Studio.dmg" >/dev/null
echo "OK -> $OUT/MindFlow_Studio.dmg"
