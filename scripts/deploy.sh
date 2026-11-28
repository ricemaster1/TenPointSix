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
rm -rf "$T/.TenPointSix.bundle.new" "$T/.TenPointSix.bundle.old"
cp -R TenPointSix.bundle "$T/.TenPointSix.bundle.new"
if [ -d "$T/TenPointSix.bundle" ]; then mv "$T/TenPointSix.bundle" "$T/.TenPointSix.bundle.old"; fi
mv "$T/.TenPointSix.bundle.new" "$T/TenPointSix.bundle"                                   # one rename: live Finder/Dock/Spotlight never see a half-copied bundle
rm -rf "$T/.TenPointSix.bundle.old"
M=build/libTenPointSixMenuBar.dylib                                 # the menu bar: every app (its own gate skips non-.app processes)
cp "$M" "$T/.libTenPointSixMenuBar.dylib.new"
mv -f "$T/.libTenPointSixMenuBar.dylib.new" "$T/libTenPointSixMenuBar.dylib"
cp libTenPointSix.dylib.blacklist "$T/libTenPointSixMenuBar.dylib.blacklist"
rm -f "$T/libTenPointSixMenuBar.dylib.allowlist"
echo "deployed. as your user: rm -f /tmp/tenpointsix.off && killall Finder Dock (apps pick it up on their next launch)"
