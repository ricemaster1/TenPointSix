#import <Cocoa/Cocoa.h>
#import "imagekit.h"

__attribute__((constructor))
static void tenpointsix_load(void) {
    @autoreleasepool {
        @try {
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) return;
            NSString *off = [NSHomeDirectory() stringByAppendingPathComponent:@".tenpointsix.off"];
            if ([NSFileManager.defaultManager fileExistsAtPath:off]) return;

            imagekit_install();
        } @catch (__unused NSException *e) {}
    }
}
