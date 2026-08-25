#!/bin/bash
set -euo pipefail
# Builds the TenPointSix tweak: one small self-contained arm64e dylib = our Swift Cover Flow carousel
# + scrubber (coverflow.swift, no CoverFlowFinder deps) + the Obj-C Finder hook (imagekit.m /
# TenPointSix.m / ZKSwizzle). Only system dylibs (Cocoa, QuartzCore, Swift runtime) as deps, so it
# loads cleanly under ammonia. Local build only — deploy with scripts/deploy.sh (user sudo).

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/TenPointSix"
OUT="$HERE/build"
TRIPLE="arm64e-apple-macos15.0"
mkdir -p "$OUT"

echo "[1/3] Swift -> objects + generated Obj-C header …"
# one invocation shares the module's internal symbols across the two files; -working-directory puts the .o in build/
swiftc -emit-object -O -g -target "$TRIPLE" -module-name TenPointSix \
  -emit-objc-header-path "$OUT/TenPointSix-Swift.h" \
  -working-directory "$OUT" \
  "$SRC/coverflow.swift" "$SRC/dnd.swift"

echo "[2/3] Obj-C -> objects …"
for m in imagekit TenPointSix ZKSwizzle/ZKSwizzle; do
  clang -c -arch arm64e -mmacosx-version-min=15.0 -fobjc-arc -fmodules \
    -I"$SRC" -I"$SRC/ZKSwizzle" -I"$SRC/include" -I"$OUT" \
    "$SRC/$m.m" -o "$OUT/$(basename "$m").o"
done

echo "[3/3] link dylib (arm64e) …"
swiftc -emit-library -target "$TRIPLE" \
  "$OUT/coverflow.o" "$OUT/dnd.o" "$OUT/imagekit.o" "$OUT/TenPointSix.o" "$OUT/ZKSwizzle.o" \
  -framework Cocoa -framework QuartzCore \
  -Xlinker -install_name -Xlinker libTenPointSix.dylib \
  -o "$OUT/libTenPointSix.dylib"
codesign -f -s - "$OUT/libTenPointSix.dylib"

echo "done -> $OUT/libTenPointSix.dylib"
echo -n "  arch: "; lipo -archs "$OUT/libTenPointSix.dylib"
echo    "  non-system deps:"; otool -L "$OUT/libTenPointSix.dylib" | grep '@' | grep -vE '/usr/lib|/System|libTenPointSix.dylib' || echo "    (none — self-contained)"
