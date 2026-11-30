#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import <string.h>
#import <dirent.h>
#import <dlfcn.h>
#import <libproc.h>
#import <pwd.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import "tpsfinder.h"
#import "titlebar.h"
#import "growbox.h"

void docicons_install(void);
void docthumbs_install(void);

static const char kPanelService[] = "com.apple.appkit.xpc.openAndSavePanelService";

BOOL tps_skip_match(const char *buf, const char *bid, const char *module) {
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

const char *tps_client_id(void) {
    static char cid[256];
    static BOOL done;
    if (done) return cid[0] ? cid : NULL;
    done = YES;
    const char *h = getenv("TPS_SAVEPANEL_HARNESS");
    if (h) { strlcpy(cid, h, sizeof cid); return cid[0] ? cid : NULL; }
    pid_t (*rp)(pid_t) = (pid_t (*)(pid_t))dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    char path[PROC_PIDPATHINFO_MAXSIZE], *app = NULL;
    pid_t r = rp ? rp(getpid()) : -1;
    if (r <= 0 || proc_pidpath(r, path, sizeof path) <= 0) return NULL;
    for (char *s = strstr(path, ".app/"); s; s = strstr(s + 1, ".app/")) app = s;
    if (!app) return NULL;
    app[4] = 0;
    strlcpy(cid, [NSBundle bundleWithPath:@(path)].bundleIdentifier.UTF8String ?: "", sizeof cid);
    return cid[0] ? cid : NULL;
}

BOOL tps_skip(const char *module) {
    static char buf[4096];
    static BOOL loaded;
    if (!loaded) { loaded = YES; FILE *f = fopen("/tmp/tenpointsix.skip", "r"); if (f) { buf[fread(buf, 1, sizeof buf - 1, f)] = 0; fclose(f); } }
    if (!buf[0] || !module) return NO;
    const char *bid = NSBundle.mainBundle.bundleIdentifier.UTF8String ?: "", *client = strcmp(bid, kPanelService) ? NULL : tps_client_id();
    return tps_skip_match(buf, bid, module) || (client && tps_skip_match(buf, client, module));
}

BOOL tps_service_ok(void) {
    static int ok = -1;
    if (ok >= 0) return ok;
    ok = 1;
    Dl_info di = {0};
    struct stat ds;
    const char *home = getenv("HOME");
    if (!home || !*home) { struct passwd *pw = getpwuid(getuid()); home = pw ? pw->pw_dir : NULL; }
    if (!home || !dladdr((void *)tps_service_ok, &di) || !di.dli_fname || stat(di.dli_fname, &ds)) return ok;
    char dir[1024];
    snprintf(dir, sizeof dir, "%s/Library/Logs/DiagnosticReports", home);
    DIR *d = opendir(dir);
    if (!d) return ok;
    int n = 0;
    size_t pl = strlen(kPanelService);
    for (struct dirent *e; (e = readdir(d)); ) {
        size_t len = strlen(e->d_name);
        if (strncmp(e->d_name, kPanelService, pl) || e->d_name[pl] != '-' || len < pl + 5 || strcmp(e->d_name + len - 4, ".ips")) continue;
        char p[2048];
        struct stat s;
        snprintf(p, sizeof p, "%s/%s", dir, e->d_name);
        if (!stat(p, &s) && s.st_birthtimespec.tv_sec > MAX(ds.st_mtime, ds.st_ctime)) n++;
    }
    closedir(d);
    if (n < 2) return ok;
    ok = 0;
    FILE *l = fopen("/tmp/tenpointsix-debug.log", "a");
    if (l) { fprintf(l, "%ld crash-breaker: %d panel-service crash reports created after %s -> nothing installed in the panels (deploy or delete them to reset)\n", (long)time(NULL), n, di.dli_fname); fclose(l); }
    return ok;
}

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
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock"]) { stacks_install(); docicons_install(); docthumbs_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock.helper"]) { if (!tps_skip("dockmenu")) dockmenu_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.dock.extra"]) { docktiles_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.quicklook.QuickLookUIService"]) { if (!tps_skip("scrollers")) { growbox_scrollers_install(); qlpdf_install(); } if (!tps_skip("qlbuttons")) qlbuttons_install(); return; }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.appkit.xpc.openAndSavePanelService"]) {
                if (!tps_service_ok()) return;
                if (!tps_skip("savepanel")) savepanel_install();
                if (!tps_skip("scrollers")) growbox_scrollers_install();
                if (!tps_skip("docicons")) docicons_install();
                return;
            }
            if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Spotlight"]) { docicons_install(); return; }
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) {
                if ([NSBundle.mainBundle.bundlePath hasSuffix:@".app"] && ![NSBundle.mainBundle.infoDictionary[@"LSBackgroundOnly"] boolValue]) { if (!tps_skip("titlebar")) titlebar_install(); if (!tps_skip("growbox")) growbox_install(); }
                return;
            }
            if (!tps_crash_guard()) return;
            #define TPS_MODULE(m) do { if (!tps_skip(#m)) m##_install(); } while (0)
            TPS_MODULE(docicons);
            TPS_MODULE(docthumbs);
            TPS_MODULE(imagekit);
            TPS_MODULE(columnview);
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
            #undef TPS_MODULE
        } @catch (__unused NSException *e) {}
    }
}
