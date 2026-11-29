#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import <string.h>
#import <sys/sysctl.h>
#import "tpsfinder.h"
#import "titlebar.h"
#import "growbox.h"

void docicons_install(void);
void docthumbs_install(void);

static BOOL tps_os15(void) {                                                  // release gate: macOS 15 only until each module is ported (26/27 need their own hook checks)
    char v[16] = "";
    size_t n = sizeof v;
    return !sysctlbyname("kern.osproductversion", v, &n, NULL, 0) && !strncmp(v, "15.", 3);
}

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
            if (access("/tmp/tenpointsix.off", F_OK) == 0 || !tps_os15()) return;
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.SystemProfiler"]) { aboutmac_install(); return; }   // About This Mac
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock"]) { stacks_install(); docicons_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock.extra"]) { docktiles_install(); return; }   // Calendar's tile plug-in runs here
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Spotlight"]) { docicons_install(); return; }    // SL's Spotlight menu                // Stacks (DOCKStack* live in the Dock itself)
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) {           // every other app: SL's lights, titlebar, scroll bar, grow box
                if ([NSBundle.mainBundle.bundlePath hasSuffix:@".app"] && ![NSBundle.mainBundle.infoDictionary[@"LSBackgroundOnly"] boolValue]) { titlebar_install(); growbox_install(); }
                return;
            }
            if (!tps_crash_guard()) return;
            docicons_install();
            docthumbs_install();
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
            connecting_install();
            connectto_install();
        } @catch (__unused NSException *e) {}
    }
}
