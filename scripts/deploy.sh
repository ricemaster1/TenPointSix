#!/bin/bash
set -euo pipefail
# Deploy the built tweak into the ammonia tweaks dir with a FRESH INODE. An in-place overwrite of a
# dylib that was already loaded leaves the kernel validating new bytes against the old cached
# code-signature -> "Invalid Page" SIGKILL at dlopen (in EVERY injected process). rm-then-cp gives a
# new inode = fresh validation. Run with sudo:  sudo scripts/deploy.sh
BUILD=/Users/ricer/sl-dock-tweak/TenPointSix/build
TWEAKS=/private/var/ammonia/core/tweaks
[ -f "$BUILD/libTenPointSix.dylib" ] || { echo "no build — run scripts/build.sh first"; exit 1; }
# Pre-flight: the dylib MUST dlopen cleanly in a non-Finder proc, or it crash-storms every injected
# process (incl. SecurityAgent -> auth lockout). Refuse to deploy if it fails.
"$(dirname "$0")/loadtest" "$BUILD/libTenPointSix.dylib" >/dev/null 2>&1 \
  || { echo "ABORT: dylib fails dlopen pre-flight — would crash injected processes"; exit 1; }
# blacklist (incl. SecurityAgent/authorizationhost) so a buggy tweak can never lock out GUI auth
[ -f "$BUILD/libTenPointSix.dylib.blacklist" ] && cp "$BUILD/libTenPointSix.dylib.blacklist" "$TWEAKS/libTenPointSix.dylib.blacklist"
# Atomic replace via rename(2): stage on the SAME filesystem, then mv over the target. XNU binds the
# cached code-signature to the vnode/inode (ubc_subr.c cs_blob_require panics on csb_vnode!=vp) and
# pins it for the vnode's life, so a NEW inode is the only swap the page-in validator accepts — the
# kernel itself prescribes "reboot or create a new file" (ubc_subr.c:5590). rename(2) beats rm+cp:
# new inode, atomic (no no-file window), and never opens the live inode for write, so a running Finder
# keeps faulting its OLD still-valid vnode cleanly and only the next launch picks up the new bytes.
# (Plain cp over the path is worst-case: keeps the inode AND opens-for-write -> stale hashes + CS_VALID
# invalidation.)  [grounded: finder-recon/xnu-grounding.md, Behavior 1]
cp "$BUILD/libTenPointSix.dylib" "$TWEAKS/.libTenPointSix.dylib.new"       # stage (same FS as target)
mv -f "$TWEAKS/.libTenPointSix.dylib.new" "$TWEAKS/libTenPointSix.dylib"   # atomic rename -> fresh inode
echo "deployed (atomic rename, fresh inode, pre-flight passed): $TWEAKS/libTenPointSix.dylib"
echo "now, as YOUR user (not sudo):   rm -f /tmp/tenpointsix.off && killall Finder"
echo "EMERGENCY kill-switch (vanilla Finder):   touch /tmp/tenpointsix.off && killall Finder"
