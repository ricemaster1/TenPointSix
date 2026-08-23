#!/bin/bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$HERE/TenPointSix"
ZK="$SRC/ZKSwizzle"
OUT="$HERE/build"
mkdir -p "$OUT"

echo "[1/2] clang -> single self-contained arm64e dylib (probe.m + ZKSwizzle.m) …"
clang -arch arm64e -mmacosx-version-min=15.0 -fobjc-arc -fmodules \
  -I"$ZK" -dynamiclib \
  "$SRC/probe.m" "$ZK/ZKSwizzle.m" \
  -framework Cocoa \
  -Xlinker -install_name -Xlinker libTenPointSix.dylib \
  -o "$OUT/libTenPointSix.dylib"

echo "[2/2] ad-hoc sign …"
codesign -f -s - "$OUT/libTenPointSix.dylib"

echo "done (RECON PROBE) -> $OUT/libTenPointSix.dylib"
echo -n "  arch: "; lipo -archs "$OUT/libTenPointSix.dylib"
echo    "  non-system deps:"; otool -L "$OUT/libTenPointSix.dylib" | grep '@' | grep -vE '/usr/lib|/System|libTenPointSix.dylib' || echo "    (none — self-contained)"
[ -f "$OUT/libTenPointSix.dylib.blacklist" ] && echo "  blacklist present (deploy.sh will copy it): $(wc -l < "$OUT/libTenPointSix.dylib.blacklist") lines" || echo "  WARNING: no blacklist in build/ — SecurityAgent not protected!"
