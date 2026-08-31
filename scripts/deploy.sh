#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
T=/private/var/ammonia/core/tweaks D=build/libTenPointSix.dylib
[ -f "$D" ] || { echo "run scripts/build.sh first"; exit 1; }
build/loadtest "$D" >/dev/null || { echo "abort: dylib fails the dlopen pre-flight"; exit 1; }

cp libTenPointSix.dylib.blacklist "$T/"
rm -f /tmp/tenpointsix.launch
cp "$D" "$T/.libTenPointSix.dylib.new"
mv -f "$T/.libTenPointSix.dylib.new" "$T/libTenPointSix.dylib"   # new inode: a loaded dylib can't be overwritten in place
rm -rf "$T/TenPointSix.bundle" && cp -R TenPointSix.bundle "$T/"
echo "deployed. as your user: rm -f /tmp/tenpointsix.off && killall Finder"
