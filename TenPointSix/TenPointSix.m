#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import <string.h>
#import <sys/sysctl.h>
#import <sys/stat.h>
#import <pwd.h>
#import <os/lock.h>
#import "tpsfinder.h"
#import "titlebar.h"
#import "growbox.h"

void docicons_install(void);
void docthumbs_install(void);
void light_install(void);
void caret_install(void);

const char *tps_file(const char *name) {
    static struct { char *n, *p; } c[16];
    static int k;
    static char dir[PATH_MAX];
    static os_unfair_lock lk = OS_UNFAIR_LOCK_INIT;
    os_unfair_lock_lock(&lk);
    if (!dir[0]) {
        struct passwd *pw = getpwuid(getuid());
        snprintf(dir, sizeof dir, "%s/Library/Caches/TenPointSix", pw && pw->pw_dir ? pw->pw_dir : "");
        mkdir(dir, 0700);
    }
    const char *r = NULL;
    for (int i = 0; i < k && !r; i++) if (!strcmp(c[i].n, name)) r = c[i].p;
    if (!r && k < 16 && asprintf(&c[k].p, "%s/%s", dir, name) > 0) { c[k].n = strdup(name); r = c[k++].p; }
    os_unfair_lock_unlock(&lk);
    return r ? r : "/dev/null";
}

BOOL tps_skip(const char *module) {
    static char buf[4096];
    static BOOL loaded;
    if (!loaded) { loaded = YES; FILE *f = fopen(tps_file("tenpointsix.skip"), "r"); if (f) { buf[fread(buf, 1, sizeof buf - 1, f)] = 0; fclose(f); } }
    if (!buf[0] || !module) return NO;
    const char *bid = NSBundle.mainBundle.bundleIdentifier.UTF8String ?: "";
    char line[512];
    for (const char *p = buf; *p; ) {
        size_t full = strcspn(p, "\n"), n = full < sizeof line ? full : sizeof line - 1;
        memcpy(line, p, n); line[n] = 0; p += full; if (*p) p++;
        char *save = NULL, *app = strtok_r(line, " \t", &save);
        if (!app || (strcmp(app, "*") && strcmp(app, bid))) continue;
        for (char *m = strtok_r(NULL, " \t", &save); m; m = strtok_r(NULL, " \t", &save)) if (!strcmp(m, module) || !strcmp(m, "all")) return YES;
    }
    return NO;
}

static BOOL tps_os15(void) {                                                  // release gate: macOS 15 only until each module is ported (26/27 need their own hook checks)
    char v[16] = "";
    size_t n = sizeof v;
    return !sysctlbyname("kern.osproductversion", v, &n, NULL, 0) && !strncmp(v, "15.", 3);
}

#define TPS_MARK tps_file("tenpointsix.launch")
static const char *tps_guard_mark;
__attribute__((destructor)) static void tps_guard_exit(void) { if (tps_guard_mark) unlink(tps_guard_mark); }
BOOL tps_crash_guard(const char *mark, const char *kill, const char *name) {
    int strikes = 0;
    FILE *f = fopen(mark, "r");
    if (f) { if (fscanf(f, "%d", &strikes) != 1) strikes = 0; fclose(f); strikes++; }
    if (strikes >= 2) {
        unlink(mark);
        FILE *k = fopen(kill, "w"); if (k) fclose(k);
        FILE *l = fopen(tps_file("tenpointsix-debug.log"), "a");
        if (l) { fprintf(l, "%ld crash-guard: %s died twice right after loading -> %s\n", (long)time(NULL), name, kill); fclose(l); }
        return NO;
    }
    f = fopen(mark, "w");
    if (f) { fprintf(f, "%d\n", strikes); fclose(f); }
    tps_guard_mark = mark;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ unlink(mark); tps_guard_mark = NULL; });
    return YES;
}

