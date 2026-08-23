#!/bin/bash
set -euo pipefail
BUILD="$(cd "$(dirname "$0")/.." && pwd)/build"
TWEAKS=/private/var/ammonia/core/tweaks
[ -f "$BUILD/libTenPointSix.dylib" ] || { echo "no build — run scripts/build.sh first"; exit 1; }
"$(dirname "$0")/loadtest" "$BUILD/libTenPointSix.dylib" >/dev/null 2>&1 \
  || { echo "ABORT: dylib fails dlopen pre-flight — would crash injected processes"; exit 1; }
[ -f "$BUILD/libTenPointSix.dylib.blacklist" ] && cp "$BUILD/libTenPointSix.dylib.blacklist" "$TWEAKS/libTenPointSix.dylib.blacklist"
cp "$BUILD/libTenPointSix.dylib" "$TWEAKS/.libTenPointSix.dylib.new"
mv -f "$TWEAKS/.libTenPointSix.dylib.new" "$TWEAKS/libTenPointSix.dylib"
echo "deployed (atomic rename, fresh inode, pre-flight passed): $TWEAKS/libTenPointSix.dylib"
echo "EMERGENCY kill-switch (vanilla Finder):   touch /tmp/tenpointsix.off && killall Finder"
