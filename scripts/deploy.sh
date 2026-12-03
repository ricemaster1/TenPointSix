#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
T=/private/var/ammonia/core/tweaks D=build/libTenPointSix.dylib
[ -f "$D" ] || { echo "run scripts/build.sh first"; exit 1; }
build/loadtest "$D" >/dev/null || { echo "abort: dylib fails the dlopen pre-flight"; exit 1; }

B=(libTenPointSix.dylib.blacklist); [ ! -f libTenPointSix.dylib.blacklist.local ] || B+=(libTenPointSix.dylib.blacklist.local)
awk 'NF && !seen[$0]++' "${B[@]}" > "$T/.libTenPointSix.dylib.blacklist.new"
mv -f "$T/.libTenPointSix.dylib.blacklist.new" "$T/libTenPointSix.dylib.blacklist"
C="$(eval echo "~${SUDO_USER:-$USER}")/Library/Caches/TenPointSix"
rm -f "$C/tenpointsix.launch"
cp "$D" "$T/.libTenPointSix.dylib.new"
mv -f "$T/.libTenPointSix.dylib.new" "$T/libTenPointSix.dylib"
rm -rf "$T/.TenPointSix.bundle.new" "$T/.TenPointSix.bundle.old"
cp -R TenPointSix.bundle "$T/.TenPointSix.bundle.new"
if [ -d "$T/TenPointSix.bundle" ]; then mv "$T/TenPointSix.bundle" "$T/.TenPointSix.bundle.old"; fi
mv "$T/.TenPointSix.bundle.new" "$T/TenPointSix.bundle"
rm -rf "$T/.TenPointSix.bundle.old"
rm -f "$T"/libTenPointSixMenuBar.dylib "$T"/libTenPointSixMenuBar.dylib.blacklist "$T"/libTenPointSixMenuBar.dylib.allowlist
echo "deployed. as your user: rm -f ~/Library/Caches/TenPointSix/tenpointsix.off && killall Finder Dock Spotlight ControlCenter (apps pick it up on their next launch)"
