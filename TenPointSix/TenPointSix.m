#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import "tpsfinder.h"
#import "titlebar.h"
#import "growbox.h"

void aboutmac_install(void);
void stacks_install(void);
void docicons_install(void);
void spotlight_install(void);

// Crash-loop breaker: a marker lives from load until Finder has survived 20 s. Finding it at load means the last
// Finder died young; the second such death in a row flips the kill-switch, so a bad build costs two crashes, not a
// relaunch loop. (deploy.sh clears the marker: a fresh build starts with no strikes.)
#define TPS_MARK "/tmp/tenpointsix.launch"
static BOOL tps_crash_guard(void) {
    int strikes = 0;
    FILE *f = fopen(TPS_MARK, "r");
    if (f) { if (fscanf(f, "%d", &strikes) != 1) strikes = 0; fclose(f); strikes++; }
    if (strikes >= 2) {
        unlink(TPS_MARK);
        FILE *k = fopen("/tmp/tenpointsix.off", "w"); if (k) fclose(k);
        FILE *l = fopen("/tmp/tenpointsix-debug.log", "a");
        if (l) { fprintf(l, "%ld crash-guard: Finder died twice right after loading -> kill-switch on\n", (long)time(NULL)); fclose(l); }
        return NO;
    }
    f = fopen(TPS_MARK, "w");
    if (f) { fprintf(f, "%d\n", strikes); fclose(f); }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ unlink(TPS_MARK); });
    return YES;
}

// ammonia injects this into every spawned process; runs at dyld init. Kill-switch + Finder gate first,
// via pure C (no NSLog/alloc here — crashes SecurityAgent). touch /tmp/tenpointsix.off => vanilla Finder.
__attribute__((constructor))
static void tenpointsix_load(void) {
    @autoreleasepool {
        @try {
            if (access("/tmp/tenpointsix.off", F_OK) == 0) return;
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.SystemProfiler"]) { aboutmac_install(); return; }   // About This Mac
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock"]) { stacks_install(); docicons_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Spotlight"]) { docicons_install(); spotlight_install(); return; }    // SL's Spotlight menu                // Stacks (DOCKStack* live in the Dock itself)
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) {           // every other app: SL's lights, titlebar, scroll bar, grow box
                if ([NSBundle.mainBundle.bundlePath hasSuffix:@".app"] && ![NSBundle.mainBundle.infoDictionary[@"LSBackgroundOnly"] boolValue]) { titlebar_install(); growbox_install(); }
                return;
            }
            if (!tps_crash_guard()) return;
            docicons_install();
            imagekit_install();
            columnview_install();
            titlebar_install();
            growbox_install();
            infowindow_install();
            bottombar_install();
            sidebar_install();
            toolbar_install();
            listview_install();
            quicklook_install();
            scopebar_install();
        } @catch (__unused NSException *e) {}
    }
}
