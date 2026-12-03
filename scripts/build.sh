#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/TenPointSix" OUT="$HERE/build" TRIPLE=arm64e-apple-macos15.0 D="$HERE/build/libTenPointSix.dylib"
mkdir -p "$OUT"

swiftc -emit-object -wmo -O -g -target "$TRIPLE" -module-name TenPointSix -parse-as-library \
  -emit-objc-header-path "$OUT/TenPointSix-Swift.h" -o "$OUT/swift.o" "$SRC/coverflow.swift" "$SRC/columnview.swift"
DOBBY="${DOBBY:-$HERE/../MacOSXArt-master}"
[ -f "$DOBBY/libdobby.a" ] || { echo "libdobby.a not found in $DOBBY: set DOBBY to a folder holding an arm64e libdobby.a (see README)"; exit 1; }
for m in tpsfinder titlebar growbox docicons tpsmenubar TenPointSix ZKSwizzle/ZKSwizzle; do
  clang -c -arch arm64e -mmacosx-version-min=15.0 -fobjc-arc -fmodules \
    -I"$SRC" -I"$SRC/ZKSwizzle" -I"$OUT" -I"$DOBBY" "$SRC/$m.m" -o "$OUT/$(basename "$m").o"
done
swiftc -emit-library -target "$TRIPLE" "$OUT"/{swift,tpsfinder,titlebar,growbox,docicons,tpsmenubar,TenPointSix,ZKSwizzle}.o "$DOBBY/libdobby.a" -lc++ \
  -framework Cocoa -framework QuartzCore -framework QuickLookThumbnailing -framework IOKit -framework CoreServices -framework CoreText -framework CoreWLAN \
  -Xlinker -install_name -Xlinker libTenPointSix.dylib -o "$D"
codesign -f -s - "$D"
if otool -L "$D" | tail -n +2 | grep -vqE '/usr/lib/|/System/|libTenPointSix'; then
  echo "non-system dependency: ammonia only exempts the injected dylib itself"; exit 1
fi
clang -arch arm64e "$HERE/scripts/loadtest.c" -o "$OUT/loadtest"
echo "built $D"
