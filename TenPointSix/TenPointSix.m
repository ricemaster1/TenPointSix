#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import "imagekit.h"

__attribute__((constructor))
static void tenpointsix_load(void) {
    @autoreleasepool {
        @try {
            if (access("/tmp/tenpointsix.off", F_OK) == 0) return;
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) return;

            imagekit_install();
        } @catch (__unused NSException *e) {}
    }
}
