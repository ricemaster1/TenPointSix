#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/TenPointSix" OUT="$HERE/build" TRIPLE=arm64e-apple-macos15.0 D="$HERE/build/libTenPointSix.dylib"
mkdir -p "$OUT"

swiftc -emit-object -wmo -O -g -target "$TRIPLE" -module-name TenPointSix -parse-as-library \
  -emit-objc-header-path "$OUT/TenPointSix-Swift.h" -o "$OUT/swift.o" "$SRC/coverflow.swift" "$SRC/columnview.swift"
for m in tpsfinder titlebar growbox docicons TenPointSix ZKSwizzle/ZKSwizzle; do
  clang -c -arch arm64e -mmacosx-version-min=15.0 -fobjc-arc -fmodules \
    -I"$SRC" -I"$SRC/ZKSwizzle" -I"$OUT" "$SRC/$m.m" -o "$OUT/$(basename "$m").o"
done
swiftc -emit-library -target "$TRIPLE" "$OUT"/{swift,tpsfinder,titlebar,growbox,docicons,TenPointSix,ZKSwizzle}.o \
  -framework Cocoa -framework QuartzCore -framework QuickLookThumbnailing -framework IOKit -framework CoreServices -Xlinker -install_name -Xlinker libTenPointSix.dylib -o "$D"
codesign -f -s - "$D"
if otool -L "$D" | tail -n +2 | grep -vqE '/usr/lib/|/System/|libTenPointSix'; then
  echo "non-system dependency: ammonia only exempts the injected dylib itself"; exit 1
fi
M="$OUT/libTenPointSixMenuBar.dylib"                            # the menu bar: its own dylib for now (all apps, not Finder)
DOBBY="$HOME/sl-dock-tweak/MacOSXArt-master"                    # schm1dt's static Dobby (outside the repo), linked in: still one dylib
clang -dynamiclib -arch arm64e -mmacosx-version-min=15.0 -fobjc-arc -fmodules -I"$DOBBY" -I"$SRC/ZKSwizzle" "$SRC/tpsmenubar.m" "$SRC/ZKSwizzle/ZKSwizzle.m" "$DOBBY/libdobby.a" -lc++ \
  -framework Cocoa -framework CoreText -framework QuartzCore -framework CoreWLAN -framework IOKit -framework CoreServices -install_name libTenPointSixMenuBar.dylib -o "$M"
codesign -f -s - "$M"
clang -arch arm64e "$HERE/scripts/loadtest.c" -o "$OUT/loadtest"
echo "built $D"
