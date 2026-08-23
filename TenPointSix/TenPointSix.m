#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import "imagekit.h"

// ammonia injects this dylib into each spawned process; the constructor runs on load.
__attribute__((constructor))
static void tenpointsix_load(void) {
    @autoreleasepool {
        @try {
            // This runs in EVERY process ammonia injects into, during dyld init. Scope to Finder
            // FIRST and do nothing elsewhere — no logging, no allocation. NSLog here crashes
            // security-sensitive procs (SecurityAgent) at load.
            // Kill-switch FIRST, via pure C on a FIXED absolute path (NSHomeDirectory is unreliable
            // this early in dyld init — it resolved wrong and the switch was silently ignored):
            //   touch /tmp/tenpointsix.off && killall Finder   -> vanilla Finder
            if (access("/tmp/tenpointsix.off", F_OK) == 0) return;
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) return;

            imagekit_install();
        } @catch (__unused NSException *e) {}
    }
}
