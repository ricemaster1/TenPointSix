
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import "ZKSwizzle.h"

#define FLOG "/tmp/tenpointsix-folder.log"
static void plog(const char *s) { FILE *f = fopen(FLOG, "a"); if (!f) return; fprintf(f, "%ld %s\n", (long)time(NULL), s ? s : "(null)"); fclose(f); }
static void plogf(NSString *s) { @try { plog(s ? s.UTF8String : "(null)"); } @catch (__unused NSException *e) {} }
static const char *clsname(id o) { return o ? class_getName(object_getClass(o)) : "(nil)"; }
static id msg0(id o, SEL s) { return ((id (*)(id, SEL))objc_msgSend)(o, s); }

static const void *kLastFolderKey = &kLastFolderKey;

static NSURL *url_via(id obj, SEL sel) {
    if (!obj || ![obj respondsToSelector:sel]) return nil;
    @try { id r = msg0(obj, sel); if ([r isKindOfClass:[NSURL class]]) return (NSURL *)r; }
    @catch (__unused NSException *e) {}
    return nil;
}
static void log_locationURL(id obj, const char *where) {
    NSURL *u = url_via(obj, @selector(locationURL));
    if (u) plogf([NSString stringWithFormat:@"    locationURL via %-20s (%s): %@  [isFileURL=%d]", where, clsname(obj), u.absoluteString, u.isFileURL]);
}
static void log_other_url(id obj, SEL sel, const char *selName) {
    NSURL *u = url_via(obj, sel);
    if (u) plogf([NSString stringWithFormat:@"    %s (%s): %@  [isFileURL=%d]", selName, clsname(obj), u.absoluteString, u.isFileURL]);
}

static NSString *scan_folder(NSViewController *vc, const char *tag) {
    NSView *v = nil; NSWindow *win = nil;
    @try { v = vc.view; win = v.window; } @catch (__unused NSException *e) {}
    plogf([NSString stringWithFormat:@"  FOLDER-SCAN [%s] vc=%p(%s) win=%p", tag, (void *)vc, clsname(vc), (void *)win]);
    @try { plogf([NSString stringWithFormat:@"    window.representedURL=%@  title=%@  representedFilename=%@",
          win.representedURL.absoluteString, win.title, win.representedFilename]); } @catch (__unused NSException *e) {}

    NSString *best = nil;
    @try {
        log_locationURL(vc, "galleryVC");
        if ([vc respondsToSelector:@selector(containerController)]) log_locationURL(msg0(vc, @selector(containerController)), "containerController");
        log_locationURL(win, "window");
        log_locationURL(win.windowController, "windowController");
        log_locationURL((id)win.delegate, "window.delegate");
        for (NSToolbarItem *it in win.toolbar.items) log_locationURL(it, "toolbarItem");
        for (NSTitlebarAccessoryViewController *ac in win.titlebarAccessoryViewControllers) { log_locationURL(ac, "titlebarAccVC"); log_locationURL(ac.view, "titlebarAccView"); }
        for (id o in @[ vc, win ?: (id)NSNull.null, win.windowController ?: (id)NSNull.null, (id)(win.delegate ?: (id)NSNull.null) ]) {
            if (o == (id)NSNull.null) continue;
            NSURL *u = url_via(o, @selector(locationURL));
            if (u.isFileURL) { best = u.absoluteString; break; }
        }
        if (!best) for (NSToolbarItem *it in win.toolbar.items) { NSURL *u = url_via(it, @selector(locationURL)); if (u.isFileURL) { best = u.absoluteString; break; } }
    } @catch (__unused NSException *e) { plog("    locationURL scan threw"); }

    @try {
        for (id o in @[ win ?: (id)NSNull.null, win.windowController ?: (id)NSNull.null, (id)(win.delegate ?: (id)NSNull.null) ]) {
            if (o == (id)NSNull.null) continue;
            log_other_url(o, @selector(directoryURL), "directoryURL");
            log_other_url(o, @selector(restorableStateRepresentedURL), "restorableStateRepresentedURL");
            log_other_url(o, @selector(presentedItemURL), "presentedItemURL");
            NSURL *d = url_via(o, @selector(directoryURL)); if (!best && d.isFileURL) best = d.absoluteString;
            NSURL *r = url_via(o, @selector(restorableStateRepresentedURL)); if (!best && r.isFileURL) best = r.absoluteString;
        }
    } @catch (__unused NSException *e) { plog("    other-url scan threw"); }

    plogf([NSString stringWithFormat:@"  => BEST file:// folder [%s]: %@", tag, best ?: @"(none found — widen candidates)"]);
    return best;
}

