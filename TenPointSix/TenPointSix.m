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

static BOOL tps_os15(void) {
    char v[16] = "";
    size_t n = sizeof v;
    return !sysctlbyname("kern.osproductversion", v, &n, NULL, 0) && !strncmp(v, "15.", 3);
}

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

__attribute__((constructor))
static void tenpointsix_load(void) {
    @autoreleasepool {
        @try {
            if (access("/tmp/tenpointsix.off", F_OK) == 0 || !tps_os15()) return;
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.SystemProfiler"]) { aboutmac_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock"]) { stacks_install(); docicons_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock.extra"]) { docktiles_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Spotlight"]) { docicons_install(); return; }
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) {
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