// ammonia injects this into every spawned process; runs at dyld init. Kill-switch + Finder gate first,
// via pure C (no NSLog/alloc here - crashes SecurityAgent). touch /tmp/tenpointsix.off => vanilla Finder.
__attribute__((constructor))
static void tenpointsix_load(void) {
    @autoreleasepool {
        @try {
            if (access(tps_file("tenpointsix.off"), F_OK) == 0 || !tps_os15()) return;
            light_install();
            if (([NSBundle.mainBundle.bundlePath hasSuffix:@".app"] || [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.appkit.xpc.openAndSavePanelService"]) && !tps_skip("caret"))
                caret_install();                                                 // tpsmenubar.m: SL's text caret, every app and its Open/Save panels
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.SystemProfiler"]) { aboutmac_install(); return; }   // About This Mac
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock"]) {   // Stacks (DOCKStack* live in the Dock itself), their items' icons, SL's wait cursor (the Dock outlives every app)
                stacks_install(); docicons_install(); docthumbs_install(); if (!tps_skip("beachball")) beachball_install();
                if (tps_skip("dockbar")) NSLog(@"tpsdock: bar skipped (tenpointsix.skip)");
                else if (access(tps_file("tenpointsix.dock.off"), F_OK) == 0) NSLog(@"tpsdock: bar off: tenpointsix.dock.off");
                else if (tps_crash_guard(tps_file("tenpointsix.dock.launch"), tps_file("tenpointsix.dock.off"), "Dock")) bar_install();
                else NSLog(@"tpsdock: crash guard: the Dock died twice right after loading; bar off until tenpointsix.dock.off is removed");
                return;
            }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock.helper"]) { if (!tps_skip("dockmenu")) dockmenu_install(); return; }   // the Dock's menus pop from this XPC (the Dock links no AppKit)
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock.extra"]) { docktiles_install(); return; }   // Calendar's tile plug-in runs here
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.quicklook.QuickLookUIService"]) { if (!tps_skip("scrollers")) { growbox_scrollers_install(); qlpdf_install(); } if (!tps_skip("qlbuttons")) qlbuttons_install(); return; }   // remote previews (PDFs), their page buttons
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.appkit.xpc.openAndSavePanelService"]) {   // every app's Open/Save panels; only Finder's Save Search is restyled
                if (!tps_skip("savepanel")) savepanel_install();
                if (!tps_skip("docicons")) docicons_install();                       // SL's icons in every panel (Where:, sidebar), as Finder and Spotlight have them
                return;
            }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Spotlight"]) { docicons_install(); return; }    // SL's Spotlight menu
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.OSDUIHelper"]) { osd_install(); return; }   // the brightness/volume bezel; its sandbox can't read /tmp/tenpointsix.skip, so no tps_skip
            if (([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.NetAuthAgent"] || [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.ScreenSharing"]) && !tps_skip("netauth"))
                netauth_install();                                               // their password dialogs; then the app chrome below
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) {           // every other app: SL's lights, titlebar, scroll bar, grow box
                if ([NSBundle.mainBundle.bundlePath hasSuffix:@".app"] && ![NSBundle.mainBundle.infoDictionary[@"LSBackgroundOnly"] boolValue]) { if (!tps_skip("titlebar")) titlebar_install(); if (!tps_skip("growbox")) growbox_install(); }
                return;
            }
            if (!tps_crash_guard(TPS_MARK, tps_file("tenpointsix.off"), "Finder")) return;
            #define TPS_MODULE(m) do { if (!tps_skip(#m)) m##_install(); } while (0)
            TPS_MODULE(docicons);
            TPS_MODULE(docthumbs);
            TPS_MODULE(imagekit);
            TPS_MODULE(columnview);
            TPS_MODULE(dates);
            TPS_MODULE(titlebar);
            TPS_MODULE(growbox);
            TPS_MODULE(infowindow);
            TPS_MODULE(bottombar);
            TPS_MODULE(sidebar);
            TPS_MODULE(toolbar);
            TPS_MODULE(listview);
            TPS_MODULE(criteriasheet);
            TPS_MODULE(quicklook);
            TPS_MODULE(scopebar);
            TPS_MODULE(connecting);
            TPS_MODULE(connectto);
            TPS_MODULE(savesheet);
            TPS_MODULE(labels);
            #undef TPS_MODULE
        } @catch (__unused NSException *e) {}
    }
}