static void defer_scan(id vcid, const char *tag) {
    __weak id wvc = vcid;
    char *t = strdup(tag);
    dispatch_async(dispatch_get_main_queue(), ^{
        id vc = wvc;
        if (vc) { @try { scan_folder((NSViewController *)vc, t); } @catch (NSException *e) { plogf([NSString stringWithFormat:@"scan EXC %@", e.reason]); } }
        free(t);
    });
}
static void defer_scan_on_change(id vcid, const char *tag) {
    __weak id wvc = vcid;
    char *t = strdup(tag);
    dispatch_async(dispatch_get_main_queue(), ^{
        id vc = wvc;
        if (vc) @try {
            NSString *now = scan_folder((NSViewController *)vc, t);
            NSString *last = objc_getAssociatedObject(vc, kLastFolderKey);
            if (now && ![now isEqualToString:last ?: @""]) {
                plogf([NSString stringWithFormat:@"  *** NAV DETECTED on [%s]: %@ -> %@", t, last ?: @"(none)", now]);
                objc_setAssociatedObject(vc, kLastFolderKey, now, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        } @catch (NSException *e) { plogf([NSString stringWithFormat:@"scanchg EXC %@", e.reason]); }
        free(t);
    });
}

@interface TPSProbe_TGalleryCollectionViewController : NSObject @end
@implementation TPSProbe_TGalleryCollectionViewController

- (void)configureView {
    ZKOrig(void);
    @try { plogf([NSString stringWithFormat:@"HOOK configureView self=%p", (void *)self]); defer_scan(self, "configureView"); } @catch (__unused NSException *e) {}
}
- (void)updateLayoutController {
    ZKOrig(void);
    @try { defer_scan_on_change(self, "updateLayoutController"); } @catch (__unused NSException *e) {}
}
- (void)selectionChanged {
    ZKOrig(void);
    @try { plogf([NSString stringWithFormat:@"HOOK selectionChanged FIRED self=%p", (void *)self]); defer_scan(self, "selectionChanged"); } @catch (__unused NSException *e) {}
}
- (void)selectionIndexPathsChanged:(id)arg {
    ZKOrig(void, arg);
    @try { plogf([NSString stringWithFormat:@"HOOK selectionIndexPathsChanged: FIRED self=%p arg=%p(%s)", (void *)self, (void *)arg, clsname(arg)]); defer_scan(self, "selectionIndexPathsChanged:"); } @catch (__unused NSException *e) {}
}
- (void)aboutToTearDown {
    @try { plogf([NSString stringWithFormat:@"HOOK aboutToTearDown self=%p", (void *)self]); } @catch (__unused NSException *e) {}
    ZKOrig(void);
}

@end

static void probe_install(void) {
    if (!objc_getClass("TGalleryCollectionViewController")) return;
    ZKSwizzle(TPSProbe_TGalleryCollectionViewController, TGalleryCollectionViewController);
}

__attribute__((constructor))
static void probe_load(void) {
    @autoreleasepool {
        @try {
            if (access("/tmp/tenpointsix.off", F_OK) == 0) return;
            if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.finder"]) return;
            probe_install();
        } @catch (__unused NSException *e) {}
    }
}
