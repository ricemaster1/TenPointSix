// TenPointSix: Finder's surfaces, in one file (the pieces meant to go global keep their own: titlebar.m, growbox.m, coverflow.swift).
// Sections in install order: imagekit (gallery), columnview, infowindow, bottombar, sidebar, toolbar, listview, quicklook, scopebar, then aboutmac (System Information), stacks + dockbar (the Dock) and osd (OSDUIHelper's bezel), each gated by its own process.

#import <Cocoa/Cocoa.h>

BOOL tps_skip(const char *module);          // TenPointSix.m: /tmp/tenpointsix.skip gates, used by several sections below
#import <objc/message.h>
#import <objc/runtime.h>
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import <dlfcn.h>
#import <ptrauth.h>
#import <mach-o/dyld.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreServices/CoreServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <IOKit/IOKitLib.h>
#import <sys/sysctl.h>
#import <libproc.h>
#import <notify.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "growbox.h"
#import "titlebar.h"
#import "tpsfinder.h"
const char *tps_file(const char *name);

#pragma mark - imagekit

static NSString *const kMountID = @"TPS.imagekit.coverflow";
static const void *kSigKey     = &kSigKey;
static const void *kPendingKey = &kPendingKey;
static const void *kSelOnlyKey = &kSelOnlyKey;
static const void *kSelKey     = &kSelKey;
static const void *kRefreshKey = &kRefreshKey;
static const void *kRetryKey   = &kRetryKey;

#define TPS_LOGPATH tps_file("tenpointsix-debug.log")
static void tps_log(const char *msg) { FILE *f = fopen(TPS_LOGPATH, "a"); if (!f) return; fprintf(f, "%ld %s\n", (long)time(NULL), msg ? msg : "(null)"); fclose(f); }
static void tps_logf(NSString *s) { @try { tps_log(s ? s.UTF8String : "(null)"); } @catch (__unused NSException *e) {} }

// Finder's insets change when the toolbar / path bar / status bar come and go: the carousel follows (no stale black bands).
// A weak link from the hidden host scroll view to its carousel, read in the host's setContentInsets: (no KVO lifetimes).
static char kInsetCarouselKey;
@interface TPSWeakBox : NSObject @property (weak) id obj; @end
@implementation TPSWeakBox @end
@interface TPS_NSScrollView_insets : NSScrollView @end
@implementation TPS_NSScrollView_insets
- (void)setContentInsets:(NSEdgeInsets)i {
    ZKOrig(void, i);
    NSView *car = [(TPSWeakBox *)objc_getAssociatedObject(self, &kInsetCarouselKey) obj];
    if (car) [TPSCarousel setContentInsetsTop:i.top bottom:i.bottom container:car];
}
@end

static NSView *tps_find_carousel(NSView *container) {
    for (NSView *s in container.subviews)
        if ([s.identifier isEqualToString:kMountID]) return s;
    return nil;
}

static void tps_select_urls(id vc, NSArray<NSURL *> *urls);
static NSIndexSet *tps_finder_selection_set(id vc);
static NSString *tps_selset_sig(NSIndexSet *sel);
static void tps_schedule(id vc, BOOL selectionOnly);
static NSUInteger tps_drop(id vc, NSInteger phase, id<NSDraggingInfo> info, NSURL *target);
static NSMenu *tps_context_menu(id vc, NSEvent *e, NSArray<NSURL *> *urls, BOOL background);
static void tps_node_action(id vc, NSInteger action, NSArray<NSURL *> *urls, NSUInteger mods);
static id<NSPasteboardWriting> tps_finder_writer(NSURL *u);

// hero preview (B): _galleryPreviewViewController.viewIfLoaded
// -view   poisons QL state
static NSView *tps_hero_view(id vc) {
    Class c = objc_getClass("TGalleryCollectionViewController");
    if (!c) return nil;
    Ivar iv = class_getInstanceVariable(c, "_galleryPreviewViewController");
    if (!iv) return nil;
    id hero = object_getIvar(vc, iv);
    if (!hero || ![hero respondsToSelector:@selector(viewIfLoaded)]) return nil;
    return [(NSViewController *)hero viewIfLoaded];
}

// idempotent mount + hide, re-asserted every layout pass; nil if the container isn't parented yet
static NSView *tps_reassert(id vc) {
    NSView *host = [(NSViewController *)vc view];           // A: TScrollView filmstrip
    NSView *container = host.superview;                    // persistent TUpdateLayerView gallery pane
    if (!host || !container) return nil;
    NSView *carousel = tps_find_carousel(container);
    if (!carousel) {
        carousel = [TPSCarousel makeView];
        if (!carousel) return nil;
        carousel.identifier = kMountID;
        carousel.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
    // re-bind every pass: carousel persists across switches but the VC is recreated (weak capture)
    __weak id wvc = vc;
    __weak NSView *wcar = carousel;
    [TPSCarousel setSelectionHandler:carousel handler:^(NSArray<NSURL *> *urls) {
        id v = wvc; NSView *car = wcar; if (!v || !car || !urls.count) return;
        @try {
            tps_select_urls(v, urls);
            objc_setAssociatedObject(car, kSelKey, tps_selset_sig(tps_finder_selection_set(v)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // echo-suppress
        } @catch (__unused NSException *e) {}
    }];
    [TPSCarousel setSelectionMovedHandler:carousel handler:^{
        id v = wvc; Class qp = objc_getClass("QLPreviewPanel");
        if (!v || !qp || ![v respondsToSelector:@selector(updatePreviewPanel)] || !((BOOL (*)(id, SEL))objc_msgSend)(qp, @selector(sharedPreviewPanelExists))) return;
        NSWindow *panel = ((id (*)(id, SEL))objc_msgSend)(qp, @selector(sharedPreviewPanel));
        if (!panel.isVisible) return;
        @try { ((void (*)(id, SEL))objc_msgSend)(v, @selector(updatePreviewPanel)); } @catch (__unused NSException *e) {}
    }];
    [TPSCarousel setHiddenToggleHandler:carousel handler:^{
        id v = wvc; if (!v) return;
        @try {
            Class ud = objc_getClass("TUserDefaults");
            if (ud && [ud respondsToSelector:@selector(toggleShowAllFilesWithoutWritingPref)])
                ((void (*)(Class, SEL))objc_msgSend)(ud, @selector(toggleShowAllFilesWithoutWritingPref));
            __weak id wv = v;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                id vv = wv; if (vv) @try { tps_schedule(vv, NO); } @catch (__unused NSException *e) {}
            });
        } @catch (__unused NSException *e) {}
    }];
    [TPSCarousel setFinderController:carousel controller:(NSResponder *)vc];   // native file ops: Finder's commands
    [TPSCarousel setDropHandler:carousel handler:^NSUInteger(NSInteger phase, id<NSDraggingInfo> info, NSURL *target) {
        id v = wvc; if (!v) return 0;
        @try { return tps_drop(v, phase, info, target); }
        @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"drop %ld EXC %@", (long)phase, e.reason]); return 0; }
    }];
    [TPSCarousel setContextMenuHandler:carousel handler:^NSMenu *(NSEvent *e, NSArray<NSURL *> *urls, BOOL background) {
        id v = wvc; if (!v) return nil;
        @try { return tps_context_menu(v, e, urls, background); }
        @catch (NSException *ex) { tps_logf([NSString stringWithFormat:@"menu EXC %@", ex.reason]); return nil; }
    }];
    [TPSCarousel setNodeActionHandler:carousel handler:^(NSInteger action, NSArray<NSURL *> *urls, NSUInteger mods) {
        id v = wvc; if (!v) return;
        @try { tps_node_action(v, action, urls, mods); }
        @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"node action %ld EXC %@", (long)action, e.reason]); }
    }];
    [TPSCarousel setFinderPasteboardWriterProvider:^id<NSPasteboardWriting>(NSURL *u) {
        @try { return tps_finder_writer(u); } @catch (__unused NSException *e) { return nil; }
    }];
    carousel.frame = container.bounds;
    [container addSubview:carousel positioned:NSWindowAbove relativeTo:nil];
    if ([host isKindOfClass:[NSScrollView class]]) {   // pass Finder's toolbar/path-bar insets through, and keep following them
        NSEdgeInsets ins = [(NSScrollView *)host contentInsets];
        [TPSCarousel setContentInsetsTop:ins.top bottom:ins.bottom container:carousel];
        TPSWeakBox *box = [TPSWeakBox new]; box.obj = carousel;
        objc_setAssociatedObject(host, &kInsetCarouselKey, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    host.hidden = YES;                                     // hide A
    NSView *hero = tps_hero_view(vc);
    if (hero) hero.hidden = YES;                           // hide B
    [TPSCarousel grabFocus:carousel];
    return carousel;
}

static void tps_teardown(id vc);
static void tps_teardown(id vc) {
    NSView *host = [(NSViewController *)vc view];
    NSView *container = host.superview;
    if (host) objc_setAssociatedObject(host, &kInsetCarouselKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (host) host.hidden = NO;
    NSView *hero = tps_hero_view(vc);
    if (hero) hero.hidden = NO;
    if (container) [tps_find_carousel(container) removeFromSuperview];
}

// current folder (window.representedURL is a placeholder on the gallery; use restorableStateRepresentedURL)
static NSURL *tps_current_folder(NSWindow *win) {
    id wc = win.windowController;
    if ([wc respondsToSelector:@selector(restorableStateRepresentedURL)]) {
        @try {
            id u = ((id (*)(id, SEL))objc_msgSend)(wc, @selector(restorableStateRepresentedURL));
            if ([u isKindOfClass:[NSURL class]] && [(NSURL *)u isFileURL]) return (NSURL *)u;
        } @catch (__unused NSException *e) {}
    }
    return nil;
}

// Finder node access. TFENode/TString are non-trivial C++ RAII types → ARM64 returns them via x8 sret;
// force it with a >16-byte return struct (a scalar cast was the old @0x14 crash).
typedef struct { void *ref; unsigned char _pad[16]; } TPSNodeRet;   // TFENode
typedef struct { void *ref; unsigned char _pad[16]; } TPSStrRet;    // TString
typedef struct { void **begin, **end, **cap; } TPSNodeVec;          // std::vector<TFENode>, 8-byte elements
struct TFENode { struct OpaqueNodeRef *ref; };   // hook params: encodes as Finder's r^{TFENode=^{OpaqueNodeRef}}

// TFENode = one refcounted OpaqueNodeRef*: Finder's ~TFENode is DesktopServicesPriv's NodeDisposeNodeRef and its copy
// constructor NodeCopyNodeRef (sub_100011018 / sub_100011060). A TFENode Finder returns by value is +1, the caller's.
static void (*tps_NodeCopyNodeRef)(void *);
static void (*tps_NodeDisposeNodeRef)(void *);
static BOOL tps_nodes_ok(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        tps_NodeCopyNodeRef = (void (*)(void *))dlsym(RTLD_DEFAULT, "NodeCopyNodeRef");
        tps_NodeDisposeNodeRef = (void (*)(void *))dlsym(RTLD_DEFAULT, "NodeDisposeNodeRef");
    });
    return tps_NodeCopyNodeRef && tps_NodeDisposeNodeRef;
}
static void tps_node_release(void *ref) { if (ref && tps_nodes_ok()) tps_NodeDisposeNodeRef(ref); }
static void *tps_node_retain(void *ref) { if (ref && tps_nodes_ok()) tps_NodeCopyNodeRef(ref); return ref; }

// file URL -> TFENode (+1). +[TGlobalWindowController nodeForUrl:] takes a const TString*, whose one field is the CFString.
static void *tps_node_for_url(NSURL *u) {
    Class gwc = objc_getClass("TGlobalWindowController");
    NSString *s = u.absoluteString;
    if (!s || !gwc || ![gwc respondsToSelector:@selector(nodeForUrl:)]) return NULL;
    struct { CFStringRef s; } ts = { (__bridge CFStringRef)s };
    TPSNodeRet r; memset(&r, 0, sizeof(r));
    @try { r = ((TPSNodeRet (*)(Class, SEL, const void *))objc_msgSend)(gwc, @selector(nodeForUrl:), &ts); }
    @catch (__unused NSException *e) { return NULL; }
    return r.ref;
}

// replace a Finder vector's contents with +1 copies of refs[0..n) (libc++'s operator new/delete are malloc/free)
static void tps_vec_assign(TPSNodeVec *v, void *const *refs, NSUInteger n) {
    for (void **p = v->begin; p && p < v->end; p++) tps_node_release(*p);
    v->end = v->begin;
    if ((NSUInteger)(v->cap - v->begin) < n) {
        free(v->begin);
        v->begin = v->end = v->cap = NULL;
        void **buf = (void **)malloc(n * sizeof(void *));
        if (!buf) return;
        v->begin = v->end = buf; v->cap = buf + n;
    }
    for (NSUInteger i = 0; i < n; i++) if (refs[i]) *v->end++ = tps_node_retain(refs[i]);
}
static void tps_vec_free(TPSNodeVec *v) { tps_vec_assign(v, NULL, 0); free(v->begin); v->begin = v->end = v->cap = NULL; }

// the overlay's selection as Finder nodes, cached per selection generation (Finder asks many times per event)
@interface TPSSelNodes : NSObject { @public NSInteger gen; NSUInteger n; void **refs; } @end
@implementation TPSSelNodes
- (void)dealloc { for (NSUInteger i = 0; i < n; i++) tps_node_release(refs[i]); free(refs); }
@end
static const void *kSelNodesKey = &kSelNodesKey;
static TPSSelNodes *tps_sel_nodes(NSView *car) {
    NSInteger gen = [TPSCarousel selectionGeneration:car];
    TPSSelNodes *c = objc_getAssociatedObject(car, kSelNodesKey);
    if (c && c->gen == gen) return c;
    NSArray<NSURL *> *urls = [TPSCarousel selectedURLs:car];
    c = [TPSSelNodes new];
    c->gen = gen;
    c->refs = (void **)calloc(urls.count ?: 1, sizeof(void *));
    for (NSURL *u in urls) { void *r = tps_node_for_url(u); if (r && c->refs) c->refs[c->n++] = r; }
    objc_setAssociatedObject(car, kSelNodesKey, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return c;
}

// the overlay mounted over this gallery VC, if any
static NSView *tps_mounted(id vc) {
    NSView *host = [(NSViewController *)vc viewIfLoaded];
    return host.superview ? tps_find_carousel(host.superview) : nil;
}

static inline TPSNodeRet tps_node_at(id vc, unsigned long long i) {
    return ((TPSNodeRet (*)(id, SEL, unsigned long long))objc_msgSend)(vc, @selector(nodeAtIndex:), i);
}
static unsigned long long tps_item_count(id vc) {
    if (![vc respondsToSelector:@selector(itemCount)]) return 0;
    return ((unsigned long long (*)(id, SEL))objc_msgSend)(vc, @selector(itemCount));
}
static NSURL *tps_url_for(TPSNodeRet *node) {
    Class gwc = objc_getClass("TGlobalWindowController");
    if (!gwc || ![gwc respondsToSelector:@selector(urlForNode:)]) return nil;
    TPSStrRet r = ((TPSStrRet (*)(Class, SEL, const void *))objc_msgSend)(gwc, @selector(urlForNode:), node);
    if (!r.ref) return nil;
    NSString *s = (__bridge_transfer NSString *)(CFStringRef)r.ref;
    if ([s hasPrefix:@"file:"]) return [NSURL URLWithString:s];
    if ([s hasPrefix:@"/"])     return [NSURL fileURLWithPath:s];
    return nil;
}

static NSIndexSet *tps_finder_selection_set(id vc) {
    if (![vc respondsToSelector:@selector(collectionView)]) return [NSIndexSet indexSet];
    @try {
        id cv = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(collectionView));
        if (![cv isKindOfClass:[NSCollectionView class]]) return [NSIndexSet indexSet];
        NSMutableIndexSet *s = [NSMutableIndexSet indexSet];
        for (NSIndexPath *ip in [(NSCollectionView *)cv selectionIndexPaths]) [s addIndex:(NSUInteger)[ip item]];
        return s;
    } @catch (__unused NSException *e) { return [NSIndexSet indexSet]; }
}
// "a,b,c," signature of a selection set (echo-suppression key)
static NSString *tps_selset_sig(NSIndexSet *sel) {
    if (!sel || sel.count == 0) return @"-";
    NSMutableString *m = [NSMutableString string];
    [sel enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { (void)stop; [m appendFormat:@"%lu,", (unsigned long)i]; }];
    return m;
}

// carousel -> Finder selection, by URL (the overlay's sort order isn't the gallery's). revealNodes:select: (not bare
// setSelectedNodes:) drives the path bar. nodes arg = const std::vector<TFENode>* {begin,end,cap}, 8-byte elements;
// Finder copies what it keeps.
static void tps_select_urls(id vc, NSArray<NSURL *> *urls) {
    if (!vc || urls.count == 0 || ![vc respondsToSelector:@selector(revealNodes:select:)] || !tps_nodes_ok()) return;
    void **buf = (void **)calloc(urls.count, sizeof(void *));
    if (!buf) return;
    NSUInteger k = 0;
    for (NSURL *u in urls) { void *r = tps_node_for_url(u); if (r) buf[k++] = r; }
    if (k == 0) { free(buf); return; }
    struct { void *begin, *end, *cap; } vec = { buf, buf + k, buf + k };
    @try {
        ((void (*)(id, SEL, const void *, BOOL))objc_msgSend)(vc, @selector(revealNodes:select:), &vec, YES);
    } @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"select: revealNodes EXC %@", e.reason]); }
    for (NSUInteger i = 0; i < k; i++) tps_node_release(buf[i]);
    free(buf);
}

// a browser VC's selection as file URLs (getSelectedNodes:upTo: fills a std::vector<TFENode>, +1 each)
NSArray<NSURL *> *tps_browser_selected_urls(id vc) {
    NSMutableArray<NSURL *> *out = [NSMutableArray array];
    if (!vc || ![vc respondsToSelector:@selector(getSelectedNodes:upTo:)] || !tps_nodes_ok()) return out;
    TPSNodeVec v = {0};
    @try {
        ((unsigned long long (*)(id, SEL, void *, unsigned long long))objc_msgSend)(vc, @selector(getSelectedNodes:upTo:), &v, 16);
        for (void **p = v.begin; p && p < v.end; p++) { NSURL *u = tps_url_for((TPSNodeRet *)p); if (u) [out addObject:u]; }
    } @catch (__unused NSException *e) {}
    tps_vec_free(&v);
    return out;
}

// one queued re-sync per carousel while a drag/fling holds Finder's live update back
static void tps_retry(id vc, NSView *car) {
    if ([objc_getAssociatedObject(car, kRetryKey) boolValue]) return;
    objc_setAssociatedObject(car, kRetryKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak id wvc = vc; __weak NSView *wcar = car;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSView *c = wcar; if (c) objc_setAssociatedObject(c, kRetryKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id v = wvc; if (v) @try { tps_schedule(v, NO); } @catch (__unused NSException *e) {}
    });
}

// mirror Finder's gallery nodes -> carousel; rebuild only when the folder^count signature changes
static void tps_sync(id vc, NSView *carousel, BOOL selectionOnly) {
    BOOL rebuilt = NO, kept = NO;
    if (!selectionOnly) {
        // the gallery's target node names what it shows: a real folder → its directory; a virtual container (search,
        // Recents) has no file URL → Finder's items. The window's URL only when there's no target node at all.
        NSURL *target = nil, *restorable = tps_current_folder(carousel.window);
        const void *t = NULL;
        @try {
            t = [vc respondsToSelector:@selector(target)] ? ((const void *(*)(id, SEL))objc_msgSend)(vc, @selector(target)) : NULL;
            if (t) target = tps_url_for((TPSNodeRet *)t);
        } @catch (__unused NSException *e) {}
        NSURL *folder = t ? target : restorable;
        NSNumber *isDir = nil;
        [folder getResourceValue:&isDir forKey:NSURLIsDirectoryKey error:NULL];
        if (!folder.isFileURL || !isDir.boolValue) folder = nil;
        BOOL hidden = NO;
        Class ud = objc_getClass("TUserDefaults");
        if (ud && [ud respondsToSelector:@selector(showAllFiles)]) hidden = ((BOOL (*)(Class, SEL))objc_msgSend)(ud, @selector(showAllFiles));
        unsigned long long count = 0;
        if (!folder) @try { count = tps_item_count(vc); } @catch (__unused NSException *e) {}
        NSString *sig = folder ? [NSString stringWithFormat:@"%@|%d", folder.path, hidden] : [NSString stringWithFormat:@"nodes|%llu|%d", count, hidden];
        NSString *old = objc_getAssociatedObject(carousel, kSigKey);
        if ([objc_getAssociatedObject(carousel, kRefreshKey) boolValue] || ![old isEqual:sig]) {
            // a live query update (All Images re-lists ~20k nodes) never lands mid-drag or mid-fling: after it
            if (!folder && [old hasPrefix:@"nodes|"] && [TPSCarousel isBusy:carousel]) { tps_retry(vc, carousel); return; }
            objc_setAssociatedObject(carousel, kRefreshKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            if (folder) [TPSCarousel loadFolder:carousel url:folder showHidden:hidden];
            else {
                NSMutableArray<NSURL *> *urls = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
                for (unsigned long long i = 0; i < count; i++) {
                    TPSNodeRet node; memset(&node, 0, sizeof(node));
                    NSURL *u = nil;
                    @try { node = tps_node_at(vc, i); u = tps_url_for(&node); } @catch (__unused NSException *e) {}
                    tps_node_release(node.ref);
                    if (u.isFileURL) [urls addObject:u];
                }
                kept = [TPSCarousel loadItems:carousel urls:urls];
            }
            tps_logf([NSString stringWithFormat:@"load: %@ %lu rows %.0f ms%@ (target %@, window %@)", folder ? folder.lastPathComponent : @"<finder items>",
                      (unsigned long)[TPSCarousel rootCount:carousel], (CFAbsoluteTimeGetCurrent() - t0) * 1000, kept ? @" refresh, selection kept" : @"",
                      target.path ?: target, restorable.path]);
            objc_setAssociatedObject(carousel, kSigKey, sig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            rebuilt = !kept;
        }
    }
    // Finder -> carousel selection; push only on change (signature) or rebuild, which also skips our own echo.
    // A kept refresh never: the carousel kept its selection and re-pushed it (Finder's may read empty or stale then).
    if (kept) return;
    NSIndexSet *fsel = tps_finder_selection_set(vc);
    NSString *sig = tps_selset_sig(fsel);
    NSString *lastSig = objc_getAssociatedObject(carousel, kSelKey);
    if (rebuilt || ![lastSig isEqualToString:sig]) {
        objc_setAssociatedObject(carousel, kSelKey, sig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSMutableArray<NSURL *> *urls = [NSMutableArray array];   // by URL: the overlay sorts on its own
        [fsel enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
            (void)stop;
            TPSNodeRet node; memset(&node, 0, sizeof(node));
            NSURL *u = nil;
            @try { node = tps_node_at(vc, (unsigned long long)i); u = tps_url_for(&node); } @catch (__unused NSException *e) {}
            tps_node_release(node.ref);
            if (u) [urls addObject:u];
        }];
        [TPSCarousel setSelectedURLs:carousel urls:urls active:urls.firstObject];   // none = keep ours, else the top item
    }
}

static void tps_mount_pass(id vc, int tries);
// one deferred mount+sync per runloop turn (the VC's view isn't parented synchronously in the hooks),
// coalesced per VC; also lands after Finder's layout pass (no surgery inside a constraint critical section)
static void tps_schedule(id vc, BOOL selectionOnly) {
    if ([objc_getAssociatedObject(vc, kPendingKey) boolValue]) {
        if (!selectionOnly) objc_setAssociatedObject(vc, kSelOnlyKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;                                                // already queued this turn - merged
    }
    objc_setAssociatedObject(vc, kPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(vc, kSelOnlyKey, @(selectionOnly), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak id wvc = vc;
    dispatch_async(dispatch_get_main_queue(), ^{ tps_mount_pass(wvc, 0); });
}
static void tps_mount_pass(id vc, int tries) {
    if (!vc) return;
    BOOL selOnly = [objc_getAssociatedObject(vc, kSelOnlyKey) boolValue];
    objc_setAssociatedObject(vc, kPendingKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSView *carousel = nil;
    @try { carousel = tps_reassert(vc); if (carousel) tps_sync(vc, carousel, selOnly); } @catch (__unused NSException *e) {}
    if (carousel) { if (tries) tps_logf([NSString stringWithFormat:@"mount: after %d extra passes", tries]); return; }
    if (tries < 20) {
        __weak id wvc = vc;
        dispatch_async(dispatch_get_main_queue(), ^{ tps_mount_pass(wvc, tries + 1); });
    } else {
        [(NSViewController *)vc viewIfLoaded].hidden = NO;   // never leave Finder's gallery hidden with nothing over it
        tps_log("mount: gave up after 20 passes, stock gallery shown");
    }
}

// Finder's own drop, the lifecycle its TCollectionView drives: begin TDragAndDrop (= TBaseBrowserViewController's
// draggingEntered:dropTargetView:; the gallery override would also pop its hidden filmstrip's title popover), aim it
// with validateDrop:…dropTargetNode: (→ updateDropOnTarget:altTarget:…, Finder answers copy/move/none), perform with
// receiveDrop: (→ performDrop: progress, Replace?, undo), endDrop. Phases = TPSDropPhase: 0 enter, 1 update,
// 2 perform, 3 exit, 4 end. Target nil = the window's own folder ([vc target]).
static void *sDropRef;              // the aimed subfolder's node while a drag is over the list (+1)
static NSURL *sDropURL;
static void tps_drop_aim(NSURL *u) {
    if (u == sDropURL || [u isEqual:sDropURL]) return;
    tps_node_release(sDropRef); sDropRef = NULL;
    sDropURL = u;
    if (u) sDropRef = tps_node_for_url(u);
}
static NSUInteger tps_drop(id vc, NSInteger phase, id<NSDraggingInfo> info, NSURL *target) {
    Class dnd = objc_getClass("TDragAndDrop");
    if (!dnd || !tps_nodes_ok()) return 0;
    switch (phase) {
        case 0:
            return ((NSUInteger (*)(Class, SEL, id))objc_msgSend)(dnd, @selector(beginDropWithDraggingInfo:), info);
        case 1: {
            tps_drop_aim(target);
            const void *node = target ? (sDropRef ? (const void *)&sDropRef : NULL)
                                      : ((const void *(*)(id, SEL))objc_msgSend)(vc, @selector(target));
            if (!node) return 0;
            __unsafe_unretained id ip = nil; long long dop = 0; BOOL accepts = NO;   // NSCollectionViewDropOn
            return ((NSUInteger (*)(id, SEL, id, void *, long long *, const void *, BOOL *))objc_msgSend)(vc,
                @selector(validateDrop:proposedIndexPath:dropOperation:dropTargetNode:outDropTargetNodeAcceptsDrop:),
                info, (void *)&ip, &dop, node, &accepts);
        }
        case 2: {
            if (!((BOOL (*)(Class, SEL))objc_msgSend)(dnd, @selector(isDropInProgress))) return 0;
            void *op = ((void *(*)(Class, SEL))objc_msgSend)(dnd, @selector(currentDropOperation));
            BOOL ok = ((BOOL (*)(id, SEL, void *, id))objc_msgSend)(vc, @selector(receiveDrop:draggingInfo:), op, info);
            tps_logf([NSString stringWithFormat:@"drop: receiveDrop -> %d", ok]);
            return ok ? 1 : 0;
        }
        case 3: case 4:
            tps_drop_aim(nil);
            ((void (*)(Class, SEL))objc_msgSend)(dnd, @selector(endDrop));
            return 0;
    }
    return 0;
}

// Finder's own context menu, configured as TListViewController's menuNeedsUpdate: does it (the clicked items, or the
// folder itself for empty space) against Finder's real browser view, so the view-specific items are the gallery's.
// Its NSMenu delegate is the VC, whose menuWillOpen: is empty, so the configuration stands.
static char kTPSMenuKey;                                  // ours: the gallery VC must not rebuild it (menu:prepareForLocation:inView:)
static NSMenu *tps_context_menu(id vc, NSEvent *e, NSArray<NSURL *> *urls, BOOL background) {
    Class cm = objc_getClass("TContextMenu");
    NSView *bv = [vc respondsToSelector:@selector(browserView)] ? ((id (*)(id, SEL))objc_msgSend)(vc, @selector(browserView)) : nil;
    if (!cm || !bv || !tps_nodes_ok() || bv.window.attachedSheet) return nil;
    if (!((BOOL (*)(Class, SEL, id))objc_msgSend)(cm, @selector(allowContextualMenuForEvent:), e)) return nil;
    NSMenu *menu = ((id (*)(Class, SEL, id))objc_msgSend)(cm, @selector(contextMenuWithDelegate:), vc);
    TPSNodeVec vec = {0};
    if (background || urls.count == 0) {
        void *const *t = ((void *const *(*)(id, SEL))objc_msgSend)(vc, @selector(target));
        if (t) tps_vec_assign(&vec, t, 1);
        background = YES;
    } else {
        void **refs = (void **)calloc(urls.count, sizeof(void *));
        NSUInteger n = 0;
        for (NSURL *u in urls) { void *r = tps_node_for_url(u); if (r && refs) refs[n++] = r; }
        if (refs) tps_vec_assign(&vec, refs, n);
        for (NSUInteger i = 0; i < n; i++) tps_node_release(refs[i]);
        free(refs);
    }
    if (vec.begin == vec.end) { tps_vec_free(&vec); return nil; }
    ((void (*)(id, SEL, id, id, BOOL, id, const void *))objc_msgSend)(menu,
        @selector(configureFromMenuNeedsUpdate:clickedView:container:event:selectedNodes:), vc, bv, background, e, &vec);
    tps_vec_free(&vec);
    objc_setAssociatedObject(menu, &kTPSMenuKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return menu;
}

// Finder's node actions for the overlay. open = Finder's double-click (openSelectedNodes:modifiers:allowTabs: - ⌘ new
// window/tab, ⌥ closes this one, apps launch, docs open); trash = handleMoveToTrashOrPutBackCommand: (a drag dropped
// on the Dock's Trash; skipped for anything already gone); spring = springNode: (Finder springs the folder open).
// Actions = TPSNodeAction: 0 open, 1 trash, 2 spring.
static void tps_node_action(id vc, NSInteger action, NSArray<NSURL *> *urls, NSUInteger mods) {
    if (!tps_nodes_ok() || urls.count == 0) return;
    void **refs = (void **)calloc(urls.count, sizeof(void *));
    if (!refs) return;
    NSUInteger n = 0;
    for (NSURL *u in urls) {
        if (action == 1 && ![u checkResourceIsReachableAndReturnError:NULL]) continue;
        void *r = tps_node_for_url(u); if (r) refs[n++] = r;
    }
    TPSNodeVec vec = {0};
    tps_vec_assign(&vec, refs, n);
    for (NSUInteger i = 0; i < n; i++) tps_node_release(refs[i]);
    free(refs);
    if (vec.begin != vec.end) switch (action) {
        case 0: ((void (*)(id, SEL, const void *, NSUInteger, BOOL))objc_msgSend)(vc, @selector(openSelectedNodes:modifiers:allowTabs:), &vec, mods, YES); break;
        case 1: ((void (*)(id, SEL, const void *))objc_msgSend)(vc, @selector(handleMoveToTrashOrPutBackCommand:), &vec); break;
        case 2: ((void (*)(id, SEL, const void *))objc_msgSend)(vc, @selector(springNode:), vec.begin); break;
    }
    tps_vec_free(&vec);
}

// Finder's own drag pasteboard writer for a file: exactly what a drag out of a Finder window carries
@interface NSObject (TPSFinderNodeWriter)
- (id)initWithNode:(const void *)node;   // -[TFENodePasteboardItem initWithNode:] (copies the node)
@end
static id<NSPasteboardWriting> tps_finder_writer(NSURL *u) {
    Class w = objc_getClass("TFENodePBWriterForDrag");
    if (!w || ![w instancesRespondToSelector:@selector(initWithNode:)] || !tps_nodes_ok()) return nil;
    void *ref = tps_node_for_url(u);
    if (!ref) return nil;
    id writer = [[w alloc] initWithNode:&ref];
    tps_node_release(ref);
    return writer;
}

// Hooks: ZKSwizzle'd onto the base TGalleryCollectionViewController (KVO subclass inherits).
@interface TPS_TGalleryCollectionViewController : NSObject @end
@implementation TPS_TGalleryCollectionViewController
// Hook signatures match Finder's type encodings exactly (ZKSwizzle skips a mismatch rather than swizzling it).
// Never use ZKIgnoreTypes: its classIgnoresTypes messages a fake metaclass instance → PAC crash on arm64e at load.

// Every selection read in Finder (commands, validation, Quick Look, Get Info, context menus) ends in these two:
// answer with what the overlay shows selected, nested rows included (the flat gallery can't hold those).
- (unsigned long long)getSelectedNodesFromView:(void *)nodes upTo:(unsigned long long)max {
    NSView *car = (NSThread.isMainThread && nodes && tps_nodes_ok()) ? tps_mounted(self) : nil;
    if (!car) return ZKOrig(unsigned long long, nodes, max);
    @try {
        TPSSelNodes *s = tps_sel_nodes(car);
        tps_vec_assign((TPSNodeVec *)nodes, s->refs, (NSUInteger)MIN((unsigned long long)s->n, max));
        return s->n;
    } @catch (__unused NSException *e) { return ZKOrig(unsigned long long, nodes, max); }
}

- (unsigned long long)getSelectedNodes:(void *)nodes upTo:(unsigned long long)max {
    if (NSThread.isMainThread && nodes && tps_nodes_ok() && tps_mounted(self))
        return ((unsigned long long (*)(id, SEL, void *, unsigned long long))objc_msgSend)(self, @selector(getSelectedNodesFromView:upTo:), nodes, max);
    return ZKOrig(unsigned long long, nodes, max);
}

- (void)menu:(id)m prepareForLocation:(CGPoint)p inView:(id)v {
    if (objc_getAssociatedObject(m, &kTPSMenuKey) && tps_mounted(self)) return;
    ZKOrig(void, m, p, v);
}

- (unsigned long long)selectedNodesCount {
    NSView *car = (NSThread.isMainThread && tps_nodes_ok()) ? tps_mounted(self) : nil;
    if (!car) return ZKOrig(unsigned long long);
    @try { return tps_sel_nodes(car)->n; } @catch (__unused NSException *e) { return ZKOrig(unsigned long long); }
}

// Finder starts editing a name (Return / Rename, New Folder, New Folder with Selection) in its hidden gallery: show
// SL's field in the overlay instead and hand the result to Finder's own rename; renameOp carries New Folder's undo
// group. Never fall through to the hidden editor while mounted: invisible, yet it would take the keyboard.
- (BOOL)startEditingWithNode:(const struct TFENode *)node renameOp:(id)op afterDelay:(BOOL)delay {
    NSView *car = tps_nodes_ok() ? tps_mounted(self) : nil;
    if (!car) return ZKOrig(BOOL, node, op, delay);
    void *ref = node ? (void *)node->ref : NULL;
    NSURL *u = nil;
    @try { if (ref) u = tps_url_for((TPSNodeRet *)node); } @catch (__unused NSException *e) {}
    if (!u) { tps_log("rename: no URL for node"); return NO; }
    @try { tps_sync(self, car, NO); } @catch (__unused NSException *e) {}   // a brand-new folder may not be listed yet
    NSString *orig = [NSFileManager.defaultManager displayNameAtPath:u.path];
    tps_node_retain(ref);
    __weak id wself = self;
    BOOL shown = [TPSCarousel beginRename:car url:u end:^(NSString *name) {
        id v = wself;
        NSString *final = name ?: (op ? orig : nil);   // Esc keeps the name; New Folder's op still needs closing
        if (v && final.length) {
            void *r = ref;
            @try { ((void (*)(id, SEL, const void *, id, id))objc_msgSend)(v, @selector(titleOfNode:didChangeTo:renameOp:), &r, final, op); }
            @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"rename EXC %@", e.reason]); }
        }
        tps_node_release(ref);
    }];
    if (!shown) { tps_node_release(ref); tps_logf([NSString stringWithFormat:@"rename: no row for %@", u.path]); }
    return shown;
}

- (void)configureView {
    ZKOrig(void);
    @try {   // the preview column off on entry (TPS_TBrowserContainerController keeps it off in Gallery)
        id cc = ((id (*)(id, SEL))objc_msgSend)(self, @selector(containerController));
        if ([cc respondsToSelector:@selector(configurePreviewPane:animated:)])
            ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(cc, @selector(configurePreviewPane:animated:), NO, NO);
    } @catch (__unused NSException *e) {}
    @try {
        [(NSViewController *)self viewIfLoaded].hidden = YES;
        tps_hero_view(self).hidden = YES;
        tps_schedule(self, NO);
    } @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"configureView EXC %@ — %@", e.name, e.reason]); }
}

- (void)updateLayoutController {   // also the in-place-nav trigger
    ZKOrig(void);
    @try { tps_schedule(self, NO); } @catch (__unused NSException *e) {}
}

- (void)aboutToTearDown {
    @try { tps_teardown(self); } @catch (__unused NSException *e) {}
    ZKOrig(void);
}

- (void)selectionChanged {
    ZKOrig(void);
    @try { tps_schedule(self, YES); } @catch (__unused NSException *e) {}
}

@end

// SL's Cover Flow has no preview column. Every route to Gallery's ('glyv') ends in the window's container: View ▸
// Show Preview / ⇧⌘P (cmdTogglePreviewPane: → configurePreviewPane:animated:), the gallery's own setter, window
// setup. Keep it collapsed and the menu item dimmed (validateTogglePreviewPane: asks canShowPreviewPane). Finder's
// saved setting is untouched, so the stock gallery (kill-switch) gets its preview back.
static BOOL tps_is_gallery(id container) {
    @try { return ((unsigned int (*)(id, SEL))objc_msgSend)(container, @selector(viewStyle)) == 'glyv'; }
    @catch (__unused NSException *e) { return NO; }
}
@interface TPS_TBrowserContainerController : NSObject @end
@implementation TPS_TBrowserContainerController
- (void)configurePreviewPane:(BOOL)show animated:(BOOL)animated { ZKOrig(void, show && !tps_is_gallery(self), animated); }
- (BOOL)canShowPreviewPane { return !tps_is_gallery(self) && ZKOrig(BOOL); }
@end

// SL's sidebar scrolls with the same Aqua scroller as the list
@interface TPS_TSidebarScrollView : NSScrollView @end
@implementation TPS_TSidebarScrollView
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (self.window) [TPSCarousel adoptLegacyScrollers:self];
}
@end

// Finder's items changed (insert/remove/resort, or the first population): in Finder-items mode (Trash, Recents,
// search - no directory to watch) rebuild from them. Added onto the gallery class with Finder's own runtime type
// encoding (the C++ change struct isn't in any header), calling the inherited implementation through.
static IMP tps_items_orig[2];
static void tps_items_changed(id self, SEL _cmd, const void *change, int k) {
    if (tps_items_orig[k]) ((void (*)(id, SEL, const void *))tps_items_orig[k])(self, _cmd, change);
    @try {
        NSView *car = tps_mounted(self);
        if (car && [objc_getAssociatedObject(car, kSigKey) hasPrefix:@"nodes|"]) {
            objc_setAssociatedObject(car, kRefreshKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            tps_schedule(self, NO);
        }
    } @catch (__unused NSException *e) {}
}
static void tps_items_did_change(id self, SEL _cmd, const void *c) { tps_items_changed(self, _cmd, c, 0); }
static void tps_source_changed(id self, SEL _cmd, const void *c) { tps_items_changed(self, _cmd, c, 1); }
static BOOL tps_hook_inherited(Class cls, SEL sel, IMP imp, IMP *orig) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    *orig = method_getImplementation(m);
    if (class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) return YES;   // inherited: our override calls the base
    *orig = method_setImplementation(class_getInstanceMethod(cls, sel), imp);    // the gallery's own: replace, keep orig
    return YES;
}

// gated install (constructor calls this after the kill-switch + bundle gate)
void imagekit_install(void) {
    Class cls = objc_getClass("TGalleryCollectionViewController");
    if (!cls) return;
    BOOL ok = ZKSwizzle(TPS_TGalleryCollectionViewController, TGalleryCollectionViewController);
    tps_log(ok ? "install: ZKSwizzle OK" : "install: ZKSwizzle FAILED");
    if (objc_getClass("TBrowserContainerController"))
        tps_log(ZKSwizzle(TPS_TBrowserContainerController, TBrowserContainerController)
                ? "install: container ZKSwizzle OK" : "install: container ZKSwizzle FAILED");
    BOOL items = tps_hook_inherited(cls, @selector(dataSourceItemsDidChange:), (IMP)tps_items_did_change, &tps_items_orig[0]);
    BOOL source = tps_hook_inherited(cls, @selector(dataSourceChanged:), (IMP)tps_source_changed, &tps_items_orig[1]);
    tps_logf([NSString stringWithFormat:@"install: items-changed hooks %d/%d", items, source]);
    if (objc_getClass("TSidebarScrollView"))
        tps_log(ZKSwizzle(TPS_TSidebarScrollView, TSidebarScrollView) ? "install: sidebar ZKSwizzle OK" : "install: sidebar ZKSwizzle FAILED");
        tps_log(ZKSwizzle(TPS_NSScrollView_insets, NSScrollView) ? "install: carousel insets follow OK" : "install: carousel insets follow FAILED");
}

#pragma mark - columnview

static void cv_log(NSString *s) {
    FILE *f = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static const CGFloat kColRow = 18, kColBand = 17;   // SL: 18-pt pitch, 17-pt selection band
static const CGFloat kFinderWidth = 245, kWidth = 205;   // column widths: Finder's default → SL's (190 rows + 15 gutter)
static const CGFloat kPanelWidth = 186;                  // SL's nav browser (NSNavBrowserDelegate setWidth:186)
static BOOL cv_service;                                  // the panel service: FinderKit's FI_ twins, Finder's save panel only
static BOOL sp_fwin(NSView *v);
static void sp_search_changed(NSView *slice);
#define CV_OFF(v) (cv_service && !sp_fwin(v))
static NSColor *cv_rgb(unsigned c) { return [NSColor colorWithSRGBRed:(c >> 16) / 255.0 green:((c >> 8) & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; }
static id lv_kv(id o, NSString *k);                         // labels (list + column): see the list-view section
static NSInteger lv_row_label(NSTableRowView *rv);
static void lv_draw_label(NSView *v, NSRect r, NSInteger label, CGFloat radius);

static NSFont *cv_font(void) {
    static NSFont *f;
    if (!f) f = [NSFont fontWithName:@"LucidaGrande" size:12] ?: [NSFont systemFontOfSize:12];
    return f;
}

// the panel's selection band and label: a subview over the row's bounds, as AppKit's own pill is (overriding drawSelectionInRect:
// there would move every app's panel rows to drawing in the row's layer)
static void cv_label(NSTableRowView *row, BOOL sel);
@interface TPSCVBand : NSView @end
@implementation TPSCVBand
- (BOOL)isFlipped { return self.superview.isFlipped; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    NSTableRowView *row = (NSTableRowView *)self.superview;
    if (row.selected) { [cv_rgb(row.emphasized ? 0x3875d7 : 0xd4d4d4) setFill]; NSRectFill(NSMakeRect(0, row.isFlipped ? 0 : NSHeight(self.bounds) - kColBand, NSWidth(self.bounds), kColBand)); }
    cv_label(row, row.selected);
}
@end
static void cv_band(NSTableRowView *row) {
    TPSCVBand *b = nil;
    for (NSView *v in row.subviews) if ([v isKindOfClass:TPSCVBand.class]) b = (TPSCVBand *)v;
    if (!row.selected && lv_row_label(row) < 1) { b.hidden = YES; return; }
    static int seen;                                     // the live service's emphasis is unproven: the first selection, the first emphasized one
    if (row.selected && seen < (row.emphasized ? 2 : 1)) { seen = row.emphasized ? 2 : 1; cv_log([NSString stringWithFormat:@"savepanel: browser selection emph %d key %d", row.emphasized, row.window.isKeyWindow]); }
    if (!b) { b = [TPSCVBand new]; [row addSubview:b positioned:NSWindowBelow relativeTo:nil]; }
    b.frame = row.bounds;
    b.hidden = NO;
    b.needsDisplay = YES;
}
// SL's settled selected arrow (sl-vm-column-open-folders_2026-12-01_16-18 704,182; 0 = its #3875d7 band). The bundle's
// column-arrow-selected.png is the hollow frame SL shows for an instant after the click
static const unsigned kColArrowSel[7][7] = {
    {0xc9d9f4, 0x5e8fde}, {0xffffff, 0xfefefe, 0xb7cdf0, 0x5086dc}, {0xffffff, 0xffffff, 0xffffff, 0xfafbfe, 0xa6c1ed, 0x467fd9},
    {0xffffff, 0xffffff, 0xffffff, 0xffffff, 0xffffff, 0xe9f0fa, 0x5085db}, {0xffffff, 0xffffff, 0xffffff, 0xfbfcfe, 0xabc5ee, 0x4980da},
    {0xffffff, 0xfefefe, 0xbacff1, 0x5387dc}, {0xc9daf4, 0x5f90de}};
static NSImage *cv_sel_arrow(void) {
    static NSImage *im;
    if (!im) im = [NSImage imageWithSize:NSMakeSize(7, 7) flipped:YES drawingHandler:^BOOL(NSRect r) {
        for (int y = 0; y < 7; y++) for (int x = 0; x < 7; x++) if (kColArrowSel[y][x]) { [cv_rgb(kColArrowSel[y][x]) setFill]; NSRectFill(NSMakeRect(x, y, 1, 1)); }
        return YES;
    }];
    return im;
}
// a row's frame in SL's layout: icon at x6, name from x27, branch arrow 4 pt from the right edge, 5 pt down
// (the panel's NSNavBrowserCell: icon x4, name x24, arrow 2 from the edge, 6 under its cell top = 5 under our row's)
static void cv_style_row(NSTableRowView *row) {
    CGFloat w = row.bounds.size.width, in = cv_service ? 4 : 6, rr = cv_service ? 9 : 13, ar = cv_service ? 2 : 4, ay = 5;
    BOOL flip = row.isFlipped;
    for (NSView *v in row.subviews) {
        if ([v isKindOfClass:NSTableCellView.class]) {
            v.frame = NSMakeRect(in, 0, MAX(0, w - in - rr), kColRow);
        } else if ([v isKindOfClass:NSImageView.class]) {
            NSImageView *iv = (NSImageView *)v;
            iv.image = row.selected && row.emphasized ? cv_sel_arrow() : [TPSCarousel pixelArt:row.selected ? @"column-arrow-selected-gray" : @"column-arrow"];
            CGFloat a = lv_row_label(row) > 0 ? 0 : 1;          // over a label cv_label paints it
            if (iv.alphaValue != a) iv.alphaValue = a;
            iv.imageScaling = NSImageScaleNone;
            iv.frame = NSMakeRect(w - ar - 7, flip ? ay : kColRow - ay - 7, 7, 7);
        } else if (v.class == NSView.class) {
            v.hidden = YES;                                // Sequoia's rounded selection pill
        }
    }
    if (cv_service) cv_band(row);
}

@interface TPS_TColumnView : NSBrowser @end
@implementation TPS_TColumnView
- (void)setRowHeight:(CGFloat)h {
    if (CV_OFF(self)) return ZKOrig(void, h);
    @try { ZKOrig(void, kColRow); } @catch (__unused NSException *e) { ZKOrig(void, h); }   // matrix-delegate browsers refuse
}
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window || CV_OFF(self)) return;
    @try {
        if (self.rowHeight != kColRow) [self setRowHeight:kColRow];
        if (cv_service)                                  // FinderKit sizes column 0 before the panel window, where the gate can't tell
            for (NSInteger c = 0; c <= self.lastColumn; c++) if ([self widthOfColumn:c] == kFinderWidth) [self setWidth:kPanelWidth ofColumn:c];
    } @catch (__unused NSException *e) {}
    for (NSView *v in self.subviews)                     // the browser's own scroll view: SL's horizontal scroller
        if ([v isKindOfClass:NSScrollView.class]) [TPSCarousel adoptLegacyScrollers:(NSScrollView *)v];
}
@end

// rows: Finder sizes them through the browser's per-row delegate (overriding NSBrowser.rowHeight) → SL's 18.
// Finder's default column width becomes SL's; a width the user dragged to stays
static void lv_log(NSString *s);                            // SL's opened folder (list + column): see the list-view section
static void lv_mark(id cell, const struct TFENode *node);
static void lv_apply(id cell);
static void lv_apply_all(NSView *root);

@interface TPS_TColumnViewController : NSObject @end
@implementation TPS_TColumnViewController
static double cv_finderRow;                              // Finder's normal row height (text/icon size dependent)
- (double)rowHeightForVariableIconAndText { cv_finderRow = ZKOrig(double); return CV_OFF([(NSViewController *)self viewIfLoaded]) ? cv_finderRow : kColRow; }
- (double)browser:(NSBrowser *)b heightOfRow:(long long)row inColumn:(long long)col {
    double h = ZKOrig(double, b, row, col);
    return !CV_OFF(b) && (h == cv_finderRow || h == kColRow) ? kColRow : h;    // group headers keep theirs
}
- (double)preferredColumnWidth {
    double w = ZKOrig(double);
    return w == kFinderWidth && !CV_OFF([(NSViewController *)self viewIfLoaded]) ? (cv_service ? kPanelWidth : kWidth) : w;
}
- (double)browser:(NSBrowser *)b shouldSizeColumn:(long long)c forUserResize:(BOOL)user toWidth:(double)w {
    double r = ZKOrig(double, b, c, user, w);
    return !user && r == kFinderWidth && !CV_OFF(b) ? (cv_service ? kPanelWidth : kWidth) : r;
}
// SL's open folder on the path: the cell remembers the node's verdict here, and every column is swept whenever the
// selection moves (opening a column makes its parent's folder open, and the old path shut)
- (void)updateColumnCellView:(id)cell browserTableView:(id)tv masterLayoutGuide:(id)guide node:(const struct TFENode *)node row:(long long)row {
    ZKOrig(void, cell, tv, guide, node, row);
    if (cv_service) return;                              // the nav browser has no open folder
    static int n; if (n++ < 4) lv_log(@"openfolder: column updateCell hook fired");
    lv_mark(cell, node);
    lv_apply(cell);
}
@end

static BOOL cv_ours(NSScrollView *s);
@interface TPS_TBrowserTableView : NSTableView @end
@implementation TPS_TBrowserTableView
- (void)setStyle:(NSTableViewStyle)s { ZKOrig(void, CV_OFF(self) ? s : NSTableViewStylePlain); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window) return;
    if (CV_OFF(self)) {
        static int n; if (cv_ours(self.enclosingScrollView) && n++ < 4) cv_log(@"savepanel: our browser column in another panel");
        return;
    }
    if (self.style != NSTableViewStylePlain) self.style = NSTableViewStylePlain;
    if (self.enclosingScrollView) [TPSCarousel adoptBrowserColumnScroller:self.enclosingScrollView];
}
@end

// each column's scroll view: SL's resize corner (gradient + `||` grip) where AppKit draws its button, no divider line.
// Only Finder's columns (they carry our scroller).
static BOOL cv_ours(NSScrollView *s) {
    static Class sc;
    if (!sc) sc = NSClassFromString(@"_TtC11TenPointSix17TPSLegacyScroller");
    return sc && [s.verticalScroller isKindOfClass:sc];
}
// the preview column (SL's pane is its document) has no resize button in Sequoia: lay it out like the list columns -
// scroller between the content insets, SL's corner right under it
static BOOL cv_preview_column(NSScrollView *s) {
    static Class pc;
    if (!pc) pc = NSClassFromString(@"_TtC11TenPointSix16TPSColumnPreview");
    return pc && [s.documentView isKindOfClass:pc];
}
// on the same line as the list columns' corners (Finder's insets for this column vary with the window height)
static NSRect cv_preview_corner(NSScrollView *s) {
    NSRect b = s.bounds;
    for (NSView *v in s.superview.subviews) {
        if (v == s || ![NSStringFromClass(v.class) isEqualToString:@"_NSBrowserColumnView"]) continue;
        NSRect r = ((NSRect (*)(id, SEL))objc_msgSend)(v, @selector(columnResizeButtonRect));
        if (!NSIsEmptyRect(r)) { r = [s convertRect:r fromView:v]; return NSMakeRect(NSMaxX(b) - 15, NSMinY(r), 15, NSHeight(r)); }
    }
    NSEdgeInsets in = s.contentInsets;                     // no list column yet: just above the bottom bars
    return NSMakeRect(NSMaxX(b) - 15, s.isFlipped ? NSMaxY(b) - in.bottom - 15 : in.bottom, 15, 15);
}
@interface TPS__NSBrowserColumnView : NSScrollView @end
@implementation TPS__NSBrowserColumnView
- (BOOL)_drawsColumnDividerLine { return cv_ours(self) ? NO : ZKOrig(BOOL); }
// SL's pane owns the preview column: Finder's own preview view is put away as it is added and before every layout, so it
// never gets a frame on screen (that flash was the pane "blinking")
- (void)didAddSubview:(NSView *)v {
    ZKOrig(void, v);
    if (![TPSCarousel hideFindersPreviewIn:self]) return;
    static int n; if (n++ < 6) cv_log([NSString stringWithFormat:@"preview: hid Finder's %s as it was added", object_getClassName(v)]);
}
- (void)layout {
    ZKOrig(void);
    if (![TPSCarousel hideFindersPreviewIn:self]) return;
    static int n; if (n++ < 6) cv_log(@"preview: hid Finder's view at layout");
}
- (void)tile {
    ZKOrig(void);
    if (!cv_ours(self) || !cv_preview_column(self)) return;
    NSRect b = self.bounds, c = cv_preview_corner(self); NSEdgeInsets in = self.contentInsets;
    NSRect f = self.isFlipped ? NSMakeRect(NSMaxX(b) - 15, in.top, 15, MAX(0, NSMinY(c) - in.top))
                              : NSMakeRect(NSMaxX(b) - 15, NSMaxY(c), 15, MAX(0, NSMaxY(b) - in.top - NSMaxY(c)));
    if (!NSEqualRects(self.verticalScroller.frame, f)) self.verticalScroller.frame = f;
    static BOOL logged;
    if (!logged) { logged = YES; cv_log([NSString stringWithFormat:@"preview column %@ insets %.0f/%.0f scroller %@ corner %@",
        NSStringFromRect(self.frame), in.top, in.bottom, NSStringFromRect(f), NSStringFromRect(cv_preview_corner(self))]); }
}
- (void)drawRect:(NSRect)r {
    ZKOrig(void, r);
    if (!cv_ours(self)) return;
    NSRect b = ((NSRect (*)(id, SEL))objc_msgSend)(self, @selector(columnResizeButtonRect));
    if (NSIsEmptyRect(b) && cv_preview_column(self)) b = cv_preview_corner(self);
    if (NSIsEmptyRect(b)) return;
    NSDictionary *nearest = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [NSGraphicsContext.currentContext setImageInterpolation:NSImageInterpolationNone];
    [[TPSCarousel pixelArt:@"column-gutter"] drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nearest];
    NSRect c = NSMakeRect(NSMinX(b), self.isFlipped ? NSMaxY(b) - 15 : NSMinY(b), 15, 15);
    [[TPSCarousel pixelArt:@"column-corner"] drawInRect:c fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nearest];
    [NSColor.whiteColor setFill];                          // below it plain column (AppKit's button left a 1-pt gray line there)
    NSRectFill(self.isFlipped ? NSMakeRect(NSMinX(b), NSMaxY(b), 15, MAX(0, NSMaxY(self.bounds) - NSMaxY(b)))
                              : NSMakeRect(NSMinX(b), NSMinY(self.bounds), 15, MAX(0, NSMinY(b) - NSMinY(self.bounds))));
}
@end

static BOOL cv_art_px(NSString *name, uint8_t px[7][7][4]) {   // a 7x7 arrow's sRGB pixels, top row first
    if ([name isEqualToString:@"column-arrow-selected"]) {
        for (int y = 0; y < 7; y++) for (int x = 0; x < 7; x++) {
            unsigned c = kColArrowSel[y][x];
            px[y][x][0] = c >> 16; px[y][x][1] = (c >> 8) & 255; px[y][x][2] = c & 255; px[y][x][3] = c ? 255 : 0;
        }
        return YES;
    }
    CGImageRef im = [[TPSCarousel art:name] CGImageForProposedRect:NULL context:nil hints:nil];
    if (!im || CGImageGetWidth(im) != 7 || CGImageGetHeight(im) != 7) return NO;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, 7, 7, 8, 28, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return NO;
    CGContextDrawImage(c, CGRectMake(0, 0, 7, 7), im);
    CGContextRelease(c);
    return YES;
}
// SL draws its branch arrow over the label; ours are VM crops with their edges blended on the row (white, the band): un-blended point by
// point with a one-ink arrow's coverage - the selected one's own (white on #3875d7), else the inactive one's (#515151 filled on #d4d4d4)
static void cv_arrow(NSTableRowView *row, NSRect f, NSString *name, unsigned bg) {
    static uint8_t masks[2][7][7][4];
    static int have[2];
    BOOL act = [name isEqualToString:@"column-arrow-selected"];
    uint8_t (*mask)[7][4] = masks[act], p[7][7][4];
    CGFloat mb = act ? 0x38 : 0xd4, mi = act ? 0xff : 0x51;
    if (!have[act]) have[act] = cv_art_px(act ? @"column-arrow-selected" : @"column-arrow-selected-gray", mask) ? 1 : -1;
    if (have[act] < 0 || !cv_art_px(name, p)) return;
    CGFloat b[3] = {(bg >> 16) / 255.0, ((bg >> 8) & 255) / 255.0, (bg & 255) / 255.0};
    for (int y = 0; y < 7; y++) for (int x = 0; x < 7; x++) {
        CGFloat a = mask[y][x][3] ? MAX(0, MIN(1, (mb - mask[y][x][0]) / (mb - mi))) : 0, g[3];
        if (a <= 0 || !p[y][x][3]) continue;
        for (int k = 0; k < 3; k++) g[k] = MAX(0, MIN(1, (p[y][x][k] / 255.0 - (1 - a) * b[k]) / a));
        [[NSColor colorWithSRGBRed:g[0] green:g[1] blue:g[2] alpha:a] setFill];
        NSRectFillUsingOperation(NSMakeRect(NSMinX(f) + x, row.isFlipped ? NSMinY(f) + y : NSMaxY(f) - y - 1, 1, 1), NSCompositingOperationSourceOver);
    }
}
// SL -[TColumnViewController drawLabel:frame:selected:] 0x1001f563d on the row (w x h): from 16 + 8 to 1 short of the end, h - 1 tall;
// selected, a 17-pt disc inset 1 at w - 17 (behind the branch arrow) instead. The panel's names sit 3 pt left of Finder's: so does the label
static void cv_label(NSTableRowView *row, BOOL sel) {
    NSInteger label = lv_row_label(row);
    if (label < 1 || label > 7) return;
    NSRect b = row.bounds;
    CGFloat w = NSWidth(b), h = MIN(kColRow, NSHeight(b)) - 1, d = MIN(h, 17), y = row.isFlipped ? 0 : NSHeight(b) - h, x = cv_service ? 21 : 24;
    NSRect r = sel ? NSInsetRect(NSMakeRect(w - d, y + (h - d) / 2, d, d), 1, 1) : NSMakeRect(x, y, w - x - 1, h);
    for (NSView *v in row.subviews)                      // the panel's arrow is 2 from the end, not 4: the disc centred on it as SL Finder's (1 left of its box's centre), within the row
        if (sel && cv_service && [v isKindOfClass:NSImageView.class]) {
            CGFloat cx = NSMidX(v.frame) - 1, e = MIN(NSWidth(r), 2 * (w - cx));
            r = NSMakeRect(cx - e / 2, NSMidY(r) - e / 2, e, e);
        }
    lv_draw_label(row, r, label, NSHeight(r) / 2);
    for (NSView *v in row.subviews)
        if ([v isKindOfClass:NSImageView.class])
            cv_arrow(row, v.frame, !sel ? @"column-arrow" : row.emphasized ? @"column-arrow-selected" : @"column-arrow-selected-gray", !sel ? 0xffffff : row.emphasized ? 0x3875d7 : 0xd4d4d4);
}
@interface TPS_TColumnRowView : NSTableRowView @end
@implementation TPS_TColumnRowView
- (void)drawSelectionInRect:(NSRect)r {
    [cv_rgb(self.emphasized ? 0x3875d7 : 0xd4d4d4) setFill];
    NSRect b = self.bounds;
    NSRectFill(NSMakeRect(0, self.isFlipped ? 0 : b.size.height - kColBand, b.size.width, kColBand));
    cv_label(self, YES);
}
- (void)drawBackgroundInRect:(NSRect)r { ZKOrig(void, r); if (!self.selected) cv_label(self, NO); }
- (void)didAddSubview:(NSView *)v { ZKOrig(void, v); if ([v isKindOfClass:NSTableCellView.class]) self.needsDisplay = YES; }   // a reused row's label
- (void)layout { ZKOrig(void); cv_style_row(self); }
- (void)setSelected:(BOOL)s { ZKOrig(void, s); cv_style_row(self); }
- (void)setEmphasized:(BOOL)e { ZKOrig(void, e); cv_style_row(self); }
@end

// a cell's badges (Finder's cloud status / download buttons on File Provider items) sit right of the name: room kept for them
static CGFloat tps_badge_room(NSView *cell, NSView *title, CGFloat x) {
    CGFloat room = 0, W = NSWidth(cell.bounds);
    for (NSView *v in cell.subviews)
        if (v != title && !v.hidden && v.alphaValue > 0 && NSWidth(v.frame) > 0 && NSMinX(v.frame) > x + 20) room = MAX(room, W - NSMinX(v.frame) + 2);
    return room;
}
@interface TPS_TColumnCellView : NSTableCellView @end
@implementation TPS_TColumnCellView
- (void)layout {
    ZKOrig(void);
    if (CV_OFF(self)) return;
    BOOL flip = self.isFlipped;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, tx = cv_service ? 20 : 21, ty = cv_service ? 0 : 1;   // the panel's cell starts 1 above our row: icon and baseline 1 up
    static Class fki;
    if (!fki && cv_service) fki = objc_getClass("FI_TBasicImageView");   // FinderKit's icon is no NSImageView
    NSView *icon = self.imageView ?: nil;
    for (NSView *v in self.subviews) if (!icon && ([v isKindOfClass:NSImageView.class] || (fki && [v isKindOfClass:fki])) && NSMinX(v.frame) < 20) icon = v;   // the file's icon only
    if (icon) icon.frame = NSMakeRect(0, flip ? 0 : h - 16, 16, 16);
    NSView *dots = lv_kv(self, @"tagsImageView");
    if ([dots isKindOfClass:NSView.class] && dots.alphaValue > 0) dots.alphaValue = 0;   // SL: the row's label, no tag dots
    for (NSView *v in self.subviews) if ([v isKindOfClass:NSTextField.class]) {
        NSTextField *t = (NSTextField *)v;
        if (t.font != cv_font()) t.font = cv_font();
        t.frame = NSMakeRect(tx, flip ? ty : h - ty - 16, MAX(0, w - tx - tps_badge_room(self, t, tx)), 16);
    }
    lv_apply(self);                                      // SL's opened folder on this column's selected folder
}
@end

// the preview column: SL's pane (columnview.swift) over Finder's, showing the column view's selected item. Only in
// column view - the same controller drives the ⇧⌘P preview pane elsewhere, which SL didn't have.
// the preview column: SL's pane (columnview.swift) becomes the column's document, showing the column view's selected
// item. Only in column view - the same controller drives the ⇧⌘P preview pane elsewhere, which SL didn't have. Once the
// pane replaces Finder's view, that view is out of the hierarchy, so the column and browser are remembered (weakly).
@interface CVPreviewLink : NSObject
@property (weak) NSScrollView *column;
@property (weak) NSBrowser *browser;
@end
@implementation CVPreviewLink @end
static const void *kPreviewLink = &kPreviewLink;

static void cv_preview_refresh(NSViewController *c) {
    @try {
        if (![c respondsToSelector:@selector(inColumnView)] || !((BOOL (*)(id, SEL))objc_msgSend)(c, @selector(inColumnView))) return;
        CVPreviewLink *link = objc_getAssociatedObject(c, kPreviewLink);
        if (!link) { link = [CVPreviewLink new]; objc_setAssociatedObject(c, kPreviewLink, link, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        NSView *host = c.viewIfLoaded;
        if (host.window) {                                   // Finder's view is (back) in a column: learn which
            Class tcv = objc_getClass("TColumnView");
            for (NSView *p = host.superview; p; p = p.superview) {
                if ([NSStringFromClass(p.class) isEqualToString:@"_NSBrowserColumnView"]) link.column = (NSScrollView *)p;
                if (tcv && [p isKindOfClass:tcv]) { link.browser = (NSBrowser *)p; break; }
            }
        }
        NSScrollView *col = link.column; NSBrowser *b = link.browser;
        if (!col || !b) return;
        __weak id wvc = b.delegate;
        NSURL *u = tps_browser_selected_urls(b.delegate).firstObject;
        [TPSCarousel columnPreview:col show:u moreInfo:^{
            id v = wvc; if (v) [NSApp sendAction:NSSelectorFromString(@"cmdShowStaticInfo:") to:v from:nil];   // Finder's Get Info
        }];
    } @catch (NSException *e) { cv_log([NSString stringWithFormat:@"preview EXC %@", e.reason]); }
}
// …and Finder sometimes takes the column's document view back outright (that is the pane "reverting to Sequoia's"):
// ours goes straight back in, its view hidden
static BOOL cv_restoring;
@interface TPS_NSScrollView_colprev : NSScrollView @end
@implementation TPS_NSScrollView_colprev
- (void)setDocumentView:(NSView *)v {
    NSView *old = self.documentView;
    if (!v && [TPSCarousel isColumnPreview:old]) {              // Finder clears the preview column on every update: taking our pane
        static int n;                                           // out and putting it back IS the blink - so the nil never lands
        if (n++ < 6) cv_log(@"preview: ignored Finder's nil document (SL's pane stays)");
        return;
    }
    ZKOrig(void, v);
    if (cv_restoring || v == old || ![TPSCarousel isColumnPreview:old] || [TPSCarousel isColumnPreview:v]) return;
    cv_log([NSString stringWithFormat:@"preview: Finder re-took the column (%s) — SL's pane back", object_getClassName(v)]);
    cv_restoring = YES;
    [self setDocumentView:old];
    cv_restoring = NO;
    if ([v isKindOfClass:NSView.class]) v.hidden = YES;
}
@end

@interface TPS_TColumnPreviewController : NSViewController @end
@implementation TPS_TColumnPreviewController
- (void)configureView { ZKOrig(void); cv_preview_refresh(self); }
@end
// -setTargetInfoNodes: takes a C++ node vector (no header has its type): added with Finder's runtime encoding
static IMP cv_targets_orig;
static void cv_targets_changed(id self, SEL _cmd, const void *nodes) {
    if (cv_targets_orig) ((void (*)(id, SEL, const void *))cv_targets_orig)(self, _cmd, nodes);
    cv_preview_refresh(self);
    __weak id ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{ id s = ws; if (s) cv_preview_refresh(s); });   // once it's in the browser
}

void columnview_install(void) {
    Class pc = objc_getClass("TColumnPreviewController");
    Method tm = pc ? class_getInstanceMethod(pc, @selector(setTargetInfoNodes:)) : NULL;
    if (tm) cv_targets_orig = method_setImplementation(tm, (IMP)cv_targets_changed);
    SEL ss = NSSelectorFromString(@"shouldShowScrollBarsForVisibleHeight:");
    Method sm = pc ? class_getInstanceMethod(pc, ss) : NULL;
    if (sm) {                                              // column view: always (SL's slot, idle gradient, corner)
        IMP orig = method_getImplementation(sm);
        method_setImplementation(sm, imp_implementationWithBlock(^BOOL(id me, double h) {
            BOOL col = [me respondsToSelector:@selector(inColumnView)] && ((BOOL (*)(id, SEL))objc_msgSend)(me, @selector(inColumnView));
            return col || ((BOOL (*)(id, SEL, double))orig)(me, ss, h);
        }));
    }
    struct { const char *name; BOOL ok; } r[] = {
        {"TColumnView", objc_getClass("TColumnView") && ZKSwizzle(TPS_TColumnView, TColumnView)},
        {"TBrowserTableView", objc_getClass("TBrowserTableView") && ZKSwizzle(TPS_TBrowserTableView, TBrowserTableView)},
        {"TColumnRowView", objc_getClass("TColumnRowView") && ZKSwizzle(TPS_TColumnRowView, TColumnRowView)},
        {"TColumnCellView", objc_getClass("TColumnCellView") && ZKSwizzle(TPS_TColumnCellView, TColumnCellView)},
        {"_NSBrowserColumnView", objc_getClass("_NSBrowserColumnView") && ZKSwizzle(TPS__NSBrowserColumnView, _NSBrowserColumnView)},
        {"TColumnViewController", objc_getClass("TColumnViewController") && ZKSwizzle(TPS_TColumnViewController, TColumnViewController)},
        {"TColumnPreviewController", pc && tm && ZKSwizzle(TPS_TColumnPreviewController, TColumnPreviewController)},
        {"NSScrollView-colprev", ZKSwizzle(TPS_NSScrollView_colprev, NSScrollView)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: column view"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    cv_log(m);
}

#pragma mark - dates

// SL's date strings (UString::TAsRelative*DateTime, SL Finder 0x1001874cc): the date alone in the formatter's style, a space, the short
// time; Today/Yesterday take ", " (SL's "Today, ^0"). The locale's order stays, Sequoia's glue goes ("7 Dec 2026 at 8:32 pm").
static NSString *dt_slt(NSString *t, NSDateFormatter *f) {          // SL's time: AM/PM in capitals, plain spaces (Lucida has no U+202F)
    for (NSString *x in @[f.AMSymbol ?: @"", f.PMSymbol ?: @""]) if (x.length) t = [t stringByReplacingOccurrencesOfString:x withString:x.uppercaseString];
    return [[t stringByReplacingOccurrencesOfString:@"\u202F" withString:@" "] stringByReplacingOccurrencesOfString:@"\u00A0" withString:@" "];
}
static NSDateFormatter *dt_twin(NSDateFormatter *f, NSDateFormatterStyle ds, NSDateFormatterStyle ts, BOOL rel) {
    static NSDateFormatter *tw[50];
    NSDateFormatter *__strong *t = &tw[(ds * 5 + ts) * 2 + rel];
    if (!*t) { *t = [NSDateFormatter new]; (*t).dateStyle = ds; (*t).timeStyle = ts; (*t).doesRelativeDateFormatting = rel; }
    if (![(*t).locale isEqual:f.locale]) (*t).locale = f.locale;
    if (![(*t).timeZone isEqual:f.timeZone]) (*t).timeZone = f.timeZone;
    if (![(*t).calendar isEqual:f.calendar]) (*t).calendar = f.calendar;
    return *t;
}
static NSString *dt_sl(NSDateFormatter *f, NSDate *d, NSString *s) {
    NSDateFormatterStyle ds = f.dateStyle, ts = f.timeStyle;
    if (ts == NSDateFormatterNoStyle || ds > 4 || ts > 4) return s;
    NSDateFormatter *tf = dt_twin(f, NSDateFormatterNoStyle, ts, NO);
    NSString *t = [tf stringFromDate:d], *day = ds ? [dt_twin(f, ds, NSDateFormatterNoStyle, f.doesRelativeDateFormatting) stringFromDate:d] : nil;
    if (!t || ![s containsString:t] || (ds && (!day || ![s containsString:day]))) return s;     // Finder's placeholder, a pattern of its own (file names)
    if (!ds) return dt_slt(t, tf);
    BOOL word = f.doesRelativeDateFormatting && ![day isEqualToString:[dt_twin(f, ds, NSDateFormatterNoStyle, NO) stringFromDate:d]];
    return [NSString stringWithFormat:word ? @"%@, %@" : @"%@ %@", day, dt_slt(t, tf)];
}

// every Finder date string: TDateFormatterController's formatters (list ladder, TDateTextField, Spotlight metadata, transformers);
// -[NSDateFormatter stringFromDate:] dispatches here too
@interface TPS_TValidatingDateFormatter : NSDateFormatter @end
@implementation TPS_TValidatingDateFormatter
- (NSString *)stringForObjectValue:(id)o {
    NSString *s = ZKOrig(NSString *, o);
    if (!s.length || ![o isKindOfClass:NSDate.class]) return s;
    @synchronized (TPS_TValidatingDateFormatter.class) { return dt_sl(self, o, s); }
}
@end

void dates_install(void) {                         // Finder's, or (Finder's panel instance) FinderKit's twin: FI_TDateFormatterController's
    Class c = objc_getClass("TValidatingDateFormatter") ?: objc_getClass("FI_TValidatingDateFormatter");
    Method m = c ? class_getInstanceMethod(c, @selector(stringForObjectValue:)) : NULL;
    BOOL own = m && m != class_getInstanceMethod(class_getSuperclass(c), @selector(stringForObjectValue:)) && !strcmp(method_getTypeEncoding(m), "@24@0:8@16");
    BOOL ok = own && _ZKSwizzle(ZKClass(TPS_TValidatingDateFormatter), c);
    cv_log([NSString stringWithFormat:@"install: dates %s.stringForObjectValue: %@", c ? class_getName(c) : "TValidatingDateFormatter", !c ? @"absent" : ok ? @"OK" : @"FAILED"]);
}

#pragma mark - infowindow

static void iw_log(NSString *s) {
    FILE *f = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static BOOL iw_window(NSWindow *w) {
    static Class c;
    if (!c) c = objc_getClass("TInfoWindow");
    return c && [w isKindOfClass:c];
}
NSColor *iw_gray(int v);
// The search bar's "Other..." attribute sheet. Unlike the SAVE SEARCH sheet - an NSSavePanel whose body is an
// NSRemoteView rendered by com.apple.appkit.xpc.openAndSavePanelService (savepanel section) - this one is Finder's OWN: TSearchCriteriaSheetController : NSWindowController on SearchCriteriaSheet.nib
// (finder-full-classdump.h:23123), built from TUpdateLayerView / TTextField / NSSearchField /
// TScrollView+TLocAwareTableView / Cancel+OK. So it only needs the existing host gates widened.
// The panel service has FinderKit's twin (FI_TSearchCriteriaSheetController, FI_TLocAwareTableView): Finder's Save Search panel's only.
static BOOL sc_in_service;
static BOOL sp_fwin(NSView *v);
static BOOL cs_panel_sheet(NSWindow *w) {
    static char kCSPanelKey;
    NSNumber *ok = objc_getAssociatedObject(w, &kCSPanelKey);
    if (ok) return ok.boolValue;
    Ivar iv = class_getInstanceVariable(object_getClass(w.windowController), "_parentWindow");   // set by -initWithParentWindow:…, before the sheet is attached
    NSWindow *p = iv && !strcmp(ivar_getTypeEncoding(iv) ?: "", "@\"NSWindow\"") ? object_getIvar(w.windowController, iv) : nil;
    if (!p.contentView) return NO;
    ok = @(sp_fwin(p.contentView));
    objc_setAssociatedObject(w, &kCSPanelKey, ok, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return ok.boolValue;
}
static BOOL cs_table(id t) { static Class c; if (!c) c = objc_getClass("TLocAwareTableView") ?: objc_getClass("FI_TLocAwareTableView"); return c && [t isKindOfClass:c]; }
BOOL iw_criteria_sheet(NSWindow *w) {
    static Class c;
    static char kSheetBG;
    if (!c) c = objc_getClass("TSearchCriteriaSheetController") ?: objc_getClass("FI_TSearchCriteriaSheetController");
    if (!c || ![w.windowController isKindOfClass:c] || (sc_in_service && !cs_panel_sheet(w))) return NO;
    if (!objc_getAssociatedObject(w, &kSheetBG)) {                                       // SL's sheet is #ededed, not white
        objc_setAssociatedObject(w, &kSheetBG, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        w.backgroundColor = iw_gray(237);
        NSView *root = w.contentView;                                                    // the nib class-swaps this to a layer-backed TUpdateLayerView, which paints over the window colour
        if (root) { root.wantsLayer = YES; root.layer.backgroundColor = iw_gray(237).CGColor; }
    }
    return YES;
}
static BOOL iw_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
NSColor *iw_gray(int v) { return [NSColor colorWithSRGBRed:v / 255.0 green:v / 255.0 blue:v / 255.0 alpha:1]; }
static void iw_walk(NSView *v, void (^b)(NSView *)) { b(v); for (NSView *s in v.subviews) iw_walk(s, b); }
static void iw_art(NSString *name, NSRect r, CGFloat alpha) {
    [[TPSCarousel pixelArt:name] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:alpha respectFlipped:YES
                                      hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
static BOOL iw_active(NSWindow *w) { return NSApp.isActive && w.isKeyWindow; }

static NSURL *iw_url(NSWindow *w) {
    SEL s = NSSelectorFromString(@"_restorableStateRepresentedURL");
    id u = [w respondsToSelector:s] ? ((id (*)(id, SEL))objc_msgSend)(w, s) : w.representedURL;
    return [u isKindOfClass:NSURL.class] && [u isFileURL] ? u : nil;
}

static BOOL iw_disclosure(NSButtonCell *c) { return c.bezelStyle == NSBezelStyleDisclosure && c.title.length == 0; }
static BOOL iw_checkbox(NSButtonCell *c) {
    return [c respondsToSelector:@selector(_buttonType)] && ((unsigned long long (*)(id, SEL))objc_msgSend)(c, @selector(_buttonType)) == NSButtonTypeSwitch;
}
static BOOL iw_selected_header(NSView *button) { return button.window.firstResponder == button; }

// SL turns its triangle through three tween frames
static const double kTween = 0.035;
static char kAnimKey, kLastKey;
static NSString *tw_frame(NSView *v, BOOL open) {                            // "open" / "close", or a tween frame while it turns
    NSNumber *last = objc_getAssociatedObject(v, &kLastKey);
    if (last && last.boolValue != open) {
        objc_setAssociatedObject(v, &kAnimKey, @(CACurrentMediaTime()), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [NSTimer scheduledTimerWithTimeInterval:1 / 60.0 repeats:YES block:^(NSTimer *t) {
            NSNumber *s = objc_getAssociatedObject(v, &kAnimKey);
            if (!s || CACurrentMediaTime() - s.doubleValue > 4 * kTween) { [t invalidate]; objc_setAssociatedObject(v, &kAnimKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
            [v setNeedsDisplay:YES];
        }];
    }
    objc_setAssociatedObject(v, &kLastKey, @(open), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSString *frame = open ? @"open" : @"close";
    NSNumber *start = objc_getAssociatedObject(v, &kAnimKey);
    if (start) {
        int k = (int)((CACurrentMediaTime() - start.doubleValue) / kTween);     // 0..3 → tween frames, then the end state
        if (k < 3) frame = [NSString stringWithFormat:@"tween%d", open ? k + 1 : 3 - k];
    }
    return frame;
}
static NSString *iw_triangle(NSButtonCell *c, NSView *v) {
    NSString *frame = tw_frame(v, c.state == NSControlStateValueOn);
    BOOL white = iw_selected_header(v);
    NSString *art = [@"disclosure-" stringByAppendingString:frame];
    if (c.isHighlighted) art = [frame hasPrefix:@"tween"] ? [NSString stringWithFormat:@"disclosure-pressed-%@", frame] : [art stringByAppendingString:@"-pressed"];
    return white ? [art stringByAppendingString:@"-white"] : art;
}

static NSString *iw_checkbox_art(NSButtonCell *c, NSView *v) {
    NSString *st = c.state == NSControlStateValueOn ? @"onchecked" : c.state == NSControlStateValueMixed ? @"mixed" : @"off";
    if (!c.isEnabled) return [@"checkbox-clear-disabled-" stringByAppendingString:st];
    if (c.isHighlighted) return c.state == NSControlStateValueOff ? @"checkbox-clear-off-pressed" : [NSString stringWithFormat:@"checkbox-blue-%@-pressed", st];
    if (iw_active(v.window)) return c.state == NSControlStateValueOff ? @"checkbox-active-clear-off" : [@"checkbox-active-blue-" stringByAppendingString:st];
    return [@"checkbox-clear-inactive-" stringByAppendingString:st];
}

static NSFont *iw_lucida(CGFloat size, BOOL bold) { return [NSFont fontWithName:bold ? @"LucidaGrande-Bold" : @"LucidaGrande" size:size]; }

// SL's own bezels on the Info window's push buttons (Change All…) and pop-ups (Open with): 1 push, 2 pop-up, 3 a sharing
// row's privilege pop-up (SL's ⬍ before the title)
// the column view's preview pane is an Info-window controller family of its own (TColumnPreview*): SL's bezels there too
static BOOL iw_pane(NSView *v) {
    for (int d = 0; v && d < 8; v = v.superview, d++)
        if ([NSStringFromClass([v.nextResponder class]) hasPrefix:@"TColumnPreview"]) return YES;
    return NO;
}
static BOOL ip_window(NSWindow *w);
static char kIpMark;                                                                     // set on anything the picker puts up (New Person)
static BOOL ip_related(NSWindow *w) {
    return w && (ip_window(w) || objc_getAssociatedObject(w, &kIpMark) || (w.sheetParent && ip_window(w.sheetParent)));
}
// the picker's left list: Collaboration's _sidebarTableView (a plain NSTableView) on the picker window, nothing else
static BOOL ip_sidebar(NSView *v) {
    NSWindow *w = v.window;
    if ([v class] != NSTableView.class || !ip_window(w)) return NO;
    Class k = objc_getClass("IdentityPickerInternal");
    Ivar iv = k && object_getClass(w.delegate) == k ? class_getInstanceVariable(k, "_sidebarTableView") : NULL;
    return iv && object_getIvar(w.delegate, iv) == v;
}
static NSString *ip_side_state(NSTableView *tv) {                                        // the sidebar's band art: blue focused, pale key, grey behind
    NSWindow *w = tv.window;
    if (!NSApp.isActive || !w.isKeyWindow) return @"inactive";
    return w.firstResponder == tv ? @"active" : @"mainnokey";
}
static BOOL ip_side_sel(NSView *v, NSRect f) {
    NSInteger r = [(NSTableView *)v rowAtPoint:NSMakePoint(NSMidX(f), NSMidY(f))];
    return r >= 0 && [(NSTableView *)v isRowSelected:r];
}
// SL's picker rows are 19 pt: the sidebar's 20-row art, its top line kept, the body re-spread by blending its two ends
static void ip_band(NSRect r, NSString *state) {
    NSImage *art = [TPSCarousel pixelArt:[@"sidebar-selection-" stringByAppendingString:state]];
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    int n = (int)NSHeight(r);
    for (int i = 0; i < n; i++) {
        NSRect d = NSMakeRect(NSMinX(r), NSMinY(r) + i, NSWidth(r), 1);
        [art drawInRect:d fromRect:NSMakeRect(0, i ? 18 : 19, 1, 1) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nn];
        if (i > 1) [art drawInRect:d fromRect:NSMakeRect(0, 0, 1, 1) operation:NSCompositingOperationSourceOver fraction:(i - 1) / (CGFloat)(n - 2) respectFlipped:YES hints:nn];
    }
}
// SL's nib: Lucida 12 in the two lists, 13 everywhere else in these windows. -setFont: on these cells does not stick
// (the value reads back as the system font), so the text is drawn here instead, keeping the cell's own colour.
static BOOL ip_draw_text(NSCell *c, NSRect f, NSView *v) {
    NSAttributedString *a = c.attributedStringValue;
    BOOL side = ip_sidebar(v), sel = side && ip_side_sel(v, f);
    NSFont *want = iw_lucida([v isKindOfClass:NSTableView.class] ? 12 : 13, sel);
    if (!a.length || !want || [c isKindOfClass:NSSearchFieldCell.class]) return NO;      // the search field keeps its own editor
    NSMutableAttributedString *m = [a mutableCopy];
    [m addAttribute:NSFontAttributeName value:want range:NSMakeRange(0, m.length)];
    if (!c.isEnabled) [m addAttribute:NSForegroundColorAttributeName value:iw_gray(128) range:NSMakeRange(0, m.length)];   // SL: #808080, not Sequoia's pale blue-grey
    if (sel) {                                                                           // SL's source-list selection: white bold, shadow under
        NSShadow *s = [NSShadow new];
        s.shadowOffset = NSMakeSize(0, -1); s.shadowColor = [NSColor colorWithWhite:0 alpha:0.35];
        [m addAttributes:@{NSForegroundColorAttributeName: NSColor.whiteColor, NSShadowAttributeName: s} range:NSMakeRange(0, m.length)];
    }
    CGFloat h = ceil(want.ascender - want.descender);
    CGFloat in = side ? 2 : 1;                                                           // the sidebar: SL's cell inset, 24 in after the 18-pt icon column
    NSRect r = NSMakeRect(NSMinX(f) + in, NSMinY(f) + floor((NSHeight(f) - h) / 2), NSWidth(f) - 2 * in, h);
    [m drawWithRect:r options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine context:nil];
    return YES;
}
static BOOL ip_related(NSWindow *w);
static BOOL ip_blue(NSButtonCell *c);
static BOOL al_sheet(NSWindow *w);
static BOOL iw_sl_host(NSView *v) { return iw_window(v.window) || iw_pane(v) || ip_related(v.window) || iw_criteria_sheet(v.window); }
static BOOL iw_push_host(NSWindow *w) { return ip_related(w) || iw_criteria_sheet(w) || al_sheet(w); }   // SL's regular push button there; Get Info's is the small one
static int iw_sl_bezel(NSButtonCell *c, NSView *v) {
    if (!iw_sl_host(v) && !al_sheet(v.window)) return 0;                                 // an alert sheet: SL's push buttons only (its checkbox stays stock)
    if (iw_is(v, "TPrivsPopUpButton")) return 3;
    if (c.bezelStyle == NSBezelStyleHelpButton) return 4;
    if (c.bezelStyle != NSBezelStyleRounded || iw_checkbox(c)) return 0;
    if ([c isKindOfClass:NSPopUpButtonCell.class]) return ((NSPopUpButtonCell *)c).pullsDown ? 0 : 2;
    return 1;
}
static BOOL iw_cell_drawn(NSButtonCell *c, NSView *v) { return (iw_sl_host(v) && (iw_disclosure(c) || iw_checkbox(c))) || iw_sl_bezel(c, v); }
// a 3-slice of SL art (left | 1-px fill | right) across r
static void iw_three(NSString *name, NSRect r, CGFloat left, CGFloat right) {
    NSImage *img = [TPSCarousel pixelArt:name];
    if (!img) return;
    CGFloat W = img.size.width, H = img.size.height;
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [img drawInRect:NSMakeRect(NSMinX(r), NSMinY(r), left, H) fromRect:NSMakeRect(0, 0, left, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMinX(r) + left, NSMinY(r), NSWidth(r) - left - right, H) fromRect:NSMakeRect(left, 0, 1, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMaxX(r) - right, NSMinY(r), right, H) fromRect:NSMakeRect(W - right, 0, right, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
}
// SL's regular push button (CoreUI 48x32, caps 20): pressed, or a \r button off the key window, is the pressed blue; no inactive art; throb not drawn
static NSString *iw_push_art(NSButtonCell *c, BOOL ret, BOOL key) {
    return !c.isEnabled ? @"connect-push-disabled" : c.isHighlighted || (ret && !key) ? @"connect-push-bluepressed" : ret ? @"connect-push-blue" : @"connect-push-clear";
}
static NSRect iw_push_title(NSString *s, NSRect b, BOOL flipped, BOOL en) {   // Lucida 13, black or #808080, baseline 19 under the top
    NSFont *font = iw_lucida(13, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: en ? NSColor.blackColor : iw_gray(128)};
    CGFloat w = ceil([s sizeWithAttributes:at].width);
    NSPoint o = NSMakePoint(round(NSMinX(b) + (NSWidth(b) - w) / 2), flipped ? NSMinY(b) + 19 : NSMaxY(b) - 19);
    [s drawWithRect:(NSRect){o, {w, 0}} options:0 attributes:at context:nil];   // o is the baseline
    return NSMakeRect(o.x, flipped ? o.y - font.ascender : o.y + font.descender, w, font.ascender - font.descender);
}
static BOOL iw_sl_draw_bezel(NSButtonCell *c, NSRect f, NSView *v) {
    switch (iw_sl_bezel(c, v)) {
        case 1:
            if (iw_push_host(v.window)) {
                iw_three(iw_push_art(c, ip_blue(c), iw_active(v.window)), NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - 32) / 2), NSWidth(f), 32), 20, 20);
                return YES;
            }
            iw_three(@"infopush", NSMakeRect(NSMinX(f) + 4, NSMinY(f) + floor((NSHeight(f) - 21) / 2), NSWidth(f) - 7, 21), 10, 12); return YES;   // the pill 87 of 97
        case 2: iw_three(iw_active(v.window) ? @"infopopup-active" : @"infopopup-inactive", NSMakeRect(NSMinX(f) + 2, NSMinY(f) + floor((NSHeight(f) - 23) / 2), NSWidth(f) - 2, 23), 7, 26); return YES;
        case 4:                                                                   // the art's circle is 21 px, 2 in from the left and 1 down: centre that, not the 25-px slice
            iw_art(c.isHighlighted ? @"connect-help-pressed" : iw_active(v.window) ? @"connect-help" : @"connect-help-inactive",
                   NSMakeRect(NSMidX(f) - 12, NSMidY(f) - 11, 25, 25), 1);
            return YES;
        case 3: {
            for (NSView *s in v.subviews) if (iw_is(s, "NSPopUpIndicatorView") && s.alphaValue > 0) s.alphaValue = 0;   // Sequoia's chevron
            iw_art(@"privs-arrows", NSMakeRect(NSMinX(f) + 2, NSMinY(f) + floor((NSHeight(f) - 11) / 2), 5, 11), c.isEnabled ? 1 : 0.5);
            return YES;
        }
    }
    return NO;
}
// the Other… sheet's In Menu box: SL centres the small piece in its column, 2 under the row top
static BOOL iw_table_box(NSButtonCell *c, NSView *v, NSRect *a) {
    if (c.title.length || !iw_criteria_sheet(v.window)) return NO;
    NSView *cell = v, *rv = v.superview;                      // rowForView: is -1 while rows are prepared offscreen: use the row the box is in
    while (rv && ![rv isKindOfClass:NSTableRowView.class]) { cell = rv; rv = rv.superview; }
    NSTableView *tv = (NSTableView *)rv.superview;
    while (tv && ![tv isKindOfClass:NSTableView.class]) tv = (NSTableView *)tv.superview;
    if (!rv || !tv) return NO;
    NSSize ic = tv.intercellSpacing;                          // the cell sits in its column inset by half the spacing each side
    NSRect cf = cell.frame;
    CGFloat x = NSMinX(cf) - ic.width / 2 + floor((NSWidth(cf) + ic.width - 14) / 2);
    NSRect r = NSMakeRect(x, rv.isFlipped ? 2 : NSHeight(rv.bounds) - 2 - 16, 14, 16);
    *a = [v convertRect:r fromView:rv];
    return YES;
}

@interface TPS_NSButtonCell_info : NSButtonCell @end
@implementation TPS_NSButtonCell_info
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return iw_sl_host(self.controlView) || al_sheet(self.controlView.window) ? YES : ZKOrig(BOOL); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }   // the cell draws it all
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v { if (!iw_sl_draw_bezel(self, f, v)) ZKOrig(void, f, v); }
- (NSRect)drawTitle:(NSAttributedString *)title withFrame:(NSRect)f inView:(NSView *)v {   // Change All…: SL's Lucida 11 centred on the pill, caps 6
    NSView *cv = self.controlView ?: v;                                                         // under its top; grey disabled; never underlined
    if (iw_sl_bezel(self, cv) != 1) return ZKOrig(NSRect, title, f, v);
    if (iw_push_host(cv.window)) return iw_push_title(title.string, cv.bounds, cv.isFlipped, self.isEnabled);
    NSFont *font = iw_lucida(11, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: self.isEnabled ? NSColor.blackColor : iw_gray(129)};
    NSRect b = cv.bounds; CGFloat w = ceil([title.string sizeWithAttributes:at].width);
    CGFloat base = NSMinY(b) + floor((NSHeight(b) - 21) / 2) + 6 + font.capHeight;
    NSPoint p = NSMakePoint(round(NSMinX(b) + 4 + (NSWidth(b) - 7 - w) / 2), cv.isFlipped ? base - font.ascender : NSMaxY(b) - base + font.descender);
    [title.string drawAtPoint:p withAttributes:at];
    return NSMakeRect(p.x, p.y, w, font.ascender - font.descender);
}
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!iw_sl_host(v)) return ZKOrig(void, f, v);
    if (iw_disclosure(self)) {
        NSRect a = NSMakeRect(NSMinX(f) + floor((NSWidth(f) - 13) / 2), NSMinY(f) + floor((NSHeight(f) - 13) / 2), 13, 13);
        return iw_art(iw_triangle(self, v), a, 1);
    }
    if (iw_checkbox(self)) {
        NSRect a = NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - 16) / 2), 14, 16);
        if (iw_table_box(self, v, &a)) return iw_art(iw_checkbox_art(self, v), a, 1);
        iw_art(iw_checkbox_art(self, v), a, 1);
        NSFont *font = iw_lucida(11, NO);
        CGFloat base = NSMinY(a) + 3 + font.capHeight;      // SL: cap top 3 pt under the art's top (buttons are flipped)
        NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: self.isEnabled ? NSColor.blackColor : iw_gray(130)};
        [self.title drawWithRect:NSMakeRect(NSMinX(a) + 18, base - font.ascender, NSMaxX(f) - NSMinX(a) - 18, font.ascender - font.descender)
                         options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine attributes:at context:nil];
        return;
    }
    ZKOrig(void, f, v);
}
@end

@interface TPS_NSButton_info : NSButton @end
@implementation TPS_NSButton_info
- (BOOL)wantsUpdateLayer { return [self.cell isKindOfClass:NSButtonCell.class] && iw_cell_drawn(self.cell, self) ? NO : ZKOrig(BOOL); }
@end

@interface TPS_NSPopUpButtonCell_info : NSPopUpButtonCell @end
@implementation TPS_NSPopUpButtonCell_info
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v { if (!iw_sl_draw_bezel(self, f, v)) ZKOrig(void, f, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {             // a privilege: borderless (no bezel pass), so SL's ⬍ goes in here
    if (iw_sl_bezel(self, v) != 3) return ZKOrig(void, f, v);
    if (self.arrowPosition != NSPopUpNoArrow) self.arrowPosition = NSPopUpNoArrow;
    iw_sl_draw_bezel(self, f, v);
    [self drawInteriorWithFrame:f inView:v];
}
- (NSRect)titleRectForBounds:(NSRect)b {                         // a privilege's title 11 in (SL's ⬍ before it)
    NSRect r = ZKOrig(NSRect, b);
    if (iw_sl_bezel(self, self.controlView) == 3) { CGFloat x = NSMinX(b) + 11; r.size.width = MAX(0, NSMaxX(b) - x); r.origin.x = x; }
    return r;
}
@end

// ---- Name & Extension: SL's square bezel (VM pixels, a 2/1/2 x 3/1/2 nine-slice) ----
static BOOL iw_name_field(NSView *v) { return iw_is(v, "TEditTextField") && iw_window(v.window); }
@interface TPS_NSTextFieldCell_info : NSTextFieldCell @end
@implementation TPS_NSTextFieldCell_info
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v {
    if (ip_related(v.window) && ip_draw_text(self, f, v)) return;                        // SL's Lucida, drawn here
    ZKOrig(void, f, v);
}
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!iw_name_field(v)) return ZKOrig(void, f, v);
    NSImage *img = [TPSCarousel pixelArt:@"infofield"];
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    CGFloat cw[3] = {2, 1, 2}, rh[3] = {3, 1, 2}, xs[3] = {0, 2, 3}, ys[3] = {0, 3, 4};
    CGFloat dx[3] = {NSMinX(f), NSMinX(f) + 2, NSMaxX(f) - 2}, dw[3] = {2, NSWidth(f) - 4, 2};
    CGFloat dy[3] = {NSMinY(f), NSMinY(f) + 3, NSMaxY(f) - 2}, dh[3] = {3, NSHeight(f) - 5, 2};
    if (!v.isFlipped) { dy[0] = NSMaxY(f) - 3; dy[1] = NSMinY(f) + 2; dy[2] = NSMinY(f); }
    for (int r = 0; r < 3; r++) for (int k = 0; k < 3; k++)              // source rows top-down in the image (respectFlipped handles the view)
        [img drawInRect:NSMakeRect(dx[k], dy[r], dw[k], dh[r]) fromRect:NSMakeRect(xs[k], 6 - ys[r] - rh[r], cw[k], rh[r]) operation:NSCompositingOperationCopy
               fraction:1 respectFlipped:YES hints:nn];
    [self drawInteriorWithFrame:f inView:v];
}
@end
@interface TPS_TEditTextField_info : NSTextField @end
@implementation TPS_TEditTextField_info
- (BOOL)wantsUpdateLayer { return iw_name_field(self) ? NO : ZKOrig(BOOL); }
@end

// ---- SL's 17-pt NSTableHeaderView cells: the sharing table (titles centred, no sort) and the Other… sheet's (the List view's sort) ----
static char kPressedColKey;
static BOOL iw_privs_readonly(NSTableView *t) {                  // SL greys the table when the item isn't yours to change
    id ds = t.dataSource; SEL o = NSSelectorFromString(@"posixOwnerID");
    if (![ds respondsToSelector:o]) return NO;
    uid_t me = getuid(); int owner = ((int (*)(id, SEL))objc_msgSend)(ds, o);
    return me != 0 && owner >= 0 && (uid_t)owner != me;
}
static BOOL iw_privs_header(NSTableHeaderView *h) { return [NSStringFromClass([h.tableView.delegate class]) hasPrefix:@"TPrivs"]; }
static BOOL iw_criteria_header(NSTableHeaderView *h) { return cs_table(h.tableView) && iw_criteria_sheet(h.window); }
static BOOL iw_sl_header(NSTableHeaderView *h) { return iw_criteria_header(h) || iw_privs_header(h); }
// SL's list header cell (List view, Other... sheet): the sorted column blue with its ▲/▼ while key, a held one darker
static void sl_header_cell(NSRect r, BOOL sorted, BOOL asc, BOOL active, BOOL pressed) {
    NSString *press = pressed ? @"-pressed" : @"";
    [TPSCarousel drawHeaderCell:r piece:[(sorted && active ? @"blue" : @"clear") stringByAppendingString:press]
                          arrow:sorted ? [NSString stringWithFormat:@"arrow-blue%@-select%@", press, asc ? @"up" : @"down"] : nil];
}
// sort state is the table's own, so a click still sorts through AppKit. Titles: Lucida 11 black, baseline 12 under the top.
static void iw_criteria_cell(NSTableHeaderCell *cell, NSTableHeaderView *hv, NSRect r, id held) {
    NSTableView *t = hv.tableView;
    NSUInteger col = [t.tableColumns indexOfObjectPassingTest:^BOOL(NSTableColumn *c, NSUInteger i, BOOL *stop) { return c.headerCell == cell; }];
    NSTableColumn *tc = col == NSNotFound ? nil : t.tableColumns[col];          // nil: the filler past the last column
    NSSortDescriptor *sd = t.sortDescriptors.firstObject;
    BOOL sorted = sd.key && [tc.sortDescriptorPrototype.key isEqualToString:sd.key];
    sl_header_cell(r, sorted, sd.ascending, iw_active(hv.window), tc && held == (id)tc);
    NSString *s = cell.stringValue;
    if (!s.length) return;
    NSFont *font = iw_lucida(11, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.blackColor};
    CGFloat end = sorted && NSWidth(r) >= 30 ? NSMaxX(r) - 13 : NSMaxX(r) - 2;   // SL AppKit: the title stops at the indicator (maxX − 9 − 4)
    CGFloat w = MIN(ceil([s sizeWithAttributes:at].width), end - NSMinX(r) - 4);
    CGFloat x = cell.alignment == NSTextAlignmentCenter ? round((NSMinX(r) + 2 + end - w) / 2) : NSMinX(r) + 4;
    static CGFloat lfo;                                                           // the line fragment's baseline (11, not the ascender's 10.63)
    if (!lfo) lfo = [[NSLayoutManager new] defaultBaselineOffsetForFont:font];
    CGFloat top = NSMinY(r) + 12 - lfo;                                           // header views are flipped
    [s drawWithRect:NSMakeRect(x, top, end - x, font.ascender - font.descender) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
         attributes:at context:nil];
}
@interface TPS_NSTableHeaderView_info : NSTableHeaderView @end
@implementation TPS_NSTableHeaderView_info
- (void)setFrameSize:(NSSize)sz { if (iw_sl_header(self)) sz.height = 17; ZKOrig(void, sz); }
- (void)setFrame:(NSRect)f { if (iw_sl_header(self)) f.size.height = 17; ZKOrig(void, f); }
- (double)_defaultHeight { return iw_sl_header(self) ? 17 : ZKOrig(double); }          // where AppKit takes its 28 from
- (void)mouseDown:(NSEvent *)e {                                 // SL: the clicked title takes the pressed (darker) gradient while held
    if (!iw_sl_header(self)) return ZKOrig(void, e);
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    NSInteger c = [self columnAtPoint:p];
    id held = @(c);                                               // SL's sharing table neither resizes nor reorders (NSTvFlags 0x12c08000)
    if (iw_criteria_header(self)) {                               // the sheet's does both: not on an edge, and held by column, not index
        BOOL edge = c < 0 || fabs(NSMaxX([self headerRectOfColumn:c]) - p.x) <= 3 || (c > 0 && fabs(NSMaxX([self headerRectOfColumn:c - 1]) - p.x) <= 3);
        held = edge ? nil : self.tableView.tableColumns[c];
    }
    objc_setAssociatedObject(self, &kPressedColKey, held, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self display];
    ZKOrig(void, e);
    objc_setAssociatedObject(self, &kPressedColKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    self.needsDisplay = YES;
}
@end
@interface TPS_NSTableView_info : NSTableView @end
static void cs_ring_soon(NSTableView *t);
@implementation TPS_NSTableView_info
- (void)tile {                                                   // the header was made before Finder set the delegate: size it now
    ZKOrig(void);
    NSTableHeaderView *h = self.headerView;
    if (h && iw_sl_header(h) && NSHeight(h.frame) != 17) { [h setFrameSize:NSMakeSize(NSWidth(h.frame), 17)]; [self.enclosingScrollView tile]; }
}
- (void)_windowChangedKeyState { ZKOrig(void); if (self.headerView && iw_criteria_header(self.headerView)) self.headerView.needsDisplay = YES; }   // blue only while key
- (BOOL)becomeFirstResponder { BOOL ok = ZKOrig(BOOL); cs_ring_soon(self); return ok; }
- (BOOL)resignFirstResponder { BOOL ok = ZKOrig(BOOL); cs_ring_soon(self); return ok; }
- (NSArray<NSColor *> *)_alternatingRowBackgroundColors {      // the service's criteria table: SL's stripes (Finder's: TPS_NSColor_list, every table)
    return sc_in_service && cs_table(self) && iw_criteria_sheet(self.window) ? @[NSColor.whiteColor, [NSColor colorWithSRGBRed:0xed / 255.0 green:0xf3 / 255.0 blue:0xfe / 255.0 alpha:1]] : ZKOrig(NSArray *);
}
- (void)highlightSelectionInClipRect:(NSRect)clip {             // the picker's sidebar: SL's gradient band, not Sequoia's flat fill
    if (!ip_sidebar(self)) return ZKOrig(void, clip);
    NSString *st = ip_side_state(self);
    [self.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger r, BOOL *stop) {
        NSRect b = [self rectOfRow:(NSInteger)r];
        if (NSIntersectsRect(b, clip)) ip_band(b, st);
    }];
}
@end
// the picker's two separator lines and its split divider: SL's #898989 and #b4b4b4, not Sequoia's separator grey
@interface TPS__NSBoxSeparatorView_info : NSView @end
@implementation TPS__NSBoxSeparatorView_info
- (BOOL)wantsUpdateLayer { return ip_window(self.window) ? NO : ZKOrig(BOOL); }
- (void)drawRect:(NSRect)r {
    if (!ip_window(self.window)) return ZKOrig(void, r);
    [iw_gray(137) setFill];
    NSRectFill(self.bounds);
}
@end
@interface TPS_NSSplitView_info : NSSplitView @end
@implementation TPS_NSSplitView_info
- (NSColor *)dividerColor { return [self class] == NSSplitView.class && ip_window(self.window) ? iw_gray(180) : ZKOrig(NSColor *); }
@end
@interface TPS_NSTableHeaderCell_info : NSTableHeaderCell @end
@implementation TPS_NSTableHeaderCell_info
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (![v isKindOfClass:NSTableHeaderView.class] || !iw_sl_header((NSTableHeaderView *)v)) return ZKOrig(void, f, v);
    NSTableHeaderView *hv = (NSTableHeaderView *)v;
    id pc = objc_getAssociatedObject(hv, &kPressedColKey);
    if (iw_criteria_header(hv)) return iw_criteria_cell(self, hv, NSMakeRect(NSMinX(f), v.isFlipped ? NSMinY(f) : NSMaxY(f) - 17, NSWidth(f), 17), pc);
    BOOL (^here)(NSNumber *) = ^BOOL(NSNumber *c) { return c && c.integerValue >= 0 && NSMinX([hv headerRectOfColumn:c.integerValue]) == NSMinX(f); };
    NSString *piece = here(pc) ? @"info-pressed" : @"clear";        // SL's pressed title (VM: 241→212), only while held; no sort
    [TPSCarousel drawHeaderCell:NSMakeRect(NSMinX(f), v.isFlipped ? NSMinY(f) : NSMaxY(f) - 17, NSWidth(f), 17) piece:piece arrow:nil];
    NSFont *font = iw_lucida(11, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: iw_privs_readonly(hv.tableView) ? [NSColor colorWithWhite:0 alpha:0.45] : NSColor.blackColor};
    CGFloat w = ceil([self.stringValue sizeWithAttributes:at].width), base = 12.5;     // SL: the baseline 12.5 under the header's top line
    NSPoint p = NSMakePoint(round(NSMidX(f) - w / 2), v.isFlipped ? NSMinY(f) + base - font.ascender : NSMaxY(f) - base + font.descender);
    [self.stringValue drawAtPoint:p withAttributes:at];
}
- (void)drawSortIndicatorWithFrame:(NSRect)f inView:(NSView *)v ascending:(BOOL)a priority:(NSInteger)p {   // Sequoia's chevron: the cell drew SL's arrow
    if ([v isKindOfClass:NSTableHeaderView.class] && iw_criteria_header((NSTableHeaderView *)v)) return;
    ZKOrig(void, f, v, a, p);
}
@end

// ---- + / − / gear: SL's small square bevel buttons (VM pixels: + and − share a border, the gear 8 pt further on) ----
static BOOL iw_privs_buttons(NSView *control) { return iw_is(control, "TSegmentedControl") && iw_window(control.window); }
static NSArray<NSView *> *iw_segments(NSView *control) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSView *v in control.subviews) if (iw_is(v, "NSSegmentItemView")) [a addObject:v];
    [a sortUsingComparator:^NSComparisonResult(NSView *x, NSView *y) { return [@(NSMinX(x.frame)) compare:@(NSMinX(y.frame))]; }];
    return a;
}
static BOOL iw_bool(id o, NSString *k) { @try { return [[o valueForKey:k] boolValue]; } @catch (__unused NSException *e) { return NO; } }
@interface TPS_NSSegmentItemBezelView_info : NSView @end
@implementation TPS_NSSegmentItemBezelView_info
- (BOOL)wantsUpdateLayer { return iw_privs_buttons(self.superview.superview) ? NO : ZKOrig(BOOL); }
- (void)drawRect:(NSRect)r {
    NSView *item = self.superview, *control = item.superview;
    if (!iw_privs_buttons(control)) return ZKOrig(void, r);
    NSUInteger i = [iw_segments(control) indexOfObjectIdenticalTo:item];
    for (NSView *v in item.subviews) if (iw_is(v, "NSSegmentItemImageView") && v.alphaValue > 0) v.alphaValue = 0;
    BOOL en = iw_bool(item, @"enabled"), hi = iw_bool(item, @"highlighted");
    NSScrollView *sv = nil; for (NSView *s in control.superview.subviews) if ([s isKindOfClass:NSScrollView.class] && [((NSScrollView *)s).documentView isKindOfClass:NSTableView.class]) sv = (NSScrollView *)s;
    if (sv && iw_privs_readonly(sv.documentView)) { en = NO; hi = NO; }
    NSString *art = i == 0 ? (en ? @"privs-plus" : @"privs-plus-disabled") : i == 1 ? (en ? @"privs-minus" : @"privs-minus-disabled") : @"privs-gear";
    CGFloat w = i == 2 ? 33 : 18, x = i == 1 ? -1 : i == 2 ? NSWidth(self.bounds) - 33 : 0;   // − shares +'s border; the gear right-aligned (SL's 8-pt gap)
    NSRect a = NSMakeRect(x, floor((NSHeight(self.bounds) - 17) / 2), w, 17);
    iw_art(art, a, i == 2 && !en ? 0.5 : 1);
    if (hi) { [[NSColor colorWithWhite:0 alpha:0.18] set]; NSRectFillUsingOperation(NSInsetRect(a, 1, 1), NSCompositingOperationSourceAtop); }
}
@end
@interface TPS_TSegmentedControl_info : NSSegmentedControl @end
@implementation TPS_TSegmentedControl_info
- (void)layout {                                                 // SL's widths: 18 / 17 / 8 + 33 (AppKit pads explicit widths: correct by what it laid out)
    ZKOrig(void);
    if (!iw_privs_buttons(self) || self.segmentCount != 3) return;
    static char kTries;
    NSInteger tries = [objc_getAssociatedObject(self, &kTries) integerValue];
    NSArray<NSView *> *segs = iw_segments(self);
    if (tries >= 4 || segs.count != 3) return;
    if (self.segmentDistribution != NSSegmentDistributionFit) self.segmentDistribution = NSSegmentDistributionFit;
    CGFloat want[3] = {18, 17, 41}; BOOL changed = NO;
    for (NSInteger k = 0; k < 3; k++) {
        CGFloat have = NSWidth(segs[k].frame), cur = [self widthForSegment:k];
        if (have > 0 && have != want[k]) { [self setWidth:(cur > 0 ? cur : have - 5) + want[k] - have forSegment:k]; changed = YES; }
    }
    if (changed) { objc_setAssociatedObject(self, &kTries, @(tries + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC); [self invalidateIntrinsicContentSize]; }
}
@end

static NSImage *iw_sl_named(NSString *n);
static BOOL iw_auth_button(NSButton *b) { Class c = objc_getClass("TPrivsAuthButtonController"); return c && [b.nextResponder isKindOfClass:c]; }
// SL's section headers take the focus on click (the blue bar), with or without full keyboard access
@interface TPS_TButton_info : NSButton @end
@implementation TPS_TButton_info
- (BOOL)acceptsFirstResponder { return iw_window(self.window) && iw_disclosure(self.cell) ? YES : ZKOrig(BOOL); }
- (BOOL)canBecomeKeyView { return iw_window(self.window) && iw_disclosure(self.cell) ? YES : ZKOrig(BOOL); }
- (void)setImage:(NSImage *)i { ZKOrig(void, i && iw_auth_button(self) ? iw_sl_named(NSImageNameLockLockedTemplate) : i); }   // the padlock: Finder draws its own
- (void)setAlternateImage:(NSImage *)i { ZKOrig(void, i && iw_auth_button(self) ? iw_sl_named(NSImageNameLockUnlockedTemplate) : i); }
@end

static const int kLabelOrder[8] = {0, 6, 7, 5, 2, 4, 3, 1};
static void lb_draw(NSActionCell *me, NSRect f, NSView *v);

@interface NSLabelView : NSControl @end
@interface NSLabelViewCell : NSActionCell @end
@interface NSLabelViewCell (TPSParts)
- (NSRect)part:(NSInteger)p boundsWithFrame:(NSRect)f;
- (NSInteger)_partAtPoint:(NSPoint)pt inFrame:(NSRect)f;
@end
static NSRect lb_band(NSRect f, NSView *v) { return NSMakeRect(NSMinX(f), v.isFlipped ? NSMinY(f) : NSMaxY(f) - 18, NSWidth(f), 18); }   // the parts' 18 pt; the hovered name goes under (as the menu's)
@interface TPSLabelPickerCell : NSLabelViewCell @end
@implementation TPSLabelPickerCell
- (NSRect)part:(NSInteger)p boundsWithFrame:(NSRect)f { return [super part:p boundsWithFrame:lb_band(f, self.controlView)]; }
- (NSInteger)_partAtPoint:(NSPoint)pt inFrame:(NSRect)f { return [super _partAtPoint:pt inFrame:lb_band(f, self.controlView)]; }
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { lb_draw(self, lb_band(f, v), v); }
@end

@interface TPSLabelPicker : NSLabelView
@property (nonatomic) int label;     // Finder label number (0 none … 7)
@property (nonatomic, strong) NSURL *watched;
@property (nonatomic, strong) dispatch_source_t watch;
@end
@implementation TPSLabelPicker
+ (Class)cellClass { return TPSLabelPickerCell.class; }
- (instancetype)initWithFrame:(NSRect)f {
    if (!(self = [super initWithFrame:f])) return nil;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(self, @selector(setAllowsMultipleSelection:), NO);
    self.target = self; self.action = @selector(chose:);
    return self;
}
- (NSSize)intrinsicContentSize { return NSMakeSize(149, 32); }
- (void)_setNeedsDisplayForPart:(NSInteger)p { self.needsDisplay = YES; }   // the name under the parts changes with the hover
- (void)sync {
    for (NSInteger p = 1; p < 8; p++)
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(self.cell, NSSelectorFromString(kLabelOrder[p] == self.label ? @"_selectPart:" : @"_deselectPart:"), p);
    self.needsDisplay = YES;
}
- (void)watchURL:(NSURL *)u {                                    // a label set anywhere (menu, another window, a tool) lands here
    if ([u isEqual:self.watched]) return;
    if (self.watch) dispatch_source_cancel(self.watch);
    self.watch = nil; self.watched = u;
    int fd = u ? open(u.fileSystemRepresentation, O_EVTONLY) : -1;
    if (fd < 0) return;
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)fd, DISPATCH_VNODE_ATTRIB | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_RENAME, dispatch_get_main_queue());
    __weak TPSLabelPicker *w = self;
    dispatch_source_set_event_handler(s, ^{ [w refresh]; });
    dispatch_source_set_cancel_handler(s, ^{ close(fd); });
    dispatch_resume(s);
    self.watch = s;
}
- (void)viewWillMoveToWindow:(NSWindow *)w { [super viewWillMoveToWindow:w]; if (!w) [self watchURL:nil]; }
- (void)refresh {
    NSURL *u = iw_url(self.window);
    if (self.superview.hidden != !u) self.superview.hidden = !u;     // one item only (SL hides it for multiple)
    [self watchURL:u];
    if (!u) return;
    int n = (int)[TPSCarousel labelFor:u];
    if (n != self.label) { self.label = n; [self sync]; }
}
- (void)chose:(id)sender {
    NSURL *u = iw_url(self.window);
    NSEvent *e = NSApp.currentEvent;
    NSInteger p = e.type == NSEventTypeLeftMouseUp || e.type == NSEventTypeLeftMouseDown
        ? ((NSInteger (*)(id, SEL, NSPoint, NSRect))objc_msgSend)(self.cell, NSSelectorFromString(@"_partAtPoint:inFrame:"), [self convertPoint:e.locationInWindow fromView:nil], self.bounds)
        : ((NSInteger (*)(id, SEL))objc_msgSend)(self.cell, NSSelectorFromString(@"focusedPart"));
    if (!u || p < 0 || p > 7) { [self sync]; return; }
    if (![TPSCarousel setLabel:kLabelOrder[p] for:u]) iw_log([NSString stringWithFormat:@"info: label set failed %d %s", errno, strerror(errno)]);
    static int (*node_sync)(void *);
    if (!node_sync) node_sync = (int (*)(void *))dlsym(RTLD_DEFAULT, "NodeSync");
    void *ref = node_sync ? tps_node_for_url(u) : NULL;
    if (ref) { node_sync(ref); tps_node_release(ref); }
    self.label = -1;
    [self refresh];
}
@end

static char kStyledKey, kFocusedKey;

static NSView *iw_section(NSStackView *stack, const char *vc) {
    for (NSView *v in stack.arrangedSubviews) if (iw_is(v.nextResponder, vc)) return v;
    return nil;
}
static NSButton *iw_header_button(NSView *section) {
    for (NSView *v in section.subviews) if ([v isKindOfClass:NSButton.class] && iw_disclosure(((NSButton *)v).cell)) return (NSButton *)v;
    return nil;
}
static NSTextField *iw_header_label(NSButton *b) {
    NSTextField *best = nil;
    for (NSView *v in b.superview.subviews)
        if ([v isKindOfClass:NSTextField.class] && NSMinX(v.frame) >= NSMinX(b.frame) && fabs(NSMidY(v.frame) - NSMidY(b.frame)) < 8) best = (NSTextField *)v;
    return best;
}

static NSString *iw_date(NSDate *d, BOOL header) {
    static NSDateFormatter *full, *medium, *time;
    if (!full) {
        full = [NSDateFormatter new]; full.dateStyle = NSDateFormatterFullStyle;
        medium = [NSDateFormatter new]; medium.dateStyle = NSDateFormatterMediumStyle;
        time = [NSDateFormatter new]; time.timeStyle = NSDateFormatterShortStyle;
    }
    NSString *s = [NSString stringWithFormat:@"%@ %@", [header ? medium : full stringFromDate:d], dt_slt([time stringFromDate:d], time)];
    return [s stringByReplacingOccurrencesOfString:@"\u202F" withString:@" "];
}

static BOOL iw_in_moreinfo(NSView *v) {
    for (; v; v = v.superview) if (iw_is(v.nextResponder, "TInfoWindowMoreInfoViewController")) return YES;
    return NO;
}
static BOOL iw_in_header(NSView *v) {
    for (; v; v = v.superview) if (iw_is(v.nextResponder, "TInfoWindowSimpleHeaderViewController")) return YES;
    return NO;
}

// SL's date format; long dates wrap onto a second line instead of truncating (header excepted)
static void iw_date_apply(NSTextField *t) {
    static BOOL busy;
    NSDate *d = [t valueForKey:@"date"];
    if (busy || ![d isKindOfClass:NSDate.class] || !iw_window(t.window)) return;
    busy = YES;
    BOOL header = iw_in_header(t);
    NSString *s = iw_date(d, header);
    if (iw_in_moreinfo(t) && ([NSCalendar.currentCalendar isDateInToday:d] || [NSCalendar.currentCalendar isDateInYesterday:d])) {   // SL: "Yesterday 8:36 PM"
        static NSDateFormatter *hm;
        if (!hm) { hm = [NSDateFormatter new]; hm.timeStyle = NSDateFormatterShortStyle; }
        s = [NSString stringWithFormat:@"%@ %@", [NSCalendar.currentCalendar isDateInToday:d] ? @"Today" : @"Yesterday", dt_slt([hm stringFromDate:d], hm)];
    }
    BOOL changed = ![t.stringValue isEqualToString:s];
    if (changed) t.stringValue = s;
    if (!header && !t.cell.wraps) {
        t.cell.wraps = YES; t.cell.scrollable = NO;
        t.lineBreakMode = NSLineBreakByWordWrapping; t.usesSingleLineMode = NO; t.maximumNumberOfLines = 0;
        changed = YES;
    }
    if (changed) [t invalidateIntrinsicContentSize];
    busy = NO;
}

// SL value formats
static void iw_values(NSView *root, NSView *header, NSWindow *w) {
    static NSRegularExpression *size;
    if (!size) size = [NSRegularExpression regularExpressionWithPattern:@"^(.+) bytes \\((.+) on disk\\)$" options:0 error:nil];
    iw_walk(root, ^(NSView *v) {
        if (![v isKindOfClass:NSTextField.class]) return;
        NSTextField *t = (NSTextField *)v;
        if (iw_is(t, "TDateTextField")) return iw_date_apply(t);
        NSString *s = t.stringValue;
        NSTextCheckingResult *m = s.length ? [size firstMatchInString:s options:0 range:NSMakeRange(0, s.length)] : nil;
        if (m) t.stringValue = [NSString stringWithFormat:@"%@ on disk (%@ bytes)", [s substringWithRange:[m rangeAtIndex:2]], [s substringWithRange:[m rangeAtIndex:1]]];
        else if ([s containsString:@"\u25B8"] && iw_url(w)) t.stringValue = iw_url(w).URLByDeletingLastPathComponent.path;
    });
}

// the Label row after Modified (General's second date row)
static void iw_label_row(NSView *general) {
    NSStackView *rows = nil;
    for (NSView *v in general.subviews) if ([v isKindOfClass:NSStackView.class]) rows = (NSStackView *)v;
    if (!rows) return;
    NSView *after = nil, *dateLabel = nil, *dateValue = nil;
    int dates = 0;
    for (NSView *row in rows.arrangedSubviews) {
        for (NSView *s in row.subviews) if ([s isKindOfClass:TPSLabelPicker.class]) { [(TPSLabelPicker *)s refresh]; return; }
        NSView *d = nil, *l = nil;
        for (NSView *s in row.subviews) if (iw_is(s, "TDateTextField")) d = s; else if ([s isKindOfClass:NSTextField.class]) l = s;
        if (d && ++dates == 2) { after = row; dateValue = d; dateLabel = l; }
    }
    if (!after || !dateLabel) return;
    NSView *row = [[NSView alloc] initWithFrame:NSZeroRect];
    NSTextField *label = [NSTextField labelWithString:@"Label:"];
    label.font = iw_lucida(11, NO);
    label.alignment = NSTextAlignmentRight;
    TPSLabelPicker *picker = [[TPSLabelPicker alloc] initWithFrame:NSZeroRect];
    row.clipsToBounds = NO;                                // the hovered name hangs under the 18-pt row
    for (NSView *v in @[label, picker]) { v.translatesAutoresizingMaskIntoConstraints = NO; [row addSubview:v]; }
    [rows insertArrangedSubview:row atIndex:[rows.arrangedSubviews indexOfObject:after] + 1];
    [NSLayoutConstraint activateConstraints:@[
        [row.heightAnchor constraintEqualToConstant:18],
        [row.widthAnchor constraintEqualToAnchor:after.widthAnchor],
        [label.trailingAnchor constraintEqualToAnchor:dateLabel.trailingAnchor],
        [label.topAnchor constraintEqualToAnchor:row.topAnchor],
        [picker.leadingAnchor constraintEqualToAnchor:dateValue.leadingAnchor constant:-1],
        [picker.topAnchor constraintEqualToAnchor:row.topAnchor]]];
    [picker refresh];
}

static char kShiftedKey;
static void iw_general_rows(NSView *general) {
    NSStackView *rows = nil;
    for (NSView *v in general.subviews) if ([v isKindOfClass:NSStackView.class]) rows = (NSStackView *)v;
    if (!rows) return;
    if (!objc_getAssociatedObject(rows, &kShiftedKey)) {
        for (NSLayoutConstraint *c in general.constraints) {
            BOOL first = c.firstItem == rows && c.firstAttribute == NSLayoutAttributeLeading, second = c.secondItem == rows && c.secondAttribute == NSLayoutAttributeLeading;
            if (!first && !second) continue;
            c.constant += first ? -4 : 4;
            objc_setAssociatedObject(rows, &kShiftedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            break;
        }
    }
    for (NSView *r in rows.arrangedSubviews) {
        CGFloat gap = rows.spacing;
        if (iw_is(r, "TTitleAndValueView")) gap = 1;
        else if ([r.subviews.firstObject isKindOfClass:TPSLabelPicker.class] || [r.subviews.lastObject isKindOfClass:TPSLabelPicker.class]) gap = 4;      // SL: 16 from the box to the next art; 4 keeps sections on whole points
        else for (NSView *s in r.subviews) if ([s isKindOfClass:NSButton.class] && iw_checkbox(((NSButton *)s).cell)) gap = -1;
        if ([rows customSpacingAfterView:r] != gap) [rows setCustomSpacing:gap afterView:r];
    }
}

@interface TPSInfoBackdrop : NSView @end

void tps_dump_window(NSWindow *w) {
    NSMutableString *m = [NSMutableString stringWithFormat:@"info: dump %@ style %lu min %@ max %@ url %@\n", w.title, (unsigned long)w.styleMask,
                          NSStringFromSize(w.minSize), NSStringFromSize(w.maxSize), iw_url(w)];
    __block void (^rec)(NSView *, int) = nil;
    void (^r)(NSView *, int) = ^(NSView *v, int depth) {
        NSRect f = [v convertRect:v.bounds toView:nil];
        [m appendFormat:@"%*s%@ %@%@ vc=%@", depth * 2, "", v.class, NSStringFromRect(f), v.hidden ? @" HIDDEN" : @"",
         [v.nextResponder isKindOfClass:NSViewController.class] ? NSStringFromClass(v.nextResponder.class) : @"-"];
        if ([v isKindOfClass:NSTextField.class]) [m appendFormat:@" \"%@\" %@ %.0f", ((NSTextField *)v).stringValue, ((NSTextField *)v).font.fontName, ((NSTextField *)v).font.pointSize];
        if ([v isKindOfClass:NSButton.class]) [m appendFormat:@" btn \"%@\" bezel %lu", ((NSButton *)v).title, (unsigned long)((NSButton *)v).bezelStyle];
        if (v.identifier.length) [m appendFormat:@" id=%@", v.identifier];
        [m appendString:@"\n"];
        for (NSView *s in v.subviews) rec(s, depth + 1);
    };
    rec = r;
    rec(w.contentView.superview ?: w.contentView, 0);      // from the frame view: titlebar + toolbar too
    iw_log(m);
}

static char kGrowCornerKey;
static void iw_scrollers(NSStackView *stack) {
    NSScrollView *outer = stack.enclosingScrollView;
    if (outer && !objc_getAssociatedObject(outer, &kGrowCornerKey)) {
        objc_setAssociatedObject(outer, &kGrowCornerKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [TPSCarousel adoptLegacyScrollers:outer];
        [outer tile];
    }
    iw_walk(stack, ^(NSView *v) { if ([v isKindOfClass:NSScrollView.class]) [TPSCarousel adoptLegacyScrollers:(NSScrollView *)v]; });
}

// SL selects the first section's header when the window opens (after AppKit's own initial first responder)
static void iw_focus_first(NSWindow *w, NSStackView *stack) {
    if (objc_getAssociatedObject(w, &kFocusedKey) || !w.isKeyWindow) return;
    NSButton *first = iw_header_button(iw_section(stack, "TInfoWindowCommentsViewController"));
    if (!first) return;
    objc_setAssociatedObject(w, &kFocusedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSEvent *e = NSApp.currentEvent;                      // a file's window opens with focus in the comments text: take it, unless a click put it there
    BOOL clicked = e.window == w && (e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeLeftMouseUp);
    if (!clicked || ![w.firstResponder isKindOfClass:NSText.class]) [w makeFirstResponder:first];
}

static void iw_style(NSStackView *stack) {
    NSWindow *w = stack.window;
    if (!iw_window(w)) return;
    if (!objc_getAssociatedObject(w, &kStyledKey)) {
        objc_setAssociatedObject(w, &kStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        w.backgroundColor = iw_gray(237);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ tps_dump_window(w); });
    }
    NSView *header = iw_section(stack, "TInfoWindowSimpleHeaderViewController");
    NSView *comments = iw_section(stack, "TInfoWindowCommentsViewController");
    iw_walk(stack, ^(NSView *v) {
        if ([v isKindOfClass:NSControl.class] || [v isKindOfClass:NSTextView.class]) {
            NSFont *f = [(id)v font];
            if (f && [f.fontName hasPrefix:@"."]) {
                NSFont *l = iw_lucida(f.pointSize, (f.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0);
                if (l) [(id)v setFont:l];
            }
        }
        if ([v isKindOfClass:NSBox.class] && ((NSBox *)v).boxType == NSBoxSeparator && v.alphaValue > 0) v.alphaValue = 0;   // drawn by the backdrop
        if ([v isKindOfClass:NSButton.class] && [((NSButton *)v).cell isKindOfClass:NSButtonCell.class] && iw_cell_drawn(((NSButton *)v).cell, v)) {
            NSButton *b = (NSButton *)v;
            if (iw_disclosure(b.cell)) b.focusRingType = NSFocusRingTypeNone;
            if (b.subviews.count && [b.cell respondsToSelector:@selector(_updateSubviewsInView:includeTitleTextField:)]) {   // AppKit's subview rendering, set up
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(b.cell, @selector(_updateSubviewsInView:includeTitleTextField:), b, YES);   // before the button was ours
                b.needsDisplay = YES;
            }
        }
        if ([v isKindOfClass:NSScrollView.class] && [v isDescendantOf:comments] && ((NSScrollView *)v).borderType != NSNoBorder) ((NSScrollView *)v).borderType = NSNoBorder;
    });
    if (header) iw_walk(header, ^(NSView *v) {     // header: "Modified: …" in SL's grey
        if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).font.pointSize < 12) ((NSTextField *)v).textColor = iw_gray(70);
    });
    NSTextField *cl = iw_header_label(iw_header_button(comments));
    if (cl && ![cl.stringValue isEqualToString:@"Spotlight Comments:"]) cl.stringValue = @"Spotlight Comments:";
    if (cl && ![cl.font.fontName isEqualToString:@"LucidaGrande"]) cl.font = iw_lucida(11, NO);     // SL's headers are all regular
    id cvc = comments.nextResponder;                         // expanded as Finder remembers it (moving the section had collapsed it)
    SEL pe = NSSelectorFromString(@"prefExpanded"), ex = NSSelectorFromString(@"expanded"), se = NSSelectorFromString(@"setExpanded:");
    if ([cvc respondsToSelector:pe] && [cvc respondsToSelector:se] && ((BOOL (*)(id, SEL))objc_msgSend)(cvc, pe) && !((BOOL (*)(id, SEL))objc_msgSend)(cvc, ex))
        ((void (*)(id, SEL, BOOL))objc_msgSend)(cvc, se, YES);
    NSView *general = iw_section(stack, "TInfoWindowGeneralViewController");
    if (general) { iw_label_row(general); iw_general_rows(general); }
    iw_values(stack, header, w);
    iw_scrollers(stack);
    NSView *doc = stack.superview;
    TPSInfoBackdrop *bd = nil;
    for (NSView *v in doc.subviews) if ([v isKindOfClass:TPSInfoBackdrop.class]) bd = (TPSInfoBackdrop *)v;
    if (!bd) {
        bd = [[TPSInfoBackdrop alloc] initWithFrame:doc.bounds];
        bd.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [doc addSubview:bd positioned:NSWindowBelow relativeTo:nil];
        stack.enclosingScrollView.drawsBackground = NO;
    }
    if (!NSEqualRects(bd.frame, doc.bounds)) bd.frame = doc.bounds;
    bd.needsDisplay = YES;
    if (w.isKeyWindow) dispatch_async(dispatch_get_main_queue(), ^{ iw_focus_first(w, stack); });
}

// selected header label: SL's white bold with a dark drop shadow
static void iw_header_labels(NSStackView *stack) {
    for (NSView *s in stack.arrangedSubviews) {
        NSButton *b = iw_header_button(s);
        NSTextField *l = b ? iw_header_label(b) : nil;
        if (!l) continue;
        BOOL sel = iw_selected_header(b);
        NSShadow *sh = nil;
        if (sel) { sh = [NSShadow new]; sh.shadowOffset = NSMakeSize(0, -1); sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.5]; sh.shadowBlurRadius = 0; }
        l.font = iw_lucida(11, sel);
        l.textColor = sel ? NSColor.whiteColor : NSColor.blackColor;
        l.shadow = sh;
        [b setNeedsDisplay:YES];
    }
}

@implementation TPSInfoBackdrop {
    __weak NSWindow *_observed;
}
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSStackView *)stack { for (NSView *v in self.superview.subviews) if ([v isKindOfClass:NSStackView.class]) return (NSStackView *)v; return nil; }
- (void)viewWillMoveToWindow:(NSWindow *)w {
    if (_observed) {
        [_observed removeObserver:self forKeyPath:@"firstResponder"];
        for (NSString *n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:_observed];
    }
    _observed = w;
    if (!w) return;
    [w addObserver:self forKeyPath:@"firstResponder" options:0 context:NULL];
    for (NSString *n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed) name:n object:w];
}
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)x { [self changed]; }
- (void)changed {
    NSStackView *s = self.stack;
    if (!s) return;
    NSWindow *w = self.window;
    static NSMapTable *last;                                  // SL always has a section selected: focus that falls to nothing goes back
    if (!last) last = [NSMapTable weakToWeakObjectsMapTable];
    NSResponder *fr = w.firstResponder;
    BOOL header = NO;
    for (NSView *sec in s.arrangedSubviews) if (fr && iw_header_button(sec) == (id)fr) header = YES;
    if (header) [last setObject:fr forKey:w];
    else if (fr == w && w.isKeyWindow) {
        NSButton *b = [last objectForKey:w];
        if (b.window == w && !b.hiddenOrHasHiddenAncestor) dispatch_async(dispatch_get_main_queue(), ^{ if (w.firstResponder == w) [w makeFirstResponder:b]; });
    }
    iw_header_labels(s);
    self.needsDisplay = YES;
    if (w.isKeyWindow) dispatch_async(dispatch_get_main_queue(), ^{ iw_focus_first(w, s); });
}
- (void)drawRect:(NSRect)r {
    [iw_gray(237) setFill];
    NSRectFill(r);
    NSStackView *stack = self.stack;
    if (!stack) return;
    NSView *header = iw_section(stack, "TInfoWindowSimpleHeaderViewController");
    NSView *comments = iw_section(stack, "TInfoWindowCommentsViewController");
    CGFloat W = NSWidth(self.bounds);
    [iw_gray(137) setFill];
    iw_walk(stack, ^(NSView *v) {
        if (![v isKindOfClass:NSBox.class] || ((NSBox *)v).boxType != NSBoxSeparator || v.hiddenOrHasHiddenAncestor || [v isDescendantOf:header]) return;
        NSRect f = [v convertRect:v.bounds toView:self];
        NSRectFill(NSMakeRect(0, floor(NSMidY(f)), W, 1));
    });
    for (NSView *s in stack.arrangedSubviews) {        // the selected section header's bar (grey when the window isn't key)
        NSButton *b = iw_header_button(s);
        if (!b || s.hiddenOrHasHiddenAncestor || !iw_selected_header(b)) continue;
        NSRect f = [b convertRect:b.bounds toView:self];
        CGFloat top = NSMinY(f) + floor((NSHeight(f) - 13) / 2) - 2;
        NSImage *bar = [TPSCarousel pixelArt:iw_active(self.window) ? @"infobar-active" : @"infobar-inactive"];
        NSDictionary *h = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
        [bar drawInRect:NSMakeRect(4, top, 1, 17) fromRect:NSMakeRect(0, 0, 1, 17) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:h];
        [bar drawInRect:NSMakeRect(5, top, W - 10, 17) fromRect:NSMakeRect(1, 0, 1, 17) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:h];
        [bar drawInRect:NSMakeRect(W - 5, top, 1, 17) fromRect:NSMakeRect(2, 0, 1, 17) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:h];
    }
    iw_walk(comments, ^(NSView *v) {                    // the comments box: white, SL's 1-px border (darker on top)
        if (![v isKindOfClass:NSScrollView.class] || v.hiddenOrHasHiddenAncestor) return;
        NSRect f = NSInsetRect([v convertRect:v.bounds toView:self], -1, -1);
        [iw_gray(190) setFill]; NSFrameRect(f);
        [iw_gray(142) setFill]; NSRectFill(NSMakeRect(NSMinX(f), NSMinY(f), NSWidth(f), 1));
    });
}
@end

@interface TPS_TDateTextField : NSTextField @end
@implementation TPS_TDateTextField
- (void)reformat { ZKOrig(void); iw_date_apply(self); }
- (void)formatToFit { ZKOrig(void); iw_date_apply(self); }
- (NSSize)intrinsicContentSize {
    NSSize s = ZKOrig(NSSize);
    if (!iw_window(self.window) || !self.cell.wraps || NSWidth(self.frame) < 20) return s;
    NSSize c = [self.cell cellSizeForBounds:NSMakeRect(0, 0, NSWidth(self.frame), CGFLOAT_MAX)];
    return NSMakeSize(s.width, MAX(s.height, ceil(c.height)));
}
- (void)setFrameSize:(NSSize)n {
    BOOL w = n.width != NSWidth(self.frame);
    ZKOrig(void, n);
    if (w && self.cell.wraps && iw_window(self.window)) [self invalidateIntrinsicContentSize];
}
@end

// key/value rows: labels end at SL's column (General: ink 62, values from 68; More Info: its widest label from 15, values 6 on)
@interface TPS_TTitleAndValueView : NSView @end
@implementation TPS_TTitleAndValueView
- (void)layout {
    ZKOrig(void);
    if (!iw_window(self.window)) return;
    NSView *stack = self.superview;
    while (stack && !iw_is(stack, "TInfoWindowStackView")) stack = stack.superview;
    NSTextField *t = [self respondsToSelector:@selector(titleField)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(titleField)) : nil;
    NSView *v = [self respondsToSelector:@selector(valueView)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(valueView)) : nil;
    if (!stack || !t || !v || t.hidden) return;
    CGFloat col = 66;                                         // General: SL's fixed column
    NSView *meta = self.superview;
    while (meta && !iw_is(meta, "TInfoWindowSpotlightMetaDataStackView")) meta = meta.superview;
    if (meta) {                                               // More Info: right-aligned to its widest label (ink from 15, the value 6 after)
        __block CGFloat widest = 0;
        iw_walk(meta, ^(NSView *r) {
            if (!iw_is(r, "TTitleAndValueView") || ![r respondsToSelector:@selector(titleField)]) return;
            NSTextField *lt = ((id (*)(id, SEL))objc_msgSend)(r, @selector(titleField));
            if (!lt.hidden) widest = MAX(widest, round([lt.attributedStringValue boundingRectWithSize:NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX)
                                             options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesDeviceMetrics].size.width));   // its ink
        });
        col = 15 + widest + 4;                                // ink from 15; a label's ink ends 4 before the column (as General's 62/66)
    }
    CGFloat right = [self convertPoint:NSMakePoint(col, 0) fromView:stack].x, left = [self convertPoint:NSMakePoint(col - 0.5, 0) fromView:stack].x;
    if (t.alignment != NSTextAlignmentRight) t.alignment = NSTextAlignmentRight;
    if (NSMaxX(t.frame) != right) [t setFrameOrigin:NSMakePoint(right - NSWidth(t.frame), NSMinY(t.frame))];     // moved only: a resize here
    if (NSMinX(v.frame) != left) [v setFrameOrigin:NSMakePoint(left, NSMinY(v.frame))];                         // fights the layout engine
}
@end

@interface TPS_NSScrollView_info : NSScrollView @end
@implementation TPS_NSScrollView_info
- (void)tile {
    ZKOrig(void);
    if (!objc_getAssociatedObject(self, &kGrowCornerKey)) return;
    NSView *doc = self.documentView;                          // the nib ties doc.width to the clip's, but SL's scroller comes after the
    CGFloat cw = NSWidth(self.contentView.bounds);            // constraints were solved: the content would sit under it until the next pass
    if (doc && fabs(NSWidth(doc.frame) - cw) > 0.5) { [doc setFrameSize:NSMakeSize(cw, NSHeight(doc.frame))]; doc.needsLayout = YES; }
    growbox_refresh(self.window);
    if (!self.hasVerticalScroller || self.verticalScroller.hidden) return;
    NSRect f = self.verticalScroller.frame;
    if (NSHeight(f) <= 15) return;
    if (!self.isFlipped) f.origin.y += 15;
    f.size.height -= 15;
    self.verticalScroller.frame = f;
}
@end

@interface TPS_TInfoWindowCommentsViewController : NSViewController @end
@implementation TPS_TInfoWindowCommentsViewController
- (BOOL)expandedDefaultValue { return YES; }      // SL shows Spotlight Comments open
@end

@interface TPS_TInfoWindowStackView : NSStackView @end
@implementation TPS_TInfoWindowStackView
- (void)layout { ZKOrig(void); iw_style(self); }
- (void)didAddSubview:(NSView *)v {
    ZKOrig(void, v);
    __weak NSStackView *s = self;
    dispatch_async(dispatch_get_main_queue(), ^{      // SL's order: Spotlight Comments right under the header
        NSStackView *st = s;
        NSView *c = st ? iw_section(st, "TInfoWindowCommentsViewController") : nil, *g = st ? iw_section(st, "TInfoWindowGeneralViewController") : nil;
        if (!c || !g) return;
        NSUInteger ci = [st.arrangedSubviews indexOfObject:c], gi = [st.arrangedSubviews indexOfObject:g];
        if (ci <= gi) return;
        [st removeArrangedSubview:c];
        [st insertArrangedSubview:c atIndex:gi];
        id vc = c.nextResponder;                                   // the move mustn't cost it Finder's remembered state
        SEL pe = NSSelectorFromString(@"prefExpanded"), ex = NSSelectorFromString(@"expanded"), se = NSSelectorFromString(@"setExpanded:");
        if ([vc respondsToSelector:pe] && [vc respondsToSelector:se] && ((BOOL (*)(id, SEL))objc_msgSend)(vc, pe) && !((BOOL (*)(id, SEL))objc_msgSend)(vc, ex))
            ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, se, YES);
    });
}
@end

static NSImage *iw_sl_image(NSString *art, CGFloat pt) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@@%g", art, pt];
    if (!cache[key]) {
        NSImage *src = pt ? [TPSCarousel art:art] : [TPSCarousel pixelArt:art];
        if (!src) return nil;
        NSImage *img = src;
        if (pt) {                                             // the lock's 33-px art is SL's small padlock at 2x: its own pixels, 16.5 pt
            CGImageRef cg = [src CGImageForProposedRect:NULL context:nil hints:nil];
            NSBitmapImageRep *rep = cg ? [[NSBitmapImageRep alloc] initWithCGImage:cg] : nil;
            if (!rep) return nil;
            rep.size = NSMakeSize(pt, pt);
            img = [[NSImage alloc] initWithSize:rep.size]; [img addRepresentation:rep];
        }
        cache[key] = img;
    }
    return cache[key];
}
static NSImage *iw_sl_named(NSString *n) {
    if ([n isEqualToString:NSImageNameLockLockedTemplate]) return iw_sl_image(@"lock-locked-1x", 0);
    if ([n isEqualToString:NSImageNameLockUnlockedTemplate]) return iw_sl_image(@"lock-unlocked", 16.5);
    if ([n isEqualToString:NSImageNameUser]) return iw_sl_image(@"privs-user", 0);
    if ([n isEqualToString:NSImageNameUserGroup]) return iw_sl_image(@"privs-group", 0);
    if ([n isEqualToString:NSImageNameEveryone]) return iw_sl_image(@"privs-everyone", 0);
    return nil;
}
@interface TPS_NSImage_named : NSImage @end
@implementation TPS_NSImage_named
+ (NSImage *)imageNamed:(NSImageName)n { return iw_sl_named(n) ?: ZKOrig(NSImage *, n); }
@end

// a sharing row's icon: one person = a user, two = a group, three = everyone (the symbol's name, the image's name, or its shape)
static NSString *iw_privs_art(NSImage *img) {
    if (!img) return nil;
    NSString *sym = nil;
    @try { sym = [[img.representations.firstObject valueForKey:@"_vectorGlyph"] valueForKey:@"_name"]; } @catch (__unused NSException *e) {}
    NSString *n = sym ?: img.name;
    if (n.length) {
        if ([n containsString:@"person.3"] || [n containsString:@"Everyone"]) return @"privs-everyone";
        if ([n containsString:@"person.2"] || [n containsString:@"Group"]) return @"privs-group";
        if ([n containsString:@"person"] || [n containsString:@"User"]) return @"privs-user";
    }
    CGFloat r = img.size.height > 0 ? img.size.width / img.size.height : 1;
    return r < 1.25 ? @"privs-user" : r < 1.7 ? @"privs-group" : @"privs-everyone";
}
static BOOL iw_is_sl_privs(NSImage *img) {
    for (NSString *a in @[@"privs-user", @"privs-group", @"privs-everyone"]) if (img == iw_sl_image(a, 0)) return YES;
    return NO;
}
// Finder binds the row's icon (no setImage:), so the row puts SL's in whenever it's filled, laid out or drawn
static BOOL iw_privs_readonly(NSTableView *t);
static void iw_privs_row(NSTableCellView *cell) {
    NSView *rv = cell.superview; NSTableView *tv = (NSTableView *)rv.superview;
    if ([tv isKindOfClass:NSTableView.class]) { CGFloat a = iw_privs_readonly(tv) ? 0.45 : 1; if (rv.alphaValue != a) rv.alphaValue = a; }
    for (NSView *v in cell.subviews) {
        if (![v isKindOfClass:NSImageView.class]) continue;
        NSImageView *iv = (NSImageView *)v;
        if (iv.image && !iw_is_sl_privs(iv.image)) {
            NSImage *sl = iw_sl_image(iw_privs_art(iv.image), 0);
            if (sl) { iv.image = sl; iv.contentTintColor = nil; }
        }
        if (iv.imageScaling != NSImageScaleNone) iv.imageScaling = NSImageScaleNone;      // SL's 16-pt art as drawn
        NSRect r = NSMakeRect(3, cell.isFlipped ? -1 : NSHeight(cell.bounds) + 1 - 16, 16, 16);   // SL: 9 into the table, the full 16-pt row
        if (!NSEqualRects(iv.frame, r)) iv.frame = r;
    }
    for (NSView *v in cell.subviews) {                        // the name: SL's 32 into the table (field 24 in the cell), caps 4 under the row top
        if (![v isKindOfClass:NSTextField.class] || v.hidden) continue;
        NSTextField *t = (NSTextField *)v; NSFont *f = t.font;
        CGFloat h = ceil(f.ascender - f.descender) + 1, y = 3 + f.capHeight - f.ascender - 1.5;
        NSRect r = NSMakeRect(24, cell.isFlipped ? y : NSHeight(cell.bounds) - y - h, MAX(0, NSWidth(cell.bounds) - 24), h);
        if (!NSEqualRects(t.frame, r)) t.frame = r;
    }
}
@interface TPS_TPrivsTableNameCellView : NSTableCellView @end
@implementation TPS_TPrivsTableNameCellView
- (void)setObjectValue:(id)o { ZKOrig(void, o); iw_privs_row(self); }
- (void)layout { ZKOrig(void); iw_privs_row(self); }
- (void)viewWillDraw { ZKOrig(void); iw_privs_row(self); }
@end

// ---- "Select a new user or group" (Collaboration's CBIdentityPicker, opened by Get Info's + through TIdentityPickerController) ----
// SL drew it plainly: both lists white (their stripes are the Finder-wide SL pair), Lucida, SL's push buttons. Sequoia gives the
// left list the sidebar material and SF; the sheet is otherwise stock AppKit, so a pass over its views is the whole job.
static NSString *ip_title(void) {                                                        // Finder's own name for it; the nib's own title is the sharing one
    static NSString *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *s = [NSBundle.mainBundle localizedStringForKey:@"IN_S20.1" value:@"" table:@"LocalizableMerged"];
        t = [s isEqualToString:@"IN_S20.1"] ? nil : [s stringByReplacingOccurrencesOfString:@":" withString:@""];   // the key back: no such string
    });
    return t;
}
static char kIpPick;                                                                     // the picker window, stamped as Collaboration hands it over
static BOOL ip_window(NSWindow *w) {
    if (!w) return NO;
    if (objc_getAssociatedObject(w, &kIpPick)) return YES;
    if (w.sheetParent && iw_window(w.sheetParent) && iw_is(w.windowController, "IdentityPickerInternal")) return YES;   // the picker's sheet if the presentation hook misses; not every sheet (alerts got its geometry)
    return ip_title().length && [w.title hasPrefix:ip_title()];
}
static void ip_walk(NSView *v, void (^fn)(NSView *)) { fn(v); for (NSView *s in v.subviews) ip_walk(s, fn); }
// AppKit decided to draw these with separated bezel/title subviews back when the button had no window - our gate reads
// the window, so it answered "not ours" then. Ask again now, and put away whatever it keeps: the cell draws SL's bezel.
static char kIpBlue;                                                                     // Create Account: SL's nib default
static void ip_mark_blue(NSButton *b) { objc_setAssociatedObject(b, &kIpBlue, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
// the picker's default is Select (SL's nib, never moved); New Person is plain: pressed-blue only while its modal panel runs
static BOOL ip_blue(NSButtonCell *c) {
    if (!c.controlView) return NO;
    if (objc_getAssociatedObject(c.controlView, &kIpBlue)) return YES;
    NSWindow *w = c.controlView.window;                                                  // the "Other..." sheet's OK is blue in SL, and there it really is the default button
    if (!ip_window(w) && !iw_criteria_sheet(w) && !al_sheet(w)) return NO;               // the sheet's OK: the nib gives it keyEquivalent "\r"; defaultButtonCell alone did not match
    return (NSCell *)w.defaultButtonCell == (NSCell *)c || [c.keyEquivalent isEqualToString:@"\r"];
}
static void ip_cell_button(NSButton *b) {
    static char kIpButton;
    if (objc_getAssociatedObject(b, &kIpButton)) return;
    objc_setAssociatedObject(b, &kIpButton, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    b.needsLayout = YES;
    [b layoutSubtreeIfNeeded];
    for (NSView *s in b.subviews.copy) {
        NSString *n = s.className;
        if (([n containsString:@"ButtonBezelView"] || [n containsString:@"ButtonTextField"] || [n containsString:@"ImageView"]) && !s.hidden) s.hidden = YES;
    }
    b.needsDisplay = YES;
}
// 10.6's CBIdentityPicker.nib, read out of the SL payload: content 357x248, the three buttons 32 tall on y 12
// (New Person 14/114, Cancel 159/92, Select 251/92), search {213,215,134,22}, split {0,52,357,155} with a 133-wide
// source list, 17-pt rows, the two separator boxes on y 49 and 205. Lucida 13 everywhere but the lists, which are 12.
static const CGFloat kIpW = 357, kIpH = 248, kIpLeft = 133;
// SL's content size, set on the frame: AppKit's content<->frame math goes through a class method, so it still assumes
// Sequoia's 28-pt titlebar while titlebar.m draws SL's 22 - -setContentSize: and -contentMinSize both land 6 pt out.
static void ip_size(NSWindow *w, CGFloat wide, CGFloat high) {
    CGFloat chrome = NSHeight(w.frame) - NSHeight(w.contentView.frame);
    w.minSize = NSMakeSize(wide, high + chrome);
    NSRect f = w.frame;
    f.origin.y += NSHeight(f) - high - chrome;                                           // the top edge stays put
    f.size = NSMakeSize(wide, high + chrome);
    [w setFrame:f display:NO];
}
static void ip_geometry(NSWindow *w) {
    static char kIpSized;
    NSView *content = w.contentView;
    if (!content) return;
    NSSize now = content.frame.size;
    if (fabs(now.width - kIpW) < 0.5 && fabs(now.height - kIpH) < 0.5) return;           // already SL's
    int passes = [objc_getAssociatedObject(w, &kIpSized) intValue];
    if (passes > 10) return;                                                             // the window has an autosave name and restores
    objc_setAssociatedObject(w, &kIpSized, @(passes + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // its own size after us: insist, then leave it alone
    // Sequoia's nib drives this window with autolayout - frames alone snap back. SL's spacings, as constants:
    // the buttons sit 12 above the content's bottom (Sequoia 20) and 5 under the separator box (Sequoia 20).
    for (NSLayoutConstraint *k in content.constraints) {
        BOOL first = [k.firstItem isKindOfClass:NSButton.class], second = [k.secondItem isKindOfClass:NSButton.class];
        if (second && k.firstAttribute == NSLayoutAttributeBottom && k.secondAttribute == NSLayoutAttributeBottom && k.constant == 20) k.constant = 19;
        else if (first && k.firstAttribute == NSLayoutAttributeTop && k.secondAttribute == NSLayoutAttributeBottom && k.constant == 20) k.constant = 12;
        else if (!first && !second && k.firstAttribute == NSLayoutAttributeTop && k.secondAttribute == NSLayoutAttributeTop && k.constant == 8) k.constant = 11;   // SL's search band: the field 11 down,
        else if ([k.firstItem isKindOfClass:NSBox.class] && k.firstAttribute == NSLayoutAttributeTop && k.secondAttribute == NSLayoutAttributeBottom && k.constant == 8) k.constant = 7;   // the line 40, the lists 41
    }
    NSString *t = ip_title();                                                            // SL's bar reads "Select a new user or group:"; the nib's is "…person to share with:"
    if (t.length && ![w.title hasPrefix:t]) w.title = [t stringByAppendingString:@":"];
    else if (w.title.length && ![w.title hasSuffix:@":"]) w.title = [w.title stringByAppendingString:@":"];
    ip_size(w, kIpW, kIpH);
    w.maxSize = NSMakeSize(479, NSHeight(w.frame) + 10000);                              // SL's nib: it grows down, not sideways
    NSMutableArray<NSButton *> *buttons = [NSMutableArray array];
    NSMutableArray<NSBox *> *boxes = [NSMutableArray array];
    __block NSSplitView *split = nil;
    __block NSSearchField *search = nil;
    ip_walk(content, ^(NSView *v) {
        if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).bezelStyle == NSBezelStyleRounded) [buttons addObject:(NSButton *)v];
        else if ([v isKindOfClass:NSBox.class]) [boxes addObject:(NSBox *)v];
        else if (!split && [v isKindOfClass:NSSplitView.class]) split = (NSSplitView *)v;
        else if (!search && [v isKindOfClass:NSSearchField.class]) search = (NSSearchField *)v;
    });
    for (NSButton *b in buttons) if (![b.font.fontName hasPrefix:@"Lucida"]) b.font = iw_lucida(13, NO);   // SL's nib - and AppKit sizes them from it
    [buttons sortUsingComparator:^NSComparisonResult(NSButton *a, NSButton *b) { return NSMinX(a.frame) < NSMinX(b.frame) ? NSOrderedAscending : NSOrderedDescending; }];
    const NSRect want[3] = {{{14, 12}, {114, 32}}, {{159, 12}, {92, 32}}, {{251, 12}, {92, 32}}};
    if (buttons.count == 3) for (int i = 0; i < 3; i++) {
        buttons[i].frame = want[i];
        NSLayoutConstraint *wide = [buttons[i].widthAnchor constraintEqualToConstant:NSWidth(want[i]) - 14];   // SL's widths; the anchor measures the alignment rect, 7 inside each edge
        wide.priority = NSLayoutPriorityDefaultHigh + 1;
        wide.active = YES;
    }
    if (search) search.frame = NSMakeRect(213, 215, 134, 22);
    [boxes sortUsingComparator:^NSComparisonResult(NSBox *a, NSBox *b) { return NSMinY(a.frame) < NSMinY(b.frame) ? NSOrderedAscending : NSOrderedDescending; }];
    if (boxes.count == 2) { boxes[0].frame = NSMakeRect(0, 49, kIpW, 5); boxes[1].frame = NSMakeRect(0, 205, kIpW + 1, 5); }
    if (split) {
        for (NSLayoutConstraint *k in split.constraints)                                 // the nib's floor is 160: SL's lists are 155
            if (k.firstItem == split && k.firstAttribute == NSLayoutAttributeHeight && k.relation == NSLayoutRelationGreaterThanOrEqual && k.constant > 155) k.constant = 155;
        split.frame = NSMakeRect(0, 52, kIpW, 155);
        if (split.subviews.count == 2) [split setPosition:kIpLeft ofDividerAtIndex:0];
    }
    [content layoutSubtreeIfNeeded];
    CGFloat extra = NSHeight(content.frame) - kIpH;                                      // the band above the lists takes the slack
    if (extra > 0.5) {
        for (NSLayoutConstraint *k in content.constraints)
            if (k.firstAttribute == NSLayoutAttributeTop && k.secondAttribute == NSLayoutAttributeTop && k.constant >= extra
                && ![k.firstItem isKindOfClass:NSButton.class] && ![k.secondItem isKindOfClass:NSButton.class]) { k.constant -= extra; break; }
        ip_size(w, kIpW, kIpH);
        [content layoutSubtreeIfNeeded];
    }
    if (passes < 2) {
        NSMutableString *bf = [NSMutableString new];
        for (NSButton *b in buttons) [bf appendFormat:@" %@", NSStringFromRect(b.frame)];
        iw_log([NSString stringWithFormat:@"identity picker: content %@ (SL %.0fx%.0f) split %@ (SL 0,52,357,155) boxes %@ / %@ (SL y49 / y205) search %@ (SL 213,215,134,22) buttons%@",
                NSStringFromSize(content.frame.size), kIpW, kIpH, NSStringFromRect(split.frame), NSStringFromRect(boxes.firstObject.frame),
                NSStringFromRect(boxes.lastObject.frame), NSStringFromRect(search.frame), bf]);
    }
}
// SL's "New Person" (the same nib): content 357x179, Cancel {{114,12},{92,32}}, Create Account {{206,12},{137,32}},
// its three labels and fields on Lucida 13
static void ip_newperson(NSWindow *w) {
    static char kIpNP;
    NSView *content = w.contentView;
    if (!content || [objc_getAssociatedObject(w, &kIpNP) intValue] > 6) return;
    NSSize now = content.frame.size;
    if (fabs(now.width - 357) < 0.5 && fabs(now.height - 179) < 0.5) return;
    objc_setAssociatedObject(w, &kIpNP, @([objc_getAssociatedObject(w, &kIpNP) intValue] + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ip_size(w, 357, 179);
    NSMutableArray<NSButton *> *buttons = [NSMutableArray array];
    ip_walk(content, ^(NSView *v) {
        if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).bezelStyle == NSBezelStyleRounded) [buttons addObject:(NSButton *)v];
        else if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).bezelStyle == NSBezelStyleHelpButton) ip_cell_button((NSButton *)v);
        else if ([v isKindOfClass:NSControl.class] && ![((NSControl *)v).font.fontName hasPrefix:@"Lucida"]) ((NSControl *)v).font = iw_lucida(13, NO);
    });
    [buttons sortUsingComparator:^NSComparisonResult(NSButton *a, NSButton *b) { return NSMinX(a.frame) < NSMinX(b.frame) ? NSOrderedAscending : NSOrderedDescending; }];
    const CGFloat wide[2] = {92, 137};                                                   // Cancel, Create Account
    for (NSUInteger i = 0; i < buttons.count && i < 2; i++) {
        if (![buttons[i].font.fontName hasPrefix:@"Lucida"]) buttons[i].font = iw_lucida(13, NO);
        ip_cell_button(buttons[i]);                                                      // else Cancel draws AppKit's bezel over ours until a reopen
        if (i == 1) ip_mark_blue(buttons[i]);                                            // Create Account
        NSLayoutConstraint *k = [buttons[i].widthAnchor constraintEqualToConstant:wide[i] - 14];
        k.priority = NSLayoutPriorityDefaultHigh + 1;
        k.active = YES;
    }
    iw_log([NSString stringWithFormat:@"identity picker: New Person %@ (SL 357x179), %lu buttons", NSStringFromSize(content.frame.size), (unsigned long)buttons.count]);
}
static void ip_style(NSWindow *w) {
    if (!ip_related(w) || !w.contentView) return;
    if (![w.backgroundColor isEqual:iw_gray(237)]) w.backgroundColor = iw_gray(237);      // SL: #ededed round the lists, and behind New Person
    if (!ip_window(w)) { ip_newperson(w); return; }
    ip_geometry(w);
    ip_walk(w.contentView, ^(NSView *v) {
        if ([v isKindOfClass:NSTableView.class]) {
            NSTableView *tv = (NSTableView *)v;
            if (tv.style != NSTableViewStylePlain) tv.style = NSTableViewStylePlain;
            if (![tv.backgroundColor isEqual:NSColor.whiteColor]) { tv.backgroundColor = NSColor.whiteColor; tv.needsDisplay = YES; }
            if (tv.rowHeight != 17) tv.rowHeight = 17;                                   // SL's nib
            if (ip_sidebar(tv) && tv.tableColumns.count == 2 && tv.tableColumns[0].width != 18) {   // SL's sidebar icon column: 16 + 1 a side
                tv.tableColumns[0].minWidth = 18; tv.tableColumns[0].width = 18; [tv sizeLastColumnToFit];
            }
            static int n; if (n++ < 6) {
                NSMutableString *cols = [NSMutableString new];
                for (NSTableColumn *c in tv.tableColumns) {
                    NSCell *dc = [c.dataCell isKindOfClass:NSCell.class] ? c.dataCell : nil;
                    [cols appendFormat:@" [%@ cell %s font %@ %.0f]", c.identifier, dc ? object_getClassName(dc) : "-", dc.font.fontName, dc.font.pointSize];
                }
                iw_log([NSString stringWithFormat:@"identity picker: table %.0f rows %ld rowHeight %.0f views %d cols%@", NSWidth(tv.frame), (long)tv.numberOfRows, tv.rowHeight, (int)tv.subviews.count, cols]);
            }
            for (NSTableColumn *c in tv.tableColumns) {
                NSCell *dc = [c.dataCell isKindOfClass:NSCell.class] ? c.dataCell : nil;
                if (dc.font && ![dc.font.fontName hasPrefix:@"Lucida"]) dc.font = iw_lucida(12, NO);
            }
        } else if ([v isKindOfClass:NSVisualEffectView.class] && !v.hidden) {
            v.hidden = YES;                                                        // the lists' material and the sheet's backdrop: SL is white on #ededed
            if ([v.superview isKindOfClass:NSScrollView.class]) {                  // detached, a material view samples the desktop, not Get Info's white
                NSScrollView *sv = (NSScrollView *)v.superview;
                sv.drawsBackground = YES; sv.backgroundColor = NSColor.whiteColor;
            }
        } else if ([v isKindOfClass:NSSearchField.class]) {
            NSSearchField *f = (NSSearchField *)v;
            if (![f.font.fontName hasPrefix:@"Lucida"]) f.font = iw_lucida(13, NO);
        } else if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).bezelStyle == NSBezelStyleRounded) {
            ip_cell_button((NSButton *)v);
        } else if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).bezelStyle == NSBezelStyleHelpButton) ip_cell_button((NSButton *)v);
    });
}
// ---- NSAlert sheets on Get Info: Sequoia's own pre-Big Sur layout (_layoutStyle 3 → ...WideAppearance:) with SL's
// NSAlertPanel.nib numbers (420 wide, icon {24,16}, text 104..394, 8 between, pills 20/18 off the edges, 12 apart).
// al_app (Screen Sharing, NetAuthAgent): every alert there, sheet or app-modal; app-modal in SL's titled panel (22-pt bar, no title)
static char kAlSL;
static BOOL al_app;
static void na_mark(NSControl *c, NSString *k);
static NSImage *na_icns(NSString *name);
static BOOL al_sheet(NSWindow *w) {                                                      // an alert we restyle
    static Class c;
    if (!c) c = objc_getClass("_NSAlertPanel");
    return c && [w isKindOfClass:c] && objc_getAssociatedObject(w, &kAlSL);
}
static Ivar al_ivar_of(const char *name, const char *type) {
    Ivar v = class_getInstanceVariable(NSAlert.class, name);
    return v && !strcmp(ivar_getTypeEncoding(v), type) ? v : NULL;
}
static void *al_ivar(id o, const char *name, const char *type) { Ivar v = al_ivar_of(name, type); return v && o ? (char *)(__bridge void *)o + ivar_getOffset(v) : NULL; }
static NSLayoutAttribute al_attr(NSLayoutAttribute a) { return a == NSLayoutAttributeLeft ? NSLayoutAttributeLeading : a == NSLayoutAttributeRight ? NSLayoutAttributeTrailing : a; }
static BOOL al_pair(NSLayoutConstraint *k, id x, id y, NSLayoutAttribute a) {
    return al_attr(k.firstAttribute) == a && al_attr(k.secondAttribute) == a && ((k.firstItem == x && k.secondItem == y) || (k.firstItem == y && k.secondItem == x));
}
static void al_font(NSTextField *t, NSFont *f) {                                         // into the attributed string too; SL's text is black
    if (![t isKindOfClass:NSTextField.class] || !f) return;
    t.font = f;
    t.textColor = NSColor.blackColor;
    NSMutableAttributedString *m = t.attributedStringValue.mutableCopy;
    if (!m.length) return;
    [m addAttributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.blackColor} range:NSMakeRange(0, m.length)];
    t.attributedStringValue = m;
}
static id al_obj(NSAlert *a, const char *name, const char *type) { Ivar v = al_ivar_of(name, type); return v ? object_getIvar(a, v) : nil; }
static char kAlIcon;
static void al_prepare(NSAlert *a, NSWindow *p) {                                        // p nil: -layout, app-modal
    NSWindow *w = a.window;
    if (!w || !(al_app || iw_window(p)) || al_sheet(w)) return;
    NSUInteger *style = al_ivar(a, "_layoutStyle", "Q");
    BOOL *done = al_ivar(a, "_layoutDone", "B");
    if (!style || !done || *done || (*style != 0 && *style != 2)) {                      // laid out already, or an unknown style: stock
        iw_log([NSString stringWithFormat:@"alert: left stock (style %ld done %d)", style ? (long)*style : -1L, done ? *done : -1]);
        return;
    }
    *style = 3;
    objc_setAssociatedObject(w, &kAlSL, @(!p), OBJC_ASSOCIATION_RETAIN_NONATOMIC);         // YES: app-modal
    if (al_app) objc_setAssociatedObject(a, &kAlIcon, al_obj(a, "_unbadgedImage", "@\"NSImage\""), OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // the app's own icon, if it set one (layout fills it)
    w.backgroundColor = iw_gray(237);
}
static void al_icon(NSAlert *a) {                                                        // SL's art: the icon, or SL's caution with it badged half size, lower right
    NSImageView *iv = al_obj(a, "_imageView", "@\"NSImageView\"");
    NSImage *own = objc_getAssociatedObject(a, &kAlIcon);                                // nil: the app's icon
    if (!own && [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.ScreenSharing"]) own = na_icns(@"app-screensharing.icns");
    NSImage *caution = a.alertStyle == NSAlertStyleCritical ? na_icns(@"doc-CoreTypes-AlertCautionIcon.icns") : nil;
    if (![iv isKindOfClass:NSImageView.class] || !own.isValid || (a.alertStyle == NSAlertStyleCritical && !caution.isValid)) return;
    iv.image = caution ? [NSImage imageWithSize:NSMakeSize(64, 64) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [caution drawInRect:r]; [own drawInRect:NSMakeRect(32, 0, 32, 32)]; return YES;
    }] : own;
}
static void al_finish(NSAlert *a) {                                                      // SL's opaque #ededed, not the material; the cell draws the buttons whole
    NSWindow *w = a.window;
    if (!al_sheet(w)) return;
    for (NSView *v in w.contentView.superview.subviews) if ([v isKindOfClass:NSVisualEffectView.class] && !v.hidden) v.hidden = YES;
    ip_walk(w.contentView, ^(NSView *v) {
        if (![v isKindOfClass:NSButton.class] || ((NSButton *)v).bezelStyle != NSBezelStyleRounded) return;
        ip_cell_button((NSButton *)v);
        if (al_app) na_mark((NSButton *)v, @"push");                                     // netauth's cells there (Get Info's aren't hooked)
    });
    if (al_app) al_icon(a);
    if ([objc_getAssociatedObject(w, &kAlSL) boolValue] && (w.styleMask & NSWindowStyleMaskFullSizeContentView)) {   // laid out as the sheet; then a plain
        CGFloat h = NSHeight(w.contentView.frame);                                       // titled window (titlebar.m's "app": SL's 22-pt bar) around it, top kept
        w.titlebarAppearsTransparent = NO;
        w.titleVisibility = NSWindowTitleVisible;
        w.styleMask &= ~NSWindowStyleMaskFullSizeContentView;                            // last: its re-tile asks titlebar.m for the bar's height
        NSRect f = w.frame;
        CGFloat d = h - NSHeight(w.contentView.frame);
        if (fabs(d) >= 0.5) [w setFrame:NSMakeRect(NSMinX(f), NSMinY(f) - d, NSWidth(f), NSHeight(f) + d) display:NO];   // AppKit's 28-pt sum, not 22
    }
}
@interface TPS_NSAlert_al : NSAlert @end
@implementation TPS_NSAlert_al
- (void)beginSheetModalForWindow:(NSWindow *)p completionHandler:(void (^)(NSModalResponse))h { al_prepare(self, p); ZKOrig(void, p, h); al_finish(self); }
- (void)beginSheetModalForWindow:(NSWindow *)p modalDelegate:(id)d didEndSelector:(SEL)s contextInfo:(void *)c { al_prepare(self, p); ZKOrig(void, p, d, s, c); al_finish(self); }
- (void)_buildLayoutConstraintsForWideAppearance:(NSMutableArray *)cons views:(NSDictionary *)views metrics:(NSDictionary *)m title:(id)t formattedMessage:(id)f numButtons:(NSUInteger)n hasSecond:(BOOL)s {
    if (!al_sheet(self.window) || ![cons isKindOfClass:NSMutableArray.class] || ![m isKindOfClass:NSDictionary.class] || ![views isKindOfClass:NSDictionary.class])
        return ZKOrig(void, cons, views, m, t, f, n, s);
    NSView *(^view)(NSString *) = ^NSView *(NSString *k) { id v = views[k]; return [v isKindOfClass:NSView.class] ? v : nil; };
    NSTextField *msg = (NSTextField *)view(@"messageField"), *info = (NSTextField *)view(@"informationField");
    NSMutableDictionary *sl = [m mutableCopy];
    [sl addEntriesFromDictionary:@{@"ImageToTextXSpacing": @18, @"TitleToMessageYSpacing": @8, @"BelowMessageTextYSpacing": @24, @"TitleToEdgeMinYSpacing": @16, @"InterButtonXSpacing": @12}];
    NSUInteger from = cons.count;
    ZKOrig(void, cons, views, sl, t, f, n, s);
    NSView *img = view(@"imageView"), *first = view(@"first"), *content = view(@"contentView");
    if (!msg || !img || !first || !content || cons.count < from) return;
    for (NSLayoutConstraint *k in [cons subarrayWithRange:NSMakeRange(from, cons.count - from)]) {   // Margin's four uses differ in SL; text top = icon top
        if (![k isKindOfClass:NSLayoutConstraint.class]) continue;
        id other = k.firstItem == msg ? k.secondItem : k.firstItem;                     // the button under the text (views' "third" is the middle one)
        if (al_pair(k, img, content, NSLayoutAttributeLeading)) k.constant = copysign(24, k.constant);
        else if (al_pair(k, img, content, NSLayoutAttributeTop)) k.constant = copysign(16, k.constant);
        else if (al_pair(k, msg, content, NSLayoutAttributeTrailing)) k.constant = copysign(28, k.constant);
        else if (al_pair(k, first, content, NSLayoutAttributeBottom)) k.constant = copysign(18, k.constant);
        else if (al_pair(k, img, msg, NSLayoutAttributeCenterY)) [cons removeObject:k];
        else if ([other isKindOfClass:NSButton.class] && al_pair(k, other, msg, NSLayoutAttributeLeading)) k.constant = k.firstItem == other ? -2 : 2;   // its pill under the field's edge, not its glyphs
    }
    [cons addObject:[msg.topAnchor constraintEqualToAnchor:img.topAnchor]];
    [cons addObject:[first.topAnchor constraintGreaterThanOrEqualToAnchor:img.bottomAnchor constant:13]];
    al_font(msg, iw_lucida(13, YES));                                                    // after the build, which sets its own; the font swap loses the bold
    al_font(info, iw_lucida(11, NO));
    double *minw = al_ivar(self, "_minPanelWidth", "d");                                 // ditto its 520; _finishConstraintBasedLayout: reads it next
    if (minw) *minw = 420;
}
@end
static BOOL al_install(void) {                                                           // exact encodings and ivar types, or stock
    Method b1 = class_getInstanceMethod(NSAlert.class, @selector(beginSheetModalForWindow:completionHandler:));
    Method b2 = class_getInstanceMethod(NSAlert.class, @selector(beginSheetModalForWindow:modalDelegate:didEndSelector:contextInfo:));
    Method wd = class_getInstanceMethod(NSAlert.class, NSSelectorFromString(@"_buildLayoutConstraintsForWideAppearance:views:metrics:title:formattedMessage:numButtons:hasSecond:"));
    const char *e1 = b1 ? method_getTypeEncoding(b1) : "", *e2 = b2 ? method_getTypeEncoding(b2) : "", *e3 = wd ? method_getTypeEncoding(wd) : "";
    BOOL ok = !strcmp(e1, "v32@0:8@16@?24") && !strcmp(e2, "v48@0:8@16@24:32^v40") && !strcmp(e3, "v68@0:8@16@24@32@40@48Q56B64") && objc_getClass("_NSAlertPanel")
           && al_ivar_of("_layoutStyle", "Q") && al_ivar_of("_layoutDone", "B") && al_ivar_of("_minPanelWidth", "d");
    if (!ok) iw_log([NSString stringWithFormat:@"alert: NOT hooked, NSAlert moved — '%s' '%s' '%s'", e1, e2, e3]);
    return ok && ZKSwizzle(TPS_NSAlert_al, NSAlert);
}
@interface TPS_NSAlert_aa : NSAlert @end                                                 // -runModal and NAAlert's own display: [self layout], then the panel
@implementation TPS_NSAlert_aa
- (void)layout { al_prepare(self, nil); ZKOrig(void); al_finish(self); }
@end
static BOOL al_app_install(void) {                                                       // netauth_install's processes
    Method l = class_getInstanceMethod(NSAlert.class, @selector(layout));
    BOOL ok = l && !strcmp(method_getTypeEncoding(l), "v16@0:8") && al_ivar_of("_imageView", "@\"NSImageView\"") && al_ivar_of("_unbadgedImage", "@\"NSImage\"");
    return al_app = ok && al_install() && ZKSwizzle(TPS_NSAlert_aa, NSAlert);
}
// SL showed this picker as its own titled window, not a sheet over Get Info - and Collaboration's nib window already IS
// one (style mask 9, SL's own number): the sheet is nothing but one beginSheet:. Every window it puts up goes through one
// pair, and every way out of them lands on the second:
//   presentWindow:inWindow:ch:  parent ? [parent beginSheet:w completionHandler:^(c){ [w orderOut:]; ch(c); }]
//                                      : { [w center]; ch([NSApp runModalForWindow:w]); }
//   dismissWindow:withCode:     w.sheetParent ? [w.sheetParent endSheet:w returnCode:c]
//                                             : { [NSApp stopModalWithCode:c]; [w orderOut:]; }
// So: show it ourselves and keep the caller's handler on the side (the stock dismiss would take its no-sheetParent branch
// and Finder's handler would never run - the window would close and Get Info would never hear the result). Cancel, Escape,
// Select and Create Account all arrive here. -runModal is NOT the route: it is NSApp's modal loop, which parks Finder's
// default run loop - new Desktop items stop appearing - so the nil-parent branch (New Person, Choose Password) is left
// exactly as it ships, app-modal as SL had it, only marked so ip_newperson() styles it at last.
static void (*ip_present_orig)(id, SEL, id, id, id);
static void (*ip_dismiss_orig)(id, SEL, id, NSInteger);
static char kIpDone;                                                                     // the completion handler, parked on the window
static __weak NSWindow *ip_live;                                                         // the one picker on screen, and the Get Info window it came from
static __weak NSWindow *ip_host;

static void ip_dismiss(id self, SEL _cmd, NSWindow *w, NSInteger code) {
    id h = objc_getAssociatedObject(w, &kIpDone);
    if (!h) { ip_dismiss_orig(self, _cmd, w, code); return; }                            // not ours: New Person and the rest keep Collaboration's own path
    objc_setAssociatedObject(w, &kIpDone, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ip_live = nil; ip_host = nil;
    [w orderOut:nil];
    // one turn later, as AppKit's own endSheet: would: Finder's handler frees the picker, and with it this controller,
    // which is still on the stack here. The block retains it, so it is alive when it runs.
    if (h != NSNull.null) dispatch_async(dispatch_get_main_queue(), ^{ ((void (^)(NSInteger))h)(code); });
}
static void ip_present(id self, SEL _cmd, NSWindow *w, NSWindow *parent, id h) {
    if (!parent) {                                                                       // New Person / Choose Password: Collaboration runs these modal
        objc_setAssociatedObject(w, &kIpMark, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ip_present_orig(self, _cmd, w, parent, h);
        return;
    }
    if (ip_live && ip_live != w) {                                                       // a second request while one is up (ip_blocks refuses Get Info's +)
        [ip_live makeKeyAndOrderFront:nil];
        if (h) { id c = [h copy]; dispatch_async(dispatch_get_main_queue(), ^{ ((void (^)(NSInteger))c)(NSModalResponseCancel); }); }
        return;
    }
    objc_setAssociatedObject(w, &kIpPick, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);      // not by its title: Collaboration's own is "Select a person to share with:"
    objc_setAssociatedObject(w, &kIpDone, h ? [h copy] : (id)NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // theirs is a stack block
    ip_live = w; ip_host = parent;
    [w setFrameAutosaveName:@""];                                                        // its "Identity Picker" autosave restores a remembered frame over SL's 357x248
    w.excludedFromWindowsMenu = YES;                                                     // a sheet was never in Finder's Window menu
    w.collectionBehavior = (w.collectionBehavior & ~NSWindowCollectionBehaviorFullScreenPrimary) | NSWindowCollectionBehaviorFullScreenAuxiliary;   // else Sequoia's green button sends a titled+resizable window to a full-screen Space; SL's zooms it
    ip_style(w);                                                                         // SL's geometry, fonts and art before it is on screen
    [w center];
    [w makeKeyAndOrderFront:nil];
}
// SL's picker was app-modal: no other Finder window takes a click or key while it is up. Refused here instead of in a
// modal loop, so the default run loop keeps running. AppKit's own modal (New Person) passes.
static BOOL ip_blocks(NSWindow *w) {
    NSWindow *p = ip_live;
    if (!p || !w || !p.isVisible || NSApp.modalWindow || w.worksWhenModal || w.level > NSFloatingWindowLevel) return NO;
    for (NSWindow *x = w; x; x = x.parentWindow) if (ip_related(x)) return NO;
    return YES;
}
// a menu item's target under AppKit's app-modal rule (its -targetForAction:to:from: in runModalForWindow:): the picker's
// responders, delegate and worksWhenModal objects only; NSApp, its delegate and other windows' targets go dark
static BOOL ip_menu_refuses(id r) {
    NSWindow *p = ip_live;
    if (!r || !p.isVisible || NSApp.modalWindow) return NO;
    if ([r respondsToSelector:@selector(worksWhenModal)] && ((BOOL (*)(id, SEL))objc_msgSend)(r, @selector(worksWhenModal))) return NO;
    if ([r isKindOfClass:NSWindow.class]) return ip_blocks(r);
    if ([r isKindOfClass:NSView.class]) return ip_blocks(((NSView *)r).window);
    for (NSWindow *w in NSApp.windows) if (ip_related(w)) {
        if (w.delegate == r) return NO;
        for (NSResponder *c = w.firstResponder; c; c = c.nextResponder) if (c == r) return NO;
    }
    return YES;
}
static void ip_front(void) { dispatch_async(dispatch_get_main_queue(), ^{ [ip_live makeKeyAndOrderFront:nil]; }); }   // after the caller's own orderFront:
@interface TPS_NSApplication_info : NSApplication @end
@implementation TPS_NSApplication_info
- (void)sendEvent:(NSEvent *)e {
    const NSEventMask down = NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown,
        rest = NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp | NSEventMaskOtherMouseUp | NSEventMaskLeftMouseDragged | NSEventMaskRightMouseDragged | NSEventMaskOtherMouseDragged | NSEventMaskScrollWheel;
    NSEventMask m = ip_live ? NSEventMaskFromType(e.type) : 0;
    if ((m & (down | rest)) && ip_blocks(e.window)) {
        if (m & down) { NSBeep(); ip_front(); }
        return;
    }
    ZKOrig(void, e);
}
- (id)targetForAction:(SEL)a to:(id)t from:(id)s {               // NSMenu validates and sends through here; buttons keep theirs
    id r = ZKOrig(id, a, t, s);
    if (a == @selector(terminate:) || a == @selector(hide:) || a == @selector(hideOtherApplications:) || a == @selector(unhideAllApplications:)
        || a == @selector(orderFrontStandardAboutPanel:) || [NSStringFromSelector(a) containsString:@"About"]) return r;   // the app menu stays live (user's call over SL's modal session); Finder's About is its own action
    return [s isKindOfClass:NSMenuItem.class] && ip_menu_refuses(r) ? nil : r;
}
@end
@interface TPS_NSWindow_info : NSWindow @end
@implementation TPS_NSWindow_info
- (void)makeKeyWindow { if (ip_blocks(self)) { ip_front(); return; } ZKOrig(void); }   // Cmd-`, the Window menu, a new window
@end
static void ip_hook_picker(void) {
    static BOOL done;
    if (done) return;
    Class c = objc_getClass("IdentityPickerInternal");
    if (!c) return;                                                                      // Collaboration is not loaded yet: ip_image_added calls back
    Method p = class_getInstanceMethod(c, NSSelectorFromString(@"presentWindow:inWindow:completionHandler:"));
    Method d = class_getInstanceMethod(c, NSSelectorFromString(@"dismissWindow:withCode:"));
    const char *pe = p ? method_getTypeEncoding(p) : "", *de = d ? method_getTypeEncoding(d) : "";
    done = YES;
    if (strcmp(pe, "v40@0:8@16@24@?32") || strcmp(de, "v32@0:8@16q24")) {                // a future Collaboration: leave Finder's sheet alone
        iw_log([NSString stringWithFormat:@"identity picker: NOT detached, signatures moved — present '%s' dismiss '%s'", pe, de]);
        return;
    }
    ip_present_orig = (void (*)(id, SEL, id, id, id))method_getImplementation(p);
    ip_dismiss_orig = (void (*)(id, SEL, id, NSInteger))method_getImplementation(d);
    method_setImplementation(p, (IMP)ip_present);
    method_setImplementation(d, (IMP)ip_dismiss);
    iw_log(@"identity picker: detached presentation installed (SL's own titled window, not a sheet; app-modal by refusal, not a modal loop)");
}
static void ip_image_added(const struct mach_header *mh, intptr_t slide) {       // Finder loads Collaboration only when the picker is first opened
    Dl_info info;
    if (!dladdr(mh, &info) || !info.dli_fname || !strstr(info.dli_fname, "Collaboration")) return;
    dispatch_async(dispatch_get_main_queue(), ^{ ip_hook_picker(); });
}
static void ip_install(void) {
    ip_hook_picker();
    _dyld_register_func_for_add_image(ip_image_added);
    [NSNotificationCenter.defaultCenter addObserverForName:NSWindowWillCloseNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        NSWindow *w = ip_live;                                                           // Get Info closed under it (a sheet could never be left behind):
        if (!w || note.object != ip_host || !ip_dismiss_orig) return;                    // cancel through their own chokepoint, so Finder's handler still runs
        ((void (*)(id, SEL, id, NSInteger))objc_msgSend)(w.delegate, NSSelectorFromString(@"dismissWindow:withCode:"), w, NSModalResponseCancel);
    }];
    for (NSNotificationName n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResizeNotification, NSWindowDidUpdateNotification])   // modal / sheet: it never becomes key in a harness, and its rows arrive late
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSWindow *w = note.object;
            if (!ip_related(w)) return;
            ip_style(w);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ ip_style(w); });   // its rows arrive a beat later
        }];
}

void infowindow_install(void) {
    ip_install();
    BOOL modal = ZKSwizzle(TPS_NSApplication_info, NSApplication) && ZKSwizzle(TPS_NSWindow_info, NSWindow);   // the picker app-modal
    BOOL cell = ZKSwizzle(TPS_NSButtonCell_info, NSButtonCell) && ZKSwizzle(TPS_NSButton_info, NSButton);
    BOOL button = objc_getClass("TButton") && ZKSwizzle(TPS_TButton_info, TButton);
    BOOL stack = objc_getClass("TInfoWindowStackView") && ZKSwizzle(TPS_TInfoWindowStackView, TInfoWindowStackView);
    BOOL comments = objc_getClass("TInfoWindowCommentsViewController") && ZKSwizzle(TPS_TInfoWindowCommentsViewController, TInfoWindowCommentsViewController);
    BOOL dates = objc_getClass("TDateTextField") && ZKSwizzle(TPS_TDateTextField, TDateTextField);
    BOOL rows = objc_getClass("TTitleAndValueView") && ZKSwizzle(TPS_TTitleAndValueView, TTitleAndValueView);
    BOOL scroll = ZKSwizzle(TPS_NSScrollView_info, NSScrollView);
    BOOL controls = ZKSwizzle(TPS_NSPopUpButtonCell_info, NSPopUpButtonCell) && ZKSwizzle(TPS_NSTextFieldCell_info, NSTextFieldCell) && ZKSwizzle(TPS_NSTableHeaderView_info, NSTableHeaderView)
        && ZKSwizzle(TPS_NSTableView_info, NSTableView) && ZKSwizzle(TPS_NSTableHeaderCell_info, NSTableHeaderCell) && (!objc_getClass("TEditTextField") || ZKSwizzle(TPS_TEditTextField_info, TEditTextField))
        && (!objc_getClass("NSSegmentItemBezelView") || ZKSwizzle(TPS_NSSegmentItemBezelView_info, NSSegmentItemBezelView))
        && (!objc_getClass("TSegmentedControl") || ZKSwizzle(TPS_TSegmentedControl_info, TSegmentedControl));
    BOOL lines = objc_getClass("_NSBoxSeparatorView") && ZKSwizzle(TPS__NSBoxSeparatorView_info, _NSBoxSeparatorView) && ZKSwizzle(TPS_NSSplitView_info, NSSplitView);
    BOOL images = ZKSwizzle(TPS_NSImage_named, NSImage) && objc_getClass("TPrivsTableNameCellView") && ZKSwizzle(TPS_TPrivsTableNameCellView, TPrivsTableNameCellView);
    BOOL alert = al_install();
    // SL has no tags field: the plain header (icon, name, size, modified) instead of the tagging one
    Class tag = objc_getClass("TInfoWindowTaggingHeaderViewController"), simple = objc_getClass("TInfoWindowSimpleHeaderViewController");
    Method m = tag ? class_getClassMethod(tag, @selector(controller)) : NULL;
    BOOL header = m && simple && class_getClassMethod(simple, @selector(controller)) != m;
    if (header) method_setImplementation(m, imp_implementationWithBlock(^id(id cls) { return ((id (*)(id, SEL))objc_msgSend)(simple, @selector(controller)); }));
    iw_log([NSString stringWithFormat:@"install: infowindow NSButtonCell %@ TButton %@ TInfoWindowStackView %@ comments %@ header %@ dates %@ rows %@ scroll %@ sl-images %@ sl-controls %@ picker-lines %@ alert %@ picker-modal %@",
            cell ? @"OK" : @"FAILED", button ? @"OK" : @"FAILED", stack ? @"OK" : @"FAILED", comments ? @"OK" : @"FAILED", header ? @"OK" : @"FAILED",
            dates ? @"OK" : @"FAILED", rows ? @"OK" : @"FAILED", scroll ? @"OK" : @"FAILED", images ? @"OK" : @"FAILED", controls ? @"OK" : @"FAILED", lines ? @"OK" : @"FAILED", alert ? @"OK" : @"FAILED", modal ? @"OK" : @"FAILED"]);
}

#pragma mark - bottombar

static id bb_kv(id o, NSString *k) { @try { return [o valueForKey:k]; } @catch (__unused NSException *e) { return nil; } }
static BOOL bb_ours(NSWindow *w) { return [tb_kind(w) isEqualToString:@"unified"]; }
static BOOL bb_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }
static NSFont *bb_font(void) { return [NSFont fontWithName:@"LucidaGrande" size:cv_service ? 13 : 11]; }

// a bar's background: SL's 1-px column art across, its last row below if the bar runs taller
@interface TPSBarBackground : NSView
@property (copy) NSString *art;
@property BOOL arranged;                                // SL's keep-arranged badge (the status bar's 2x2 squares)
@end
@implementation TPSBarBackground
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {
    NSArray *names = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    for (NSString *n in names) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSApplicationDidResignActiveNotification object:nil];
    if (!self.window) return;
    for (NSString *n in names) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stateChanged) name:n object:self.window];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stateChanged) name:NSApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stateChanged) name:NSApplicationDidResignActiveNotification object:nil];
}
- (void)stateChanged {
    self.needsDisplay = YES;
    for (NSView *v in self.superview.subviews) if (v != self) [v setNeedsDisplay:YES];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"TPSBarStateChanged" object:self];
}
- (void)drawRect:(NSRect)r {
    if ([self.art isEqualToString:@"panelpath"]) {        // SL's panel path strip: a #a9a9a9 line over #e5ecf8
        [[NSColor colorWithSRGBRed:0xe5 / 255.0 green:0xec / 255.0 blue:0xf8 / 255.0 alpha:1] setFill]; NSRectFill(self.bounds);
        [[NSColor colorWithWhite:0xa9 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(0, 0, NSWidth(self.bounds), 1));
        return;
    }
    NSImage *img = [TPSCarousel pixelArt:[NSString stringWithFormat:@"%@-%@", self.art, bb_active(self.window) ? @"active" : @"inactive"]];
    if (!img) return;
    CGFloat h = img.size.height, W = NSWidth(self.bounds);
    NSDictionary *hints = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [img drawInRect:NSMakeRect(0, 0, W, h) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:hints];
    if (NSHeight(self.bounds) > h)
        [img drawInRect:NSMakeRect(0, h, W, NSHeight(self.bounds) - h) fromRect:NSMakeRect(0, 0, 1, 1) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:hints];
    if (self.arranged)                                    // SL: 16x16 at x 6, centred on the art (4 under the line; 2 in the 20-pt bar)
        [[TPSCarousel pixelArt:@"statusbar-keeparranged"] drawInRect:NSMakeRect(6, floor((h - 16) / 2), 16, 16) fromRect:NSZeroRect
                                                          operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:hints];
    NSView *c = self.window.contentView;                  // the window's bottom bar carries SL's grip, 4 in from the corner
    NSRect f = [self convertRect:self.bounds toView:nil], cb = [c convertRect:c.bounds toView:nil];
    if (c && NSMaxX(f) >= NSMaxX(cb) - 1 && NSMinY(f) <= NSMinY(cb) + 1)
        [[TPSCarousel pixelArt:@"growbox"] drawInRect:NSMakeRect(W - 4 - 11, NSHeight(self.bounds) - 4 - 11, 11, 11) fromRect:NSZeroRect
                                           operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:hints];
}
@end

static TPSBarBackground *bb_background(NSView *host, NSString *art) {
    TPSBarBackground *bg = nil;
    for (NSView *v in host.subviews) if ([v isKindOfClass:TPSBarBackground.class]) bg = (TPSBarBackground *)v;
    if (!bg) {
        bg = [[TPSBarBackground alloc] initWithFrame:host.bounds];
        bg.art = art;
        bg.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [host addSubview:bg positioned:NSWindowBelow relativeTo:nil];
    }
    if (!NSEqualRects(bg.frame, host.bounds)) bg.frame = host.bounds;
    return bg;
}

static const CGFloat kStatusBarHeight = 24, kStatusBarTopHeight = 20, kPathBarHeight = 23;
static char kDumpedKey;

// SL's -[TStatusBarController updateImageViews]: kept arranged = icon view with iconViewArrangeBy neither 0 (none) nor 2 (grid)
static BOOL bb_arranged(id c) {
    int a = [bb_kv(bb_kv(bb_kv(c, @"delegate"), @"viewSettings"), @"iconViewArrangeBy") intValue];
    return [bb_kv(c, @"viewStyle") intValue] == 0x69636E76 && a != 0 && a != 2;           // 'icnv'
}
static NSHashTable *bb_bars;                                   // weak: every status bar, for arrangement changes
static void bb_badge(NSViewController *c) {
    NSView *host = bb_kv(c, @"visualEffectView") ?: (c.isViewLoaded ? c.view : nil);
    BOOL on = bb_arranged(c);
    for (TPSBarBackground *bg in host.subviews)
        if ([bg isKindOfClass:TPSBarBackground.class] && bg.arranged != on) { bg.arranged = on; bg.needsDisplay = YES; }
}

static void bb_status_text(NSTextField *t) {
    if (!t) return;
    BOOL active = bb_active(t.window);
    NSShadow *emboss = [NSShadow new];
    emboss.shadowOffset = NSMakeSize(0, -1); emboss.shadowBlurRadius = 0; emboss.shadowColor = [NSColor colorWithWhite:1 alpha:0.33];
    if (![t.font.fontName isEqualToString:@"LucidaGrande"]) t.font = bb_font();
    t.textColor = active ? NSColor.blackColor : [NSColor colorWithWhite:0 alpha:0.54];
    t.shadow = emboss;
}

// SL's status bar runs under the sidebar too: the sidebar's rows and scroller stop above it
static CGFloat bb_bottom_bar(NSWindow *w) {
    for (NSView *v in w.contentView.subviews)
        if ([NSStringFromClass(v.class) isEqualToString:@"TStatusBar"] && !v.hiddenOrHasHiddenAncestor && NSMinY([v convertRect:v.bounds toView:nil]) < 1) return NSHeight(v.frame);
    return 0;
}
static char kAppKitInsetsKey;
static NSScrollView *bb_sidebar_scroll(NSView *v) {
    if ([NSStringFromClass(v.class) isEqualToString:@"TSidebarScrollView"]) return (NSScrollView *)v;
    for (NSView *s in v.subviews) { NSScrollView *f = bb_sidebar_scroll(s); if (f) return f; }
    return nil;
}
static void bb_sidebar_inset(NSWindow *w) {
    NSScrollView *sv = bb_ours(w) ? bb_sidebar_scroll(w.contentView) : nil;
    NSValue *v = sv ? objc_getAssociatedObject(sv, &kAppKitInsetsKey) : nil;
    if (sv) [sv setContentInsets:v ? v.edgeInsetsValue : sv.contentInsets];
}

static const CGFloat kSliderTrack = 78, kSliderKnob = 11, kSliderArt = 12, kSliderTop = 7, kSliderRight = 24;

@interface TPSStatusSliderCell : NSSliderCell @end
@implementation TPSStatusSliderCell
// the track: 78 wide ending 24 from the bar's right edge, its art 7 under the bar's top (kept inside the control)
- (NSRect)tps_track {
    NSView *c = self.controlView, *bar = c;
    while (bar && ![NSStringFromClass(bar.class) isEqualToString:@"TStatusBar"]) bar = bar.superview;
    NSRect b = c.bounds;
    CGFloat right = NSMaxX(b) - 3, top = floor((NSHeight(b) - kSliderArt) / 2);
    if (bar) {
        NSPoint p = [c convertPoint:NSMakePoint(NSWidth(bar.bounds) - kSliderRight, bar.isFlipped ? kSliderTop : NSHeight(bar.bounds) - kSliderTop) fromView:bar];
        right = MIN(NSMaxX(b), MAX(kSliderTrack, p.x));
        top = MIN(MAX(0, c.isFlipped ? p.y : NSHeight(b) - p.y), NSHeight(b) - kSliderArt);
    }
    return NSMakeRect(right - kSliderTrack, c.isFlipped ? top : NSHeight(b) - top - kSliderArt, kSliderTrack, kSliderArt);
}
- (CGFloat)knobThickness { return kSliderKnob; }
- (NSRect)barRectFlipped:(BOOL)f { return [self tps_track]; }
- (NSRect)knobRectFlipped:(BOOL)f {
    NSRect t = [self tps_track];
    double range = self.maxValue - self.minValue, q = range > 0 ? (self.doubleValue - self.minValue) / range : 0;
    return NSMakeRect(round(NSMinX(t) + q * (NSWidth(t) - kSliderKnob)), NSMinY(t), kSliderKnob, kSliderArt);
}
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    NSString *st = bb_active(v.window) ? @"active" : @"inactive";
    NSRect t = [self tps_track], k = [self knobRectFlipped:v.isFlipped];
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    void (^piece)(NSString *, NSRect) = ^(NSString *n, NSRect r) {
        [[TPSCarousel pixelArt:[NSString stringWithFormat:@"statusslider-%@-%@", st, n]] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    };
    piece(@"fill", NSInsetRect(t, 6, 0));
    piece(@"left", NSMakeRect(NSMinX(t), NSMinY(t), 6, kSliderArt));
    piece(@"right", NSMakeRect(NSMaxX(t) - 6, NSMinY(t), 6, kSliderArt));
    piece(@"knob", k);
}
@end

// SL's drawing on Finder's own cell class (TNotifyingSliderCell posts the will/did-change notifications that put the icon
// view into its live-resize mode while the knob's dragged): a runtime subclass of whatever cell Finder made
static Class bb_slider_class(Class base) {
    if ([base instancesRespondToSelector:@selector(tps_track)]) return base;
    NSString *name = [@"TPSStatusSlider_" stringByAppendingString:NSStringFromClass(base)];
    Class c = NSClassFromString(name);
    if (c) return c;
    c = objc_allocateClassPair(base, name.UTF8String, 0);
    for (NSString *sel in @[@"tps_track", @"knobThickness", @"barRectFlipped:", @"knobRectFlipped:", @"drawWithFrame:inView:"]) {
        Method m = class_getInstanceMethod(TPSStatusSliderCell.class, NSSelectorFromString(sel));
        class_addMethod(c, method_getName(m), method_getImplementation(m), method_getTypeEncoding(m));
    }
    objc_registerClassPair(c);
    return c;
}

// Finder's own slider keeps its target/action and value; only its cell is SL's (a custom cell = AppKit's cell drawing path),
// and it sits where SL's does once Finder's stack has laid it out (its 78-pt track 3 in from its right edge). SL shows it only
// on the bottom bar: hidden while the toolbar is (the status bar's then under the title)
static void bb_status_slider(NSView *v, NSView *bar, id controller, BOOL top) {
    if ([v isKindOfClass:NSSlider.class]) {
        NSSlider *sl = (NSSlider *)v; NSSliderCell *o = sl.cell;
        BOOL show = !top && [bb_kv(controller, @"showIconSizeSlider") boolValue];
        if (sl.hidden == show) sl.hidden = !show;
        if (![o respondsToSelector:@selector(tps_track)]) {
            NSSliderCell *n = [bb_slider_class(o.class) new];
            n.controlSize = o.controlSize; n.sliderType = o.sliderType; n.minValue = o.minValue; n.maxValue = o.maxValue; n.doubleValue = o.doubleValue;
            n.altIncrementValue = o.altIncrementValue; n.continuous = o.isContinuous; n.enabled = o.isEnabled; n.tag = o.tag;
            n.target = o.target; n.action = o.action;
            sl.cell = n;
        }
        if (sl.hiddenOrHasHiddenAncestor || !sl.superview) return;
        NSRect f = sl.frame;
        CGFloat want = [sl.superview convertPoint:NSMakePoint(NSWidth(bar.bounds) - kSliderRight + 3, 0) fromView:bar].x;
        if (fabs(NSMaxX(f) - want) > 0.25 && NSWidth(f) >= kSliderTrack + 3) { f.origin.x = want - NSWidth(f); sl.frame = f; }
        return;
    }
    for (NSView *s in v.subviews) bb_status_slider(s, bar, controller, top);
}

BOOL tl_pill_active(NSWindow *w);                                              // the toolbar pill's motion (toolbar section)
@interface TPS_TStatusBarController : NSViewController @end
@implementation TPS_TStatusBarController
- (void)viewDidLayout {
    ZKOrig(void);
    NSWindow *w = self.view.window;
    if (!bb_ours(w)) return;
    NSView *fx = bb_kv(self, @"visualEffectView"), *sep = bb_kv(self, @"topSeparatorView");
    if (sep && !sep.hidden) sep.hidden = YES;
    BOOL top = w.toolbar && !w.toolbar.isVisible;                   // toolbar hidden: SL puts it under the title, flat
    TPSBarBackground *bg = bb_background(fx ?: self.view, top ? @"statusbartop" : @"statusbar");
    if (![bg.art isEqualToString:top ? @"statusbartop" : @"statusbar"]) { bg.art = top ? @"statusbartop" : @"statusbar"; bg.needsDisplay = YES; }
    [bb_bars addObject:self];
    bb_badge(self);
    NSTextField *text = bb_kv(bb_kv(self, @"statusTextFldController"), @"view");
    if ([text isKindOfClass:NSTextField.class]) {
        bb_status_text(text);
        [[NSNotificationCenter defaultCenter] removeObserver:self name:@"TPSBarStateChanged" object:nil];
        __weak NSTextField *wt = text;
        [[NSNotificationCenter defaultCenter] addObserverForName:@"TPSBarStateChanged" object:bg queue:nil usingBlock:^(NSNotification *n) { bb_status_text(wt); }];
        for (NSView *v in text.superview.subviews)            // Sequoia's read-only pencil: not part of SL's bar
            if ([NSStringFromClass(v.class) isEqualToString:@"TImageView"] && v.alphaValue > 0) v.alphaValue = 0;
    }
    NSLayoutConstraint *h = bb_kv(self, @"statusBarHeightConstraint");
    CGFloat want = top ? kStatusBarTopHeight : kStatusBarHeight;
    if (h && h.constant != want) h.constant = want;
    bb_sidebar_inset(w);
    bb_status_slider(self.view, self.view, self, top);
    growbox_refresh(w);
    if (!objc_getAssociatedObject(w, &kDumpedKey)) {
        objc_setAssociatedObject(w, &kDumpedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak NSWindow *ww = w;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (ww) tps_dump_window(ww); });
    }
}
- (void)updateImageViews { ZKOrig(void); bb_badge(self); }    // Finder's: view style, target, search, population, node changes
@end

@interface TPS_TPathBarController : NSViewController @end
@implementation TPS_TPathBarController
+ (double)defaultPathBarHeight { return kPathBarHeight; }
- (void)viewDidLayout {
    ZKOrig(void);
    if (!bb_ours(self.view.window)) return;
    NSView *pc = bb_kv(self, @"pathControl");
    for (NSView *v in self.view.subviews)
        if (v != pc && ![v isKindOfClass:TPSBarBackground.class] && ([v isKindOfClass:NSVisualEffectView.class] || [v isKindOfClass:NSBox.class]
            || [NSStringFromClass(v.class) containsString:@"Separator"]) && !v.hidden) v.hidden = YES;
    bb_background(self.view, @"pathbar");
    [pc setNeedsDisplay:YES];
    growbox_refresh(self.view.window);
}
@end

static BOOL bb_path_on(NSView *v) { return cv_service ? sp_fwin(v) : bb_ours(v.window); }   // the service: Finder's Save Search panel's search path strip
static BOOL bb_path_cell(NSPathCell *c, NSView *v) { return [v isKindOfClass:NSPathControl.class] && bb_path_on(v); }

// SL's layout: [icon 16][5][name][6][▸ 5][6]…, starting 12 pt in; middle names share what room is left, equally.
// The panel's strip (sl-vm-panel-open-search-list-sel-key): Lucida 13, [icon 16][4][name][5][▸ 5][6]…, 6 pt in
typedef struct { CGFloat icon, text, textW, sep; BOOL cut; } BBItem;
static NSArray<NSPathComponentCell *> *bb_cells(NSPathCell *c) { return c.pathComponentCells ?: @[]; }
static void bb_layout(NSPathCell *c, NSRect f, NSView *v, BBItem *out, NSUInteger n) {
    NSView *bar = v.superview ?: v;
    CGFloat gi = cv_service ? 4 : 5, gs = cv_service ? 5 : 6;
    CGFloat x = NSMinX(f) + MAX(0, (cv_service ? 6 : 12) - [v convertPoint:NSZeroPoint toView:bar].x);      // 12 pt from the bar's edge (the panel: 6)
    NSDictionary *at = @{NSFontAttributeName: bb_font()};
    NSArray *cells = bb_cells(c);
    CGFloat nat[n], total = 0;
    for (NSUInteger i = 0; i < n; i++) {
        nat[i] = ceil([((NSPathComponentCell *)cells[i]).title sizeWithAttributes:at].width);
        total += 16 + gi + nat[i] + (i + 1 < n ? gs + 5 + 6 : 0);
    }
    CGFloat room = NSMaxX(f) - 8 - x, cap = CGFLOAT_MAX;
    if (total > room && n > 2) {          // water-fill the middle names down to a common cap
        CGFloat fixed = total;
        for (NSUInteger i = 1; i + 1 < n; i++) fixed -= nat[i];
        CGFloat avail = MAX(0, room - fixed);
        NSUInteger m = n - 2;
        CGFloat sorted[m];
        for (NSUInteger i = 0; i < m; i++) sorted[i] = nat[i + 1];
        for (NSUInteger i = 0; i < m; i++) for (NSUInteger j = i + 1; j < m; j++) if (sorted[j] < sorted[i]) { CGFloat t = sorted[i]; sorted[i] = sorted[j]; sorted[j] = t; }
        CGFloat used = 0;
        cap = 0;
        for (NSUInteger i = 0; i < m; i++) {
            CGFloat c2 = (avail - used) / (m - i);
            if (sorted[i] > c2) { cap = floor(c2); break; }
            used += sorted[i]; cap = sorted[i];
        }
    }
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat w = (i > 0 && i + 1 < n) ? MIN(nat[i], cap) : nat[i];
        out[i].icon = x; out[i].text = x + 16 + gi; out[i].textW = MAX(0, w); out[i].cut = w < nat[i];
        out[i].sep = out[i].text + out[i].textW + gs;
        x = out[i].sep + 5 + 6;
    }
}

@interface TPS_NSPathCell : NSPathCell @end
@implementation TPS_NSPathCell
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!bb_path_cell(self, v)) return ZKOrig(void, f, v);
    NSArray *cells = bb_cells(self);
    NSUInteger n = cells.count;
    if (!n && !cv_service) return;
    NSView *bar = v.superview ?: v;
    CGFloat top = NSMinY([v convertRect:bar.bounds fromView:bar]);          // the bar's line row, in the control's (flipped) space
    if (!v.isFlipped) top = NSMaxY([v convertRect:bar.bounds fromView:bar]);
    CGFloat iconY = v.isFlipped ? top + 4 : top - 4 - 16, capTop = v.isFlipped ? top + 7 : top - 7;
    NSFont *font = bb_font();
    if (!n) {                                             // SL's panel with nothing selected: its hint, #a7bfe9, 8 pt in
        CGFloat x = NSMinX(f) + MAX(0, 8 - [v convertPoint:NSZeroPoint toView:bar].x), base = v.isFlipped ? capTop + font.capHeight : capTop - font.capHeight;
        [@"Select an item to see its path." drawWithRect:NSMakeRect(x, v.isFlipped ? base - font.ascender : base + font.descender, NSMaxX(f) - x, font.ascender - font.descender) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
                                                 attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0xa7 / 255.0 green:0xbf / 255.0 blue:0xe9 / 255.0 alpha:1]} context:nil];
        return;
    }
    BBItem it[n];
    bb_layout(self, f, v, it, n);
    NSColor *tint = cv_service ? [NSColor colorWithSRGBRed:0xe5 / 255.0 green:0xec / 255.0 blue:0xf8 / 255.0 alpha:1]
                  : bb_active(v.window) ? [NSColor colorWithSRGBRed:0xde / 255.0 green:0xe4 / 255.0 blue:0xea / 255.0 alpha:1] : [NSColor colorWithWhite:237 / 255.0 alpha:1];
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.blackColor};
    NSDictionary *hints = @{NSImageHintInterpolation: @(NSImageInterpolationHigh)};
    for (NSUInteger i = 0; i < n; i++) {
        NSPathComponentCell *pc = cells[i];
        [pc.image drawInRect:NSMakeRect(it[i].icon, iconY, 16, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:hints];
        CGFloat base = v.isFlipped ? capTop + font.capHeight : capTop - font.capHeight;
        NSRect tr = NSMakeRect(it[i].text, v.isFlipped ? base - font.ascender : base + font.descender, it[i].textW, font.ascender - font.descender);
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(tr);
        [pc.title drawWithRect:NSMakeRect(NSMinX(tr), NSMinY(tr), it[i].textW + 200, NSHeight(tr)) options:NSStringDrawingUsesLineFragmentOrigin attributes:at context:nil];
        [NSGraphicsContext restoreGraphicsState];
        if (it[i].cut) {      // SL fades a shortened name out over its last 10 pt
            NSGradient *g = [[NSGradient alloc] initWithStartingColor:[tint colorWithAlphaComponent:0] endingColor:tint];
            [g drawInRect:NSMakeRect(NSMaxX(tr) - 10, NSMinY(tr), 10, NSHeight(tr)) angle:0];
        }
        if (i + 1 < n) [[TPSCarousel pixelArt:@"pathbar-separator"] drawInRect:NSMakeRect(it[i].sep, v.isFlipped ? capTop + 2 : capTop - 2 - 6, 5, 6) fromRect:NSZeroRect
                                                                      operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
    }
}
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { if (!bb_path_cell(self, v)) ZKOrig(void, f, v); }
- (NSPathComponentCell *)pathComponentCellAtPoint:(NSPoint)p withFrame:(NSRect)f inView:(NSView *)v {
    if (!bb_path_cell(self, v)) return ZKOrig(NSPathComponentCell *, p, f, v);
    NSArray *cells = bb_cells(self);
    NSUInteger n = cells.count;
    if (!n) return nil;
    BBItem it[n];
    bb_layout(self, f, v, it, n);
    for (NSUInteger i = 0; i < n; i++) if (p.x >= it[i].icon - 3 && p.x < it[i].sep + 3) return cells[i];
    return nil;
}
- (NSRect)rectOfPathComponentCell:(NSPathComponentCell *)c withFrame:(NSRect)f inView:(NSView *)v {
    if (!bb_path_cell(self, v)) return ZKOrig(NSRect, c, f, v);
    NSArray *cells = bb_cells(self);
    NSUInteger n = cells.count, i = [cells indexOfObjectIdenticalTo:c];
    if (i == NSNotFound) return NSZeroRect;
    BBItem it[n];
    bb_layout(self, f, v, it, n);
    return NSMakeRect(it[i].icon, NSMinY(f), it[i].text + it[i].textW - it[i].icon, NSHeight(f));
}
@end

@interface TPS_NSPathControl : NSPathControl @end
@implementation TPS_NSPathControl
- (BOOL)wantsUpdateLayer { return bb_ours(self.window) ? NO : ZKOrig(BOOL); }
@end

@interface TPS_TBrowserContentViewController : NSViewController @end
@implementation TPS_TBrowserContentViewController
- (NSLayoutConstraint *)makeStatusBarLeadingConstraint {       // SL: the status bar spans the window, sidebar included
    NSLayoutConstraint *c = ZKOrig(NSLayoutConstraint *);
    return [c.firstAnchor isKindOfClass:NSLayoutXAxisAnchor.class] ? [(NSLayoutXAxisAnchor *)c.firstAnchor constraintEqualToAnchor:self.view.leadingAnchor] : c;
}
@end

@interface TPS_TSidebarScrollView_bars : NSScrollView @end
@implementation TPS_TSidebarScrollView_bars
- (void)setContentInsets:(NSEdgeInsets)i {
    if (!bb_ours(self.window)) return ZKOrig(void, i);
    objc_setAssociatedObject(self, &kAppKitInsetsKey, [NSValue valueWithEdgeInsets:i], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat b = bb_bottom_bar(self.window);
    i.bottom += b;
    ZKOrig(void, i);
}
@end

// the path bar's banner at SL's 23 pt, the height Finder lays the files out for
@interface TPS_NSBannerView : NSView @end
@implementation TPS_NSBannerView
- (NSSize)intrinsicContentSize {
    NSSize s = ZKOrig(NSSize);
    if (bb_ours(self.window) && [NSStringFromClass(self.nextResponder.class) containsString:@"TPathBarController"]) s.height = kPathBarHeight;
    return s;
}
@end

// SL: with the toolbar showing the status bar can't be hidden (its menu item is off); with the toolbar hidden it can,
// and bringing the toolbar back brings the status bar with it
static BOOL bb_call_bool(id o, const char *sel) { SEL s = sel_registerName(sel); return [o respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(o, s); }
static BOOL bb_status_logic(void) {
    Class wc = objc_getClass("TBrowserWindowController"), bw = objc_getClass("TBrowserWindow");
    SEL vs = sel_registerName("validateToggleStatusBar:"), ts = @selector(toggleToolbarShown:), cs = sel_registerName("cmdToggleStatusBar:");
    Method vm = wc ? class_getInstanceMethod(wc, vs) : NULL, tm = bw ? class_getInstanceMethod(bw, ts) : NULL;
    if (!vm || !tm || vm == class_getInstanceMethod(class_getSuperclass(wc), vs) || tm == class_getInstanceMethod(class_getSuperclass(bw), ts)) return NO;   // Finder's own, never NSWindow's
    IMP vo = method_getImplementation(vm), to = method_getImplementation(tm);
    method_setImplementation(vm, imp_implementationWithBlock(^BOOL(id me, id item) {
        NSWindow *w = [me window];
        return ((BOOL (*)(id, SEL, id))vo)(me, vs, item) && !(bb_ours(w) && w.toolbar.isVisible && bb_call_bool(me, "isStatusBarVisible"));
    }));
    method_setImplementation(tm, imp_implementationWithBlock(^(NSWindow *me, id sender) {
        ((void (*)(id, SEL, id))to)(me, ts, sender);
        id c = me.windowController;
        if (tl_pill_active(me)) return;                                       // the pill's motion brings it back itself
        if (bb_ours(me) && me.toolbar.isVisible && [c respondsToSelector:cs] && !bb_call_bool(c, "isStatusBarVisible")) ((void (*)(id, SEL, id))objc_msgSend)(c, cs, nil);
    }));
    return YES;
}

// live, like SL's binding on viewSettings.iconViewArrangeBy: Sort By, Use Groups and View Options all land in Finder's setter
static BOOL bb_arrange_hook(void) {
    Class k = objc_getClass("TNodeViewSettings");
    SEL s = sel_registerName("setIconViewArrangeBy:");
    Method m = k ? class_getInstanceMethod(k, s) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m), "v20@0:8i16")) return NO;
    IMP o = method_getImplementation(m);
    bb_bars = [NSHashTable weakObjectsHashTable];
    method_setImplementation(m, imp_implementationWithBlock(^(id me, int a) {
        ((void (*)(id, SEL, int))o)(me, s, a);
        dispatch_async(dispatch_get_main_queue(), ^{ for (NSViewController *c in bb_bars.allObjects) bb_badge(c); });
    }));
    return YES;
}

void bottombar_install(void) {
    BOOL s = objc_getClass("TStatusBarController") && ZKSwizzle(TPS_TStatusBarController, TStatusBarController);
    BOOL p = objc_getClass("TPathBarController") && ZKSwizzle(TPS_TPathBarController, TPathBarController);
    BOOL c = ZKSwizzle(TPS_NSPathCell, NSPathCell) && ZKSwizzle(TPS_NSPathControl, NSPathControl);
    BOOL l = objc_getClass("TBrowserContentViewController") && ZKSwizzle(TPS_TBrowserContentViewController, TBrowserContentViewController);
    BOOL i = objc_getClass("TSidebarScrollView") && ZKSwizzle(TPS_TSidebarScrollView_bars, TSidebarScrollView);
    BOOL b = objc_getClass("NSBannerView") && ZKSwizzle(TPS_NSBannerView, NSBannerView);
    BOOL t = bb_status_logic();
    BOOL r = bb_arrange_hook();
    FILE *log = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (log) { fprintf(log, "%ld install: bottombar TStatusBarController %s TPathBarController %s NSPathCell %s statusbar-leading %s sidebar-inset %s banner %s statusbar-with-toolbar %s arranged-badge %s\n", (long)time(NULL), s ? "OK" : "FAILED", p ? "OK" : "FAILED", c ? "OK" : "FAILED",
                       l ? "OK" : "FAILED", i ? "OK" : "FAILED", b ? "OK" : "FAILED", t ? "OK" : "FAILED", r ? "OK" : "FAILED"); fclose(log); }
}

#pragma mark - sidebar

static const CGFloat kRow = 20, kGroupGap = 5, kIconX = 23, kTextX = 41, kHeaderTextX = 18, kLabelTop = 1.5;

static BOOL sb_in_service;                            // the panel service (savepanel section): FinderKit's FI_ twins, Finder's Save Search panel only
static BOOL sp_fin(id p, const char *how);
static BOOL sb_window(NSWindow *w) { return sb_in_service ? [w respondsToSelector:@selector(isExpanded)] && sp_fin(w, "window") : [tb_kind(w) isEqualToString:@"unified"]; }
static BOOL sb_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static BOOL sb_outline_view(id v) { return sb_is(v, "TSidebarView") || sb_is(v, "FI_TSidebarView"); }
static BOOL sb_item_cell(id v) { return sb_is(v, "TSidebarItemCell") || sb_is(v, "FI_TSidebarItemCell"); }
static NSColor *sb_rgb(int r, int g, int b) { return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1]; }
static NSString *sb_state(NSWindow *w) {
    if (sb_in_service) return !w.isKeyWindow ? @"inactive" : sb_is(w.firstResponder, "FI_TSidebarView") ? @"active" : @"mainnokey";   // SL's key panel: the pale band
    if (!NSApp.isActive || !w.isMainWindow) return @"inactive";
    return w.isKeyWindow ? @"active" : @"mainnokey";
}
static NSOutlineView *sb_outline(NSView *v) {
    for (; v; v = v.superview) if (sb_outline_view(v)) return (NSOutlineView *)v;
    return nil;
}
static NSShadow *sb_shadow(CGFloat white, CGFloat alpha) {
    NSShadow *s = [NSShadow new];
    s.shadowOffset = NSMakeSize(0, sb_in_service ? 1 : -1); s.shadowBlurRadius = 0; s.shadowColor = [NSColor colorWithWhite:white alpha:alpha];   // FinderKit's fields shadow through layers under flipped rows: -1 lands above
    return s;
}
static void sb_text(NSTextField *t, NSString *font, NSColor *color, NSShadow *shadow) {
    if (!t) return;
    if (![t.font.fontName isEqualToString:font] || t.font.pointSize != 11) t.font = [NSFont fontWithName:font size:11];   // SIZE too: AppKit's _updateFont puts systemFont 13 back before every draw and our own mb_ct renames it LucidaGrande, so a name-only check never saw it
    NSColor *drawn = t.attributedStringValue.length ? [t.attributedStringValue attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] : nil;
    if (![t.textColor isEqual:color] || (drawn && ![drawn isEqual:color])) { t.textColor = color; if (drawn) t.stringValue = t.stringValue; }   // a name set later with its own colour
    if (!(t.shadow == shadow || [t.shadow.shadowColor isEqual:shadow.shadowColor])) t.shadow = shadow;
}

static NSMutableDictionary<NSString *, NSString *> *sb_places, *sb_devices;
static void sb_build(void) {
    if (sb_places) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *home = NSHomeDirectory();
    NSMutableDictionary *p = [NSMutableDictionary dictionary], *d = [NSMutableDictionary dictionary];
    NSDictionary *inHome = @{@"Desktop": @"ToolbarDesktopFolderIcon", @"Documents": @"ToolbarDocumentsFolderIcon", @"Downloads": @"ToolbarDownloadsFolderIcon",
                             @"Movies": @"ToolbarMovieFolderIcon", @"Music": @"ToolbarMusicFolderIcon", @"Pictures": @"ToolbarPicturesFolderIcon",
                             @"Public": @"ToolbarPublicFolderIcon", @"Sites": @"ToolbarSitesFolderIcon", @"Library": @"ToolbarLibraryFolderIcon"};
    for (NSString *k in inHome) p[[fm displayNameAtPath:[home stringByAppendingPathComponent:k]]] = inHome[k];
    p[[fm displayNameAtPath:@"/Applications"]] = @"ToolbarAppsFolderIcon";
    p[[fm displayNameAtPath:@"/Applications/Utilities"]] = @"ToolbarUtilitiesFolderIcon";
    p[[fm displayNameAtPath:home]] = @"HomeFolderIcon";
    p[@"iCloud Drive"] = @"iDiskGenericIcon"; p[@"Recents"] = p[@"Recent"] = @"Clock";
    NSArray *keys = @[NSURLVolumeLocalizedNameKey, NSURLVolumeIsInternalKey, NSURLVolumeIsEjectableKey];
    for (NSURL *v in [fm mountedVolumeURLsIncludingResourceValuesForKeys:keys options:NSVolumeEnumerationSkipHiddenVolumes]) {
        NSDictionary *r = [v resourceValuesForKeys:keys error:nil];
        if (r[NSURLVolumeLocalizedNameKey]) d[r[NSURLVolumeLocalizedNameKey]] = [r[NSURLVolumeIsInternalKey] boolValue] ? @"Internal" : [r[NSURLVolumeIsEjectableKey] boolValue] ? @"Removable" : @"External";
    }
    d[@"Network"] = @"GenericNetworkIcon";
    if (!sb_in_service && NSHost.currentHost.localizedName) d[NSHost.currentHost.localizedName] = @"com.apple.macbookpro-15-unibody";
    sb_places = p; sb_devices = d;
}
static NSString *sb_symbol(NSImage *img) {
    @try { return [[img.representations.firstObject valueForKey:@"_vectorGlyph"] valueForKey:@"_name"]; }
    @catch (__unused NSException *e) { return nil; }
}
// SL's SEARCH FOR: its own canned searches (Finder 10.6's CannedSearches, queries verbatim), as saved searches in Favourites
static NSArray<NSArray<NSString *> *> *sb_searches(void) {
    return @[@[@"Today", @"((InRange(kMDItemLastUsedDate,$time.today,$time.today(+1)) && (!((_kMDItemGroupId = 9))))) && (true)", @"Clock"],
             @[@"Yesterday", @"((InRange(kMDItemLastUsedDate,$time.today(-1),$time.today) && (!((_kMDItemGroupId = 9))))) && (true)", @"Clock"],
             @[@"Past Week", @"((InRange(kMDItemLastUsedDate,$time.this_week,$time.this_week(+1)) && (!((_kMDItemGroupId = 9))))) && (true)", @"Clock"],
             @[@"All Images", @"(((_kMDItemGroupId = 13))) && (true)", @"SmartFolderIcon"],
             @[@"All Movies", @"(((_kMDItemGroupId = 7))) && (true)", @"SmartFolderIcon"],
             @[@"All Documents", @"(((kMDItemContentTypeTree = public.content))) && (true)", @"SmartFolderIcon"]];
}
static NSString *sb_search_icon(NSString *title) {
    for (NSArray *s in sb_searches()) if ([s[0] isEqualToString:title]) return s[2];
    return nil;
}
static NSString *sb_icon_name(NSString *title, NSString *symbol) {
    if (sb_search_icon(title)) return sb_search_icon(title);
    sb_build();
    NSString *s = symbol.lowercaseString;
    if (s) {
        for (NSString *k in @[@"laptop", @"desktopcomputer", @"macbook", @"macmini", @"macpro", @"imac", @"display", @"pc"])
            if ([s containsString:k]) return @"com.apple.macbookpro-15-unibody";
        if ([s hasPrefix:@"house"]) return @"HomeFolderIcon";
        if ([s hasPrefix:@"network"] || [s hasPrefix:@"globe"]) return @"GenericNetworkIcon";
        if ([s hasPrefix:@"clock"]) return @"Clock";
        if ([s hasPrefix:@"icloud"]) return @"iDiskGenericIcon";
        if ([s hasPrefix:@"externaldrive"]) return @"External";
        if ([s hasPrefix:@"internaldrive"]) return @"Internal";
        if ([s hasPrefix:@"opticaldisc"]) return @"CD";
    }
    return sb_places[title] ?: sb_devices[title];
}

static char kMineKey, kSymbolKey;
static BOOL sb_ours(NSImage *img) { return [objc_getAssociatedObject(img, &kMineKey) boolValue]; }
static NSImage *sb_icon(NSString *name) {
    NSImage *i = [TPSCarousel icon:[@"sb-" stringByAppendingString:name]];
    if (i && !sb_ours(i)) objc_setAssociatedObject(i, &kMineKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return i;
}
static void sb_apply_icon(NSTableCellView *cell) {
    NSImageView *iv = cell.imageView;
    if (!iv || !sb_window(cell.window)) return;
    NSString *name = sb_icon_name(cell.textField.stringValue, objc_getAssociatedObject(cell, &kSymbolKey));
    NSImage *img = name ? sb_icon(name) : nil;
    if (img && iv.image != img) { iv.image = img; iv.contentTintColor = nil; }
}

// Finder sets a row's icon itself (sometimes later, async): SL's goes in instead, Finder's symbol kept for ties
@interface TPS_TImageView_sidebar : NSImageView @end
@implementation TPS_TImageView_sidebar
- (void)setImage:(NSImage *)img {
    NSTableCellView *cell = (NSTableCellView *)self.superview;
    if (img && !sb_ours(img) && sb_item_cell(cell) && cell.imageView == self) {
        NSString *sym = sb_symbol(img);
        objc_setAssociatedObject(cell, &kSymbolKey, sym, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSString *name = (self.window ? sb_window(self.window) : !sb_in_service) ? sb_icon_name(cell.textField.stringValue, sym) : nil;   // the service: other apps' panels too, so in the gated window only
        NSImage *sl = name ? sb_icon(name) : nil;
        if (sl) { ZKOrig(void, sl); self.contentTintColor = nil; return; }
    }
    ZKOrig(void, img);
}
@end

static BOOL sb_places_shut, sb_search_shut;
static NSString *const kPlacesShutKey = @"TPSSidebarPlacesClosed", *const kSearchShutKey = @"TPSSidebarSearchForClosed";
static CGFloat sb_head_h(void) { return kGroupGap + (sb_search_shut ? 1 : 2) * kRow; }
static BOOL sb_zone(id item, int z) { return [item isKindOfClass:NSNumber.class] && [item intValue] == z; }
static NSArray<NSString *> *sb_extra_places(void) { return @[@"Recent", @"Recents", @"AirDrop", @"Downloads", @"Movies", @"Music", @"Pictures"]; }   // SL's PLACES: Desktop, home, Applications, Documents
static void sb_toggle_shut(NSOutlineView *ov, BOOL places);
@interface TPSSidebarTriangle : NSButton @end
@implementation TPSSidebarTriangle
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return NO; }
- (void)drawRect:(NSRect)r {
    NSOutlineView *ov = sb_outline(self);
    NSInteger row = ov ? [ov rowForView:self] : -1;
    id item = row >= 0 ? [ov itemAtRow:row] : nil;
    BOOL open = sb_zone(item, 2) ? !sb_places_shut : row >= 0 && [ov isItemExpanded:item];
    NSString *f = tw_frame(self, open);
    NSString *art = [NSString stringWithFormat:@"sidebar-tri-%@%@", f, self.isHighlighted && ![f hasPrefix:@"tween"] ? @"-pressed" : @""];
    [[TPSCarousel pixelArt:art] drawInRect:NSMakeRect(0, 0, 13, 13) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
                                     hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
- (void)toggle:(id)sender {                     // Finder's zone toggle is just the outline's expand/collapse (its delegate saves the
    NSEvent *e = NSApp.currentEvent;                // state): through the animator, rows slide. Only from a click on the triangle or a key in
    BOOL click = e.type == NSEventTypeLeftMouseUp && e.window == self.window && NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], NSInsetRect(self.bounds, -3, -3));
    if (!click && !((e.type == NSEventTypeKeyDown || e.type == NSEventTypeKeyUp) && e.window == self.window)) return;   // its window: nothing else may close PLACES (its state is kept)
    NSOutlineView *ov = sb_outline(self); id item = [ov itemAtRow:[ov rowForView:self]];
    if (sb_zone(item, 2)) sb_toggle_shut(ov, YES);
    else if (item && [ov isItemExpanded:item]) [ov.animator collapseItem:item];
    else if (item) [ov.animator expandItem:item];
    self.needsDisplay = YES;
}
@end

// the selected row's band: SL's 20-row gradient across the whole sidebar
@interface TPSSidebarBand : NSView @end
@implementation TPSSidebarBand
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    [[TPSCarousel pixelArt:[@"sidebar-selection-" stringByAppendingString:sb_state(self.window)]] drawInRect:self.bounds fromRect:NSZeroRect
        operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

static void sb_cell_geometry(NSTableCellView *cell);
static NSString *sb_item_title(NSOutlineView *ov, id item);
static NSString *sb_row_title(NSOutlineView *ov, NSInteger row, BOOL views) {   // the row's name: its cell (never from -heightOfRow), else the item
    if (row < 0 || row >= ov.numberOfRows) return nil;
    NSTableCellView *c = views ? [ov viewAtColumn:0 row:row makeIfNecessary:NO] : nil;
    if ([c isKindOfClass:NSTableCellView.class] && c.textField.stringValue.length) return c.textField.stringValue;
    return sb_item_title(ov, [ov itemAtRow:row]);
}
static NSString *sb_item_title(NSOutlineView *ov, id item) {                   // Finder's objectValue is the item's name
    id<NSOutlineViewDataSource> ds = ov.dataSource;
    if ([ds respondsToSelector:@selector(outlineView:objectValueForTableColumn:byItem:)]) {
        id v = [ds outlineView:ov objectValueForTableColumn:ov.tableColumns.firstObject byItem:item];
        if ([v isKindOfClass:NSString.class]) return v;
    }
    for (NSString *sel in @[@"displayName", @"name", @"title"])
        if ([item respondsToSelector:NSSelectorFromString(sel)]) { id t = ((id (*)(id, SEL))objc_msgSend)(item, NSSelectorFromString(sel)); if ([t isKindOfClass:NSString.class]) return t; }
    return nil;
}
static NSHashTable *sb_heads;                                                 // items found to carry SEARCH FOR (the height pass may not know names)
static BOOL sb_search_header_row(NSOutlineView *ov, NSInteger row, BOOL views) {   // the first of SL's searches: SEARCH FOR goes above it
    if (!sb_heads) sb_heads = [NSHashTable weakObjectsHashTable];
    id item = row >= 0 && row < ov.numberOfRows ? [ov itemAtRow:row] : nil;
    BOOL head = row > 0 && sb_search_icon(sb_row_title(ov, row, views)) && !sb_search_icon(sb_row_title(ov, row - 1, views));
    if (!views) return head || [sb_heads containsObject:item];
    if (head && item) [sb_heads addObject:item]; else if (item) [sb_heads removeObject:item];
    return head;
}

// SL's PLACES and SEARCH FOR close apart, but both are Finder's favourites here: favourites stays open and its rows are hidden
// instead (hidden rows keep their indices - Finder maps nodes to rows by its own count); SEARCH FOR keeps its first row for the header
static void sb_apply_shut(NSOutlineView *ov, BOOL animate) {
    NSMutableIndexSet *hide = [NSMutableIndexSet indexSet], *ours = [NSMutableIndexSet indexSet];
    BOOL first = YES;
    for (NSInteger r = 0; r < ov.numberOfRows; r++) {
        id it = [ov itemAtRow:r];
        if (sb_zone(it, 2) && ![ov isItemExpanded:it]) {
            id ds = ov.dataSource;
            if ([ds respondsToSelector:@selector(expandCollapseZone:expand:)]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(ds, @selector(expandCollapseZone:expand:), it, YES);
            else [ov expandItem:it];
            return;                                                           // rows changed: the next layout comes back
        }
        if (!sb_zone([ov parentForItem:it], 2)) continue;
        [ours addIndex:r];
        if (sb_search_icon(sb_item_title(ov, it))) { if (!first && sb_search_shut) [hide addIndex:r]; first = NO; }
        else if (sb_places_shut || [sb_extra_places() containsObject:sb_item_title(ov, it)]) [hide addIndex:r];
    }
    NSMutableIndexSet *show = [ov.hiddenRowIndexes mutableCopy], *add = [hide mutableCopy];
    [show removeIndexes:hide]; [show removeIndexes:[show indexesPassingTest:^BOOL(NSUInteger i, BOOL *stop) { return ![ours containsIndex:i]; }]];
    [add removeIndexes:ov.hiddenRowIndexes];
    if (show.count) [ov unhideRowsAtIndexes:show withAnimation:animate ? NSTableViewAnimationSlideDown : NSTableViewAnimationEffectNone];
    if (add.count) [ov hideRowsAtIndexes:add withAnimation:animate ? NSTableViewAnimationSlideUp : NSTableViewAnimationEffectNone];
}

// SEARCH FOR's header, over the top 25 pt of its first row (5 gap + SL's 20-pt header): clicks there select nothing
@interface TPSSidebarSearchHeader : NSView @property NSTextField *label; @property BOOL armed, pressed; @end
@implementation TPSSidebarSearchHeader
- (BOOL)isFlipped { return YES; }
- (NSRect)tri { return NSMakeRect(6, kGroupGap + 5, 13, 13); }
- (BOOL)inTri:(NSEvent *)e { return NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], NSInsetRect(self.tri, -3, -3)); }
- (void)press:(BOOL)p { if (self.pressed != p) { self.pressed = p; self.needsDisplay = YES; } }
- (void)mouseDown:(NSEvent *)e { self.armed = [self inTri:e]; [self press:self.armed]; }
- (void)mouseDragged:(NSEvent *)e { [self press:self.armed && [self inTri:e]]; }
- (void)mouseUp:(NSEvent *)e {
    BOOL hit = self.armed && [self inTri:e];
    self.armed = NO; [self press:NO];
    if (hit) sb_toggle_shut(sb_outline(self), NO);
}
- (void)drawRect:(NSRect)r {
    NSString *f = tw_frame(self, !sb_search_shut);
    NSString *art = [NSString stringWithFormat:@"sidebar-tri-%@%@", f, self.pressed && ![f hasPrefix:@"tween"] ? @"-pressed" : @""];
    [[TPSCarousel pixelArt:art] drawInRect:self.tri fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
                                     hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

static BOOL sb_group_row(NSTableRowView *rv, NSOutlineView *ov) {
    NSInteger row = [ov rowForView:rv];
    id<NSOutlineViewDelegate> d = ov.delegate;
    return row >= 0 && [d respondsToSelector:@selector(outlineView:isGroupItem:)] && [d outlineView:ov isGroupItem:[ov itemAtRow:row]];
}

static void sb_style_row(NSTableRowView *rv) {
    NSOutlineView *ov = sb_outline(rv.superview);
    if (!ov || !sb_window(rv.window)) return;
    NSString *state = sb_state(rv.window);
    BOOL main = ![state isEqualToString:@"inactive"];
    CGFloat H = NSHeight(rv.bounds);
    if (sb_group_row(rv, ov)) {
        CGFloat off = H - kRow;                                                           // the gap SL leaves above later sections
        NSTextField *t = nil; NSButton *toggle = nil; TPSSidebarTriangle *tri = nil;
        for (NSView *v in rv.subviews) {
            if ([v isKindOfClass:TPSSidebarTriangle.class]) tri = (TPSSidebarTriangle *)v;
            else if ([v isKindOfClass:NSTextField.class]) t = (NSTextField *)v;
            else if ([v isKindOfClass:NSButton.class]) toggle = (NSButton *)v;
            else if (([v isKindOfClass:TPSSidebarBand.class] || [v isKindOfClass:TPSSidebarSearchHeader.class]) && !v.hidden) v.hidden = YES;   // the outline reuses row views when its rows
        }                                                                                // reload (a volume mounts): one that was a selected item's still carries that row's band
        if (tri.hidden) tri.hidden = NO;                                               // and one that was an item's in between had its triangle hidden with AppKit's buttons
        if (toggle && toggle.alphaValue > 0) toggle.alphaValue = 0;                    // Finder's hover chevron: SL shows the triangle
        if (sb_in_service && toggle && !toggle.hidden) toggle.hidden = YES;          // the panel's Plain style: AppKit's disclosure (alpha 0 still hit-tests)
        if (!tri) {
            tri = [[TPSSidebarTriangle alloc] initWithFrame:NSZeroRect];
            tri.bordered = NO; tri.title = @""; tri.target = tri; tri.action = @selector(toggle:);
            [rv addSubview:tri];
        } else if (sb_in_service && rv.subviews.lastObject != tri) [rv addSubview:tri positioned:NSWindowAbove relativeTo:nil];   // AppKit adds its button after ours
        NSRect trf = NSMakeRect(6, rv.isFlipped ? off + 5 : H - off - 5 - 13, 13, 13);
        if (!NSEqualRects(tri.frame, trf)) tri.frame = trf;
        tri.needsDisplay = YES;
        if (t) {
            id item = [ov itemAtRow:[ov rowForView:rv]];                                     // Finder's zones: 1 devices, 2 favorites (SL's PLACES)
            int zone = [item isKindOfClass:NSNumber.class] ? [item intValue] : 0;
            NSString *up = zone == 1 ? @"DEVICES" : zone == 2 ? @"PLACES" : t.stringValue.uppercaseString;
            if (![t.stringValue isEqualToString:up]) t.stringValue = up;
            sb_text(t, @"LucidaGrande-Bold", main ? sb_rgb(0x73, 0x81, 0x92) : sb_rgb(97, 97, 97), sb_shadow(1, main ? 0.39 : 0.33));
            NSFont *f = t.font;
            CGFloat h = ceil(f.ascender - f.descender) + 1, y = off + 8 + f.capHeight - f.ascender - kLabelTop;   // SL: caps 8 under the row top
            NSRect r = NSMakeRect(kHeaderTextX, rv.isFlipped ? y : H - y - h, NSWidth(rv.bounds) - kHeaderTextX - 4, h);
            if (!NSEqualRects(t.frame, r)) t.frame = r;
        }
        return;
    }
    NSInteger row = [ov rowForView:rv];
    BOOL sel = rv.isSelected, head = sb_search_header_row(ov, row, YES);
    if (row >= 0 && head != (H >= sb_head_h() - 0.5))                            // its height was asked before its name was known: ask again
        dispatch_async(dispatch_get_main_queue(), ^{ if (row < ov.numberOfRows) [ov noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndex:row]]; });
    head = head && H >= sb_head_h() - 0.5;
    BOOL shut = head && sb_search_shut;                                           // SEARCH FOR closed: its header alone
    TPSSidebarBand *band = nil;
    TPSSidebarSearchHeader *sh = nil;
    for (NSView *v in rv.subviews) {
        if ([v isKindOfClass:TPSSidebarBand.class]) band = (TPSSidebarBand *)v;
        else if ([v isKindOfClass:TPSSidebarSearchHeader.class]) sh = (TPSSidebarSearchHeader *)v;
        else if ([v isKindOfClass:NSButton.class] && !v.hidden) v.hidden = YES;      // AppKit's disclosure on expandable items (AirDrop, Recents, cloud drives): SL has none
    }
    if (head && !sh) {
        sh = [[TPSSidebarSearchHeader alloc] initWithFrame:NSZeroRect];
        sh.label = [NSTextField labelWithString:@"SEARCH FOR"];
        [sh addSubview:sh.label];
        [rv addSubview:sh positioned:NSWindowAbove relativeTo:nil];
    }
    sh.hidden = !head;
    if (head) {
        CGFloat x = [rv convertPoint:NSZeroPoint fromView:ov].x, hh = kGroupGap + kRow;
        NSRect hf = NSMakeRect(x, rv.isFlipped ? 0 : H - hh, NSWidth(ov.bounds), hh);
        if (!NSEqualRects(sh.frame, hf)) sh.frame = hf;
        NSShadow *es = sb_shadow(1, main ? 0.39 : 0.33);
        es.shadowOffset = NSMakeSize(0, -1);                                       // our own label: the service's +1 is for FinderKit's fields
        sb_text(sh.label, @"LucidaGrande-Bold", main ? sb_rgb(0x73, 0x81, 0x92) : sb_rgb(97, 97, 97), es);
        NSFont *f = sh.label.font;
        CGFloat lh = ceil(f.ascender - f.descender) + 1, ly = kGroupGap + 8 + f.capHeight - f.ascender - kLabelTop + (sb_in_service ? 1 : 0);   // caps 8 under the header's top (the service: a plain field inks 1 above FinderKit's headers)
        NSRect lf = NSMakeRect(kHeaderTextX - x, ly, NSWidth(hf) - kHeaderTextX - 4, lh);
        if (!NSEqualRects(sh.label.frame, lf)) sh.label.frame = lf;
        sh.needsDisplay = YES;
    }
    if (sel && !band) { band = [[TPSSidebarBand alloc] initWithFrame:NSZeroRect]; [rv addSubview:band positioned:NSWindowBelow relativeTo:nil]; }
    if (band) {
        CGFloat x = [rv convertPoint:NSZeroPoint fromView:ov].x;
        NSRect bf = NSMakeRect(x, head && rv.isFlipped ? H - kRow : 0, NSWidth(ov.bounds), head ? kRow : H);   // under SEARCH FOR: the item's 20 pt only
        if (!NSEqualRects(band.frame, bf)) band.frame = bf;
        if (band.hidden != (!sel || shut)) band.hidden = !sel || shut;
        band.needsDisplay = YES;
    }
    NSTableCellView *cell = [rv viewAtColumn:0];
    if (![cell isKindOfClass:NSTableCellView.class]) return;
    if (cell.hidden != shut) cell.hidden = shut;
    sb_text(cell.textField, sel ? @"LucidaGrande-Bold" : @"LucidaGrande", sel ? NSColor.whiteColor : NSColor.blackColor, sel ? sb_shadow(0, 0.35) : nil);
    if (sb_item_cell(cell)) sb_cell_geometry(cell);
}

@interface TPS_NSTableRowView_sidebar : NSTableRowView @end
@implementation TPS_NSTableRowView_sidebar
- (void)layout { ZKOrig(void); if (sb_outline_view(self.superview)) sb_style_row(self); }
- (void)setSelected:(BOOL)s { ZKOrig(void, s); if (sb_outline_view(self.superview)) sb_style_row(self); }
- (void)didAddSubview:(NSView *)v {              // the row's cell arrives after its first layout
    ZKOrig(void, v);
    if (sb_outline_view(self.superview) && ![v isKindOfClass:TPSSidebarBand.class] && ![v isKindOfClass:TPSSidebarTriangle.class]) sb_style_row(self);
}
@end

// item cells: SL's columns - icon x 23 two points down a 20-pt row, text x 43 with caps 6 down
static BOOL sb_cell_rects(NSView *cell, NSRect *icon, NSRect *text) {
    NSOutlineView *ov = sb_outline(cell);
    if (!ov || !sb_window(cell.window)) return NO;
    CGFloat x0 = [cell convertPoint:NSZeroPoint toView:ov].x, H = NSHeight(cell.bounds);
    CGFloat pad = H >= sb_head_h() - 0.5 ? H - kRow : floor((H - kRow) / 2);                              // under SEARCH FOR: the bottom 20 pt
    *icon = NSMakeRect(kIconX - x0, cell.isFlipped ? pad + 2 : H - pad - 2 - 16, 16, 16);
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:11];
    CGFloat h = ceil(f.ascender - f.descender) + 1, y = pad + 6 + f.capHeight - f.ascender - kLabelTop + (sb_in_service ? 1 : 0);   // FinderKit's cell field draws its text 1 pt higher (panel ink vs VM)
    *text = NSMakeRect(kTextX - x0, cell.isFlipped ? y : H - y - h, NSWidth(cell.bounds) - (kTextX - x0), h);
    return YES;
}
static void sb_cell_geometry(NSTableCellView *cell) {
    NSRect i, t;
    if (!sb_cell_rects(cell, &i, &t)) return;
    if (cell.imageView && !NSEqualRects(cell.imageView.frame, i)) cell.imageView.frame = i;
    if (cell.textField && !NSEqualRects(cell.textField.frame, t)) cell.textField.frame = t;
    sb_apply_icon(cell);
}
@interface TPS_TSidebarItemCell : NSTableCellView @end
@implementation TPS_TSidebarItemCell
- (void)updateNameAndIcon {
    ZKOrig(void); sb_apply_icon(self);
    if ([self.superview isKindOfClass:NSTableRowView.class] && sb_outline_view(self.superview.superview)) sb_style_row((NSTableRowView *)self.superview);   // renamed while selected (startup): white again
}
- (void)layout { ZKOrig(void); sb_cell_geometry(self); }
- (void)viewDidMoveToWindow { ZKOrig(void); sb_cell_geometry(self); }
- (void)viewWillDraw {                                              // AppKit sizes source-list icons by row size (20 pt) and -[NSTableCellView _updateFont] puts
    ZKOrig(void);                                                   // systemFont 13 back, before EVERY draw. ZKOrig must stay first or our 11 is stomped again. (Finder sets no sidebar font.)
    if ([self.superview isKindOfClass:NSTableRowView.class] && sb_outline_view(self.superview.superview)) sb_style_row((NSTableRowView *)self.superview);
    else sb_cell_geometry(self);
}
// where AppKit's own cell layout (and Finder's) puts the icon and the name: SL's columns
- (NSRect)_imageViewFrame { NSRect i, t; return sb_cell_rects(self, &i, &t) ? i : ZKOrig(NSRect); }
- (NSRect)_textFieldFrame { NSRect i, t; return sb_cell_rects(self, &i, &t) ? t : ZKOrig(NSRect); }
- (NSRect)imageRectForBounds:(NSRect)b { NSRect i, t; return sb_cell_rects(self, &i, &t) ? i : ZKOrig(NSRect, b); }
- (NSRect)titleRectForBounds:(NSRect)b { NSRect i, t; return sb_cell_rects(self, &i, &t) ? t : ZKOrig(NSRect, b); }
@end

// the outline: SL's tint, no AppKit selection (the band is ours), fixed row heights
static void sb_outline_style(NSOutlineView *ov) {
    if (!sb_window(ov.window)) return;
    NSColor *bg = [sb_state(ov.window) isEqualToString:@"inactive"] ? sb_rgb(237, 237, 237) : sb_rgb(0xde, 0xe4, 0xea);
    if (ov.selectionHighlightStyle != NSTableViewSelectionHighlightStyleNone) ov.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    if (ov.usesAutomaticRowHeights) ov.usesAutomaticRowHeights = NO;
    if (![ov.backgroundColor isEqual:bg]) ov.backgroundColor = bg;
    NSScrollView *sv = ov.enclosingScrollView;
    if (!sv.drawsBackground || ![sv.backgroundColor isEqual:bg]) { sv.drawsBackground = YES; sv.backgroundColor = bg; }
    if (sb_in_service) {                                  // FinderKit's source list adds 13 pt above later sections whatever the heights; Plain resets the spacing to {3,2}
        if (ov.style != NSTableViewStylePlain) ov.style = NSTableViewStylePlain;
        if (!NSEqualSizes(ov.intercellSpacing, NSMakeSize(3, 0))) ov.intercellSpacing = NSMakeSize(3, 0);
        if (sv) [TPSCarousel adoptLegacyScrollers:sv];
    }
    [ov enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) { sb_style_row(rv); }];
}

// the sidebar's floor follows its names (Finder's optimalWidth changes as items come and go)
static void sb_snap_floor(NSView *ov) {
    NSSplitView *sv = nil;
    for (NSView *v = ov.superview; v && !sv; v = v.superview) if ([v isKindOfClass:NSSplitView.class] && ((NSSplitView *)v).isVertical) sv = (NSSplitView *)v;
    NSSplitViewController *svc = [sv.delegate isKindOfClass:NSSplitViewController.class] ? (NSSplitViewController *)sv.delegate : nil;
    SEL ms = NSSelectorFromString(@"minimumSidebarWidth");
    for (NSSplitViewItem *i in svc.splitViewItems) {
        if (!sb_is(i, "TSidebarSplitViewItem") || ![i.viewController respondsToSelector:ms]) continue;
        CGFloat want = ((double (*)(id, SEL))objc_msgSend)(i.viewController, ms);
        if (want > 0 && fabs(i.minimumThickness - want) > 0.5) i.minimumThickness = want;
    }
}

@interface TPS_TSidebarView : NSOutlineView @end
@implementation TPS_TSidebarView
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    NSArray *win = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    NSArray *app = @[NSApplicationDidBecomeActiveNotification, NSApplicationDidResignActiveNotification];
    NSArray *own = @[NSOutlineViewItemDidExpandNotification, NSOutlineViewItemDidCollapseNotification];
    for (NSString *n in [[win arrayByAddingObjectsFromArray:app] arrayByAddingObjectsFromArray:own]) [nc removeObserver:self name:n object:nil];
    if (!self.window) return;
    for (NSString *n in own) [nc addObserver:self selector:@selector(tps_restyle) name:n object:self];
    for (NSString *n in win) [nc addObserver:self selector:@selector(tps_restyle) name:n object:self.window];
    for (NSString *n in app) [nc addObserver:self selector:@selector(tps_restyle) name:n object:nil];
    sb_outline_style(self);
}
- (void)tps_restyle { sb_outline_style(self); }
- (void)layout {
    ZKOrig(void);
    if (!sb_window(self.window)) return;
    if (sb_in_service) sb_outline_style(self);           // the panel's gate may open after viewDidMoveToWindow
    else { sb_snap_floor(self); [self enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) { sb_style_row(rv); }]; }
    __weak NSOutlineView *ov = self;                                          // rows come and go under Finder's reloads: re-hide after
    dispatch_async(dispatch_get_main_queue(), ^{ if (ov) sb_apply_shut(ov, NO); });
}
@end

@interface TPSSidebarSlide : NSView @end
@implementation TPSSidebarSlide - (BOOL)isFlipped { return YES; } - (NSView *)hitTest:(NSPoint)p { return nil; } @end
// SEARCH FOR is last, so hiding its rows moves nothing below (they'd just vanish): its searches slide up under its header,
// or down from under it, as a picture over the outline
static void sb_slide(NSOutlineView *ov, NSInteger head, BOOL opening, void (^change)(void)) {
    NSRect (^region)(void) = ^NSRect {
        NSInteger last = head;
        while (last + 1 < ov.numberOfRows && sb_search_icon(sb_item_title(ov, [ov itemAtRow:last + 1]))) last++;
        CGFloat top = NSMinY([ov rectOfRow:head]) + kGroupGap + kRow;
        return NSMakeRect(0, top, NSWidth(ov.bounds), MAX(0, NSMaxY([ov rectOfRow:last]) - top));
    };
    NSRect r = region();
    if (opening) { change(); [ov layoutSubtreeIfNeeded]; r = region(); }
    NSBitmapImageRep *rep = NSIsEmptyRect(r) ? nil : [ov bitmapImageRepForCachingDisplayInRect:r];
    if (rep) [ov cacheDisplayInRect:r toBitmapImageRep:rep];
    if (!opening) change();
    if (!rep) return;
    NSImage *img = [[NSImage alloc] initWithSize:r.size]; [img addRepresentation:rep];
    TPSSidebarSlide *clip = [[TPSSidebarSlide alloc] initWithFrame:r];
    clip.wantsLayer = YES; clip.layer.masksToBounds = YES;
    if (opening) clip.layer.backgroundColor = ov.backgroundColor.CGColor;    // the rows wait under it until the picture's down
    NSImageView *iv = [NSImageView imageViewWithImage:img];
    iv.imageScaling = NSImageScaleAxesIndependently;
    iv.frame = NSMakeRect(0, opening ? -NSHeight(r) : 0, NSWidth(r), NSHeight(r));
    [clip addSubview:iv];
    [ov addSubview:clip positioned:NSWindowAbove relativeTo:nil];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.2;
        iv.animator.frame = NSMakeRect(0, opening ? 0 : -NSHeight(r), NSWidth(r), NSHeight(r));
    } completionHandler:^{ [clip removeFromSuperview]; }];
}
static void sb_toggle_shut(NSOutlineView *ov, BOOL places) {
    if (!ov) return;
    BOOL *flag = places ? &sb_places_shut : &sb_search_shut;
    *flag = !*flag;
    [NSUserDefaults.standardUserDefaults setBool:*flag forKey:places ? kPlacesShutKey : kSearchShutKey];
    NSInteger head = -1;
    for (NSInteger r = 0; r < ov.numberOfRows && head < 0; r++) if (sb_search_header_row(ov, r, YES)) head = r;
    if (!places && head >= 0) {
        sb_slide(ov, head, !sb_search_shut, ^{ [ov noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndex:head]]; sb_apply_shut(ov, NO); sb_outline_style(ov); });
        return;
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        if (head >= 0) [ov noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndex:head]];
        sb_apply_shut(ov, YES);
    } completionHandler:^{ sb_outline_style(ov); }];
    sb_outline_style(ov);
}

static CGFloat sb_height(id self, SEL _cmd, NSOutlineView *ov, id item) {
    if (!sb_window(ov.window)) return ov.rowHeight > 0 ? ov.rowHeight : kRow;
    BOOL group = [self respondsToSelector:@selector(outlineView:isGroupItem:)] && [self outlineView:ov isGroupItem:item];
    if (!group && sb_search_header_row(ov, [ov rowForItem:item], NO)) return sb_head_h();                         // SEARCH FOR's header (+ its first search)
    return group && [ov childIndexForItem:item] > 0 ? kRow + kGroupGap : kRow;
}

// Tags and iCloud out of the outline's root (they're last in the order, so every visible row keeps Finder's own index; a
// node of theirs computes past numberOfRows and isn't found). gated: the service's other panels keep theirs
static BOOL sb_hide_zones(Class vc, BOOL gated) {
    SEL ns = @selector(outlineView:numberOfChildrenOfItem:), cs = @selector(outlineView:child:ofItem:);
    Method nm = vc ? class_getInstanceMethod(vc, ns) : NULL, cm = vc ? class_getInstanceMethod(vc, cs) : NULL;
    if (!nm || !cm) return NO;
    NSInteger (*on)(id, SEL, id, id) = (void *)method_getImplementation(nm);
    id (*oc)(id, SEL, id, NSInteger, id) = (void *)method_getImplementation(cm);
    BOOL (^hidden)(id) = ^BOOL(id item) { return [item isKindOfClass:NSNumber.class] && ([item intValue] == 3 || [item intValue] == 4); };
    method_setImplementation(nm, imp_implementationWithBlock(^NSInteger(id me, NSOutlineView *ov, id item) {
        NSInteger n = on(me, ns, ov, item), k = 0;
        if (item || (gated && !sb_window(ov.window))) return n;
        for (NSInteger i = 0; i < n; i++) if (!hidden(oc(me, cs, ov, i, nil))) k++;
        return k;
    }));
    method_setImplementation(cm, imp_implementationWithBlock(^id(id me, NSOutlineView *ov, NSInteger idx, id item) {
        if (item || (gated && !sb_window(ov.window))) return oc(me, cs, ov, idx, item);
        NSInteger n = on(me, ns, ov, nil), left = idx;
        for (NSInteger i = 0; i < n; i++) { id c = oc(me, cs, ov, i, nil); if (hidden(c)) continue; if (left-- == 0) return c; }
        return oc(me, cs, ov, idx, nil);
    }));
    return YES;
}

// SL's sections: DEVICES then PLACES (Finder still keys its zones devices / favorites / tags / icloud_drive and reads their order
// from SidebarZoneOrder1 - answered here, the user's prefs untouched); no Tags or iCloud sections (zoneShowing: isn't what decides)
static void sb_zones(void) {
    Class ud = objc_getClass("TUserDefaults");
    Method m = ud ? class_getClassMethod(ud, NSSelectorFromString(@"arrayForRegID:")) : NULL;
    if (m) {
        IMP o = method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^id(id me, int rid) {
            if (rid == 0x188) return @[@"devices", @"favorites", @"icloud_drive", @"tags"];      // the SidebarZoneOrder1 registry id
            return ((id (*)(id, SEL, int))o)(me, NSSelectorFromString(@"arrayForRegID:"), rid);
        }));
    }
    BOOL z = sb_hide_zones(objc_getClass("TSidebarViewController"), NO);
    FILE *log = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (log) { fprintf(log, "%ld install: sidebar zone order %s, tags/icloud hidden %s\n", (long)time(NULL), m ? "OK" : "FAILED", z ? "OK" : "FAILED"); fclose(log); }
}

// the searches as files once, added to the end of Favourites once (a removed one stays removed); Finder's own process may use
// the shared-file list (others read it empty)
static NSURL *sb_search_dir(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = [[fm URLForDirectory:NSApplicationSupportDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil] URLByAppendingPathComponent:@"TenPointSix"];
    [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}
static NSURL *sb_search_url(NSString *title) { return [sb_search_dir() URLByAppendingPathComponent:[title stringByAppendingPathExtension:@"savedSearch"]]; }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
static void sb_favs(void (^each)(LSSharedFileListRef list, LSSharedFileListItemRef item, NSString *path)) {   // Finder's own process only
    LSSharedFileListRef list = LSSharedFileListCreate(NULL, kLSSharedFileListFavoriteItems, NULL);
    if (!list) return;
    UInt32 seed;
    for (id it in CFBridgingRelease(LSSharedFileListCopySnapshot(list, &seed))) {
        NSURL *u = CFBridgingRelease(LSSharedFileListItemCopyResolvedURL((__bridge LSSharedFileListItemRef)it, kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes, NULL));
        each(list, (__bridge LSSharedFileListItemRef)it, u.path.stringByStandardizingPath);
    }
    each(list, NULL, nil);                                                    // the end: a chance to insert
    CFRelease(list);
}
static NSSet<NSString *> *sb_fav_paths(void) {
    NSMutableSet *have = [NSMutableSet set];
    sb_favs(^(LSSharedFileListRef l, LSSharedFileListItemRef i, NSString *p) { if (p) [have addObject:p]; });
    return have;
}
static void sb_fav_set(NSURL *u, BOOL on) {                                   // a search in (at the end) or out of Favourites
    NSString *want = u.path.stringByStandardizingPath;
    __block BOOL there = NO;
    sb_favs(^(LSSharedFileListRef l, LSSharedFileListItemRef i, NSString *p) {
        if (i && [p isEqualToString:want]) { there = YES; if (!on) LSSharedFileListItemRemove(l, i); }
        if (!i && on && !there) { LSSharedFileListItemRef n = LSSharedFileListInsertItemURL(l, kLSSharedFileListItemLast, NULL, NULL, (__bridge CFURLRef)u, NULL, NULL); if (n) CFRelease(n); }
    });
}
#pragma clang diagnostic pop

// the searches as files once, added to the end of Favourites once (a removed one stays removed); Finder's own process may use
// the shared-file list (others read it empty)
static void sb_seed_searches(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *dir = sb_search_dir();
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSArray *s in sb_searches()) {
        NSURL *u = sb_search_url(s[0]);
        [urls addObject:u];
        if ([fm fileExistsAtPath:u.path]) continue;
        NSDictionary *q = @{@"CompatibleVersion": @1, @"RawQuery": s[1],
                            @"RawQueryDict": @{@"FinderFilesOnly": @YES, @"RawQuery": s[1], @"SearchScopes": @[@"kMDQueryScopeComputer"], @"UserFilesOnly": @YES},
                            @"SearchCriteria": @{@"AnyAttributeContains": @"", @"FXScope": @1396929382, @"FXScopeArrayOfPaths": @[@"kMDQueryScopeComputer"]}};
        [q writeToURL:u error:nil];
    }
    NSURL *marker = [dir URLByAppendingPathComponent:@".searchfor-added"];
    if ([fm fileExistsAtPath:marker.path]) return;
    NSSet *have = sb_fav_paths();
    NSUInteger before = have.count, missing = 0, added = 0;
    for (NSURL *u in urls) if (before && ![have containsObject:u.path.stringByStandardizingPath]) {         // an unreadable (empty) list: don't add blind
        missing++;
        sb_fav_set(u, YES);
        if ([sb_fav_paths() containsObject:u.path.stringByStandardizingPath]) added++;
    }
    FILE *log = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (log) { fprintf(log, "%ld sidebar: favourites %lu, SEARCH FOR added %lu of %lu\n", (long)time(NULL), (unsigned long)before, (unsigned long)added, (unsigned long)urls.count); fclose(log); }
    if (before && added == missing) [@"" writeToURL:marker atomically:YES encoding:NSUTF8StringEncoding error:nil];   // all six in: never again
}

// SL's DEVICES lists the startup disk: unhide it in Finder's volumes list at every launch (Sequoia hides it again)
static void sb_show_startup_disk(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    LSSharedFileListRef list = LSSharedFileListCreate(NULL, kLSSharedFileListFavoriteVolumes, NULL);
    if (!list) return;
    UInt32 seed;
    NSArray *items = CFBridgingRelease(LSSharedFileListCopySnapshot(list, &seed));
    NSMutableString *seen = [NSMutableString string];
    BOOL found = NO, shown = NO;
    for (id it in items) {
        LSSharedFileListItemRef i = (__bridge LSSharedFileListItemRef)it;
        NSURL *u = CFBridgingRelease(LSSharedFileListItemCopyResolvedURL(i, kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes, NULL));
        id hidden = CFBridgingRelease(LSSharedFileListItemCopyProperty(i, kLSSharedFileListItemHidden));
        [seen appendFormat:@" [%@ %@ hidden %@]", CFBridgingRelease(LSSharedFileListItemCopyDisplayName(i)), u.path, hidden];
        if (![u.path isEqualToString:@"/"]) continue;
        found = YES;
        shown = LSSharedFileListItemSetProperty(i, kLSSharedFileListItemHidden, kCFBooleanFalse) == noErr;
    }
    if (!found && items.count) {                                              // not listed at all: add it (an empty read is no answer)
        LSSharedFileListItemRef n = LSSharedFileListInsertItemURL(list, kLSSharedFileListItemLast, NULL, NULL, (__bridge CFURLRef)[NSURL fileURLWithPath:@"/"], NULL, NULL);
        if (n) { shown = YES; CFRelease(n); }
    }
    CFRelease(list);
#pragma clang diagnostic pop
    FILE *log = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (log) { fprintf(log, "%ld sidebar: startup disk %s %s; volumes%s\n", (long)time(NULL), found ? "listed" : "unlisted", shown ? "shown" : "NOT shown", seen.UTF8String); fclose(log); }
}

// Finder Settings ▸ Sidebar as SL's list: DEVICES (cloud storage in iDisk's place), SHARED (connected servers, Bonjour), PLACES
// (home, Desktop, Applications, Documents), SEARCH FOR (ours: in or out of Favourites); no iCloud / Tags / Sequoia's extra places
struct TSidebarPaneObservableState { bool a, b, c, d, e, f, g, h; };
static char kPrefOursKey, kPrefURLKey;
@interface TPSPrefSearchRow : NSStackView @property NSButton *box; @end      // ours, not Finder's row (its click handler is Finder's C++)
@implementation TPSPrefSearchRow
- (void)toggle:(NSButton *)b { sb_fav_set(objc_getAssociatedObject(self, &kPrefURLKey), b.state == NSControlStateValueOn); }
- (void)mouseDown:(NSEvent *)e { [self.box performClick:nil]; }           // the name or icon clicked: the box, as Finder's rows do
@end
static NSString *sb_pref_title(NSView *v) {
    if ([v isKindOfClass:NSTextField.class]) return ((NSTextField *)v).stringValue;
    id t = [v respondsToSelector:@selector(title)] ? ((id (*)(id, SEL))objc_msgSend)(v, @selector(title)) : nil;
    return [t isKindOfClass:NSString.class] ? t : @"";
}
static NSButton *sb_pref_box(NSView *row) { Ivar iv = class_getInstanceVariable(object_getClass(row), "_checkbox"); id b = iv ? object_getIvar(row, iv) : nil; return [b isKindOfClass:NSButton.class] ? b : nil; }
static void sb_pref_states(NSStackView *stack) {
    NSSet *have = sb_fav_paths();
    for (TPSPrefSearchRow *v in stack.arrangedSubviews) if ([v isKindOfClass:TPSPrefSearchRow.class])
        v.box.state = [have containsObject:[objc_getAssociatedObject(v, &kPrefURLKey) path].stringByStandardizingPath] ? NSControlStateValueOn : NSControlStateValueOff;
}
static void sb_prefs(id pane) {
    Ivar iv = class_getInstanceVariable(object_getClass(pane), "_stackView");
    NSStackView *stack = iv ? object_getIvar(pane, iv) : nil;
    Class row = objc_getClass("TSidebarPrefsCheckboxView");
    if (![stack isKindOfClass:NSStackView.class] || !row) return;
    for (NSView *v in stack.arrangedSubviews.copy) if (objc_getAssociatedObject(v, &kPrefOursKey)) { [stack removeArrangedSubview:v]; [v removeFromSuperview]; }
    NSDictionary *kinds = @{@"favourites": @"P", @"favorites": @"P", @"places": @"P", @"locations": @"D", @"devices": @"D", @"icloud": @"X", @"tags": @"X"};
    NSMutableDictionary<NSString *, NSView *> *title = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableArray<NSView *> *> *rows = [NSMutableDictionary dictionary];
    NSString *kind = nil;
    for (NSView *v in stack.arrangedSubviews) {
        if (![v isKindOfClass:row]) {
            kind = kinds[sb_pref_title(v).lowercaseString] ?: @"?";
            if ([kind isEqualToString:@"X"]) { if (!rows[kind]) rows[kind] = [NSMutableArray array]; [rows[kind] addObject:v]; }   // iCloud, Tags: out, titles and all
            else if (!title[kind]) title[kind] = v; else kind = @"?";
            continue;
        }
        if (!rows[kind ?: @"?"]) rows[kind ?: @"?"] = [NSMutableArray array];
        [rows[kind ?: @"?"] addObject:v];
    }
    if (!title[@"P"] || !title[@"D"] || title[@"?"]) return;                   // not the list we know (another language, a new section): leave it
    NSArray *places = @[@"Desktop", @"Applications", @"Documents"], *extra = sb_extra_places();
    NSArray *shared = @[@"Connected servers", @"Bonjour computers"];
    NSMutableArray *dev = [NSMutableArray array], *shr = [NSMutableArray array], *plc = [NSMutableArray array], *gone = [NSMutableArray array];
    for (NSView *v in rows[@"D"]) [[shared containsObject:sb_pref_title(v)] ? shr : dev addObject:v];
    NSView *cloud = nil; for (NSView *v in dev) if ([sb_pref_title(v) isEqualToString:@"Cloud Storage"]) cloud = v;
    if (cloud) { [dev removeObject:cloud]; NSUInteger cd = [dev indexOfObjectPassingTest:^BOOL(NSView *v, NSUInteger i, BOOL *st) { return [sb_pref_title(v) hasPrefix:@"CDs"]; }];
                 [dev insertObject:cloud atIndex:cd == NSNotFound ? dev.count : cd]; }
    [shr sortUsingComparator:^NSComparisonResult(NSView *a, NSView *b) { return [@([shared indexOfObject:sb_pref_title(a)]) compare:@([shared indexOfObject:sb_pref_title(b)])]; }];
    for (NSView *v in rows[@"P"]) { NSString *t = sb_pref_title(v); [[extra containsObject:t] ? gone : plc addObject:v]; }
    [plc sortUsingComparator:^NSComparisonResult(NSView *a, NSView *b) {                // SL: home, Desktop, Applications, Documents
        NSUInteger x = [places indexOfObject:sb_pref_title(a)], y = [places indexOfObject:sb_pref_title(b)];
        return [@(x == NSNotFound ? -1 : (long)x) compare:@(y == NSNotFound ? -1 : (long)y)]; }];
    [gone addObjectsFromArray:rows[@"X"] ?: @[]];
    NSTextField *(^newTitle)(NSString *) = ^NSTextField *(NSString *s) {
        NSTextField *t = [pane respondsToSelector:@selector(newTextField)] ? ((id (*)(id, SEL))objc_msgSend)(pane, @selector(newTextField)) : [NSTextField labelWithString:s];
        t.stringValue = s; objc_setAssociatedObject(t, &kPrefOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); return t;
    };
    NSView *like = dev.firstObject ?: plc.firstObject;                          // Finder's row: its checkbox, icon and name, copied in metrics
    NSButton *lb = sb_pref_box(like);
    Ivar ti = like ? class_getInstanceVariable(object_getClass(like), "_titleField") : NULL;
    NSTextField *lt = ti ? object_getIvar(like, ti) : nil;
    NSMutableArray *srch = [NSMutableArray array];
    for (NSArray *s in sb_searches()) {
        TPSPrefSearchRow *v = [TPSPrefSearchRow new];
        v.orientation = NSUserInterfaceLayoutOrientationHorizontal; v.spacing = 5; v.alignment = NSLayoutAttributeCenterY;
        v.box = [NSButton checkboxWithTitle:@"" target:v action:@selector(toggle:)];
        v.box.controlSize = lb ? lb.controlSize : NSControlSizeRegular;
        NSImageView *iv = [NSImageView imageViewWithImage:sb_icon(s[2]) ?: [NSImage new]];
        [iv.widthAnchor constraintEqualToConstant:16].active = YES; [iv.heightAnchor constraintEqualToConstant:16].active = YES;
        NSTextField *t = [NSTextField labelWithString:s[0]];
        if ([lt isKindOfClass:NSTextField.class]) { t.font = lt.font; t.textColor = lt.textColor; }
        [v addArrangedSubview:v.box]; [v addArrangedSubview:iv]; [v addArrangedSubview:t];
        objc_setAssociatedObject(v, &kPrefOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(v, &kPrefURLKey, sb_search_url(s[0]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [srch addObject:v];
    }
    ((NSTextField *)title[@"D"]).stringValue = @"DEVICES"; ((NSTextField *)title[@"P"]).stringValue = @"PLACES";
    NSMutableArray<NSView *> *want = [NSMutableArray arrayWithObject:title[@"D"]];
    [want addObjectsFromArray:dev];
    if (shr.count) { [want addObject:newTitle(@"SHARED")]; [want addObjectsFromArray:shr]; }
    [want addObject:title[@"P"]]; [want addObjectsFromArray:plc];
    if (srch.count) { [want addObject:newTitle(@"SEARCH FOR")]; [want addObjectsFromArray:srch]; }
    for (NSView *v in gone) v.hidden = YES;
    for (NSUInteger i = 0; i < want.count; i++) { want[i].hidden = NO; [stack insertArrangedSubview:want[i] atIndex:i]; }
    sb_pref_states(stack);
}
@interface TPS_TSidebarPaneController : NSViewController @end
@implementation TPS_TSidebarPaneController
- (void)populateWithState:(const struct TSidebarPaneObservableState *)st { ZKOrig(void, st); sb_prefs(self); }
- (void)updateItemCheckedState {
    ZKOrig(void);
    Ivar iv = class_getInstanceVariable(object_getClass(self), "_stackView");
    NSStackView *stack = iv ? object_getIvar(self, iv) : nil;
    if ([stack isKindOfClass:NSStackView.class]) sb_pref_states(stack);
}
@end

// the Go menu: the sidebar's SL art on its places; "" = no icon (Recents, AirDrop: nothing SL had)
static NSImage *go_icon(SEL a, BOOL *mapped) {
    static NSDictionary<NSString *, NSString *> *art;
    static NSMutableDictionary<NSString *, NSImage *> *cache;
    if (!art) {
        art = @{@"cmdGoToComputer:": @"com.apple.macbookpro-15-unibody", @"cmdGoHome:": @"HomeFolderIcon", @"cmdGoToDesktop:": @"ToolbarDesktopFolderIcon",
                @"cmdGoToDocuments:": @"ToolbarDocumentsFolderIcon", @"cmdGoToDownloads:": @"ToolbarDownloadsFolderIcon", @"cmdGoToUserLibrary:": @"ToolbarLibraryFolderIcon",
                @"cmdGoToApplications:": @"ToolbarAppsFolderIcon", @"cmdGoToUtilities:": @"ToolbarUtilitiesFolderIcon", @"cmdGoToNetwork:": @"GenericNetworkIcon",
                @"cmdGoToSharedDocuments:": @"GenericNetworkIcon", @"cmdGoToICloud:": @"iDiskGenericIcon", @"cmdGoToICloudProviders:": @"iDiskGenericIcon",
                @"cmdGoToDataSeparatedICloud:": @"iDiskGenericIcon", @"cmdGoToAllMyFiles:": @"", @"cmdGoToAirDrop:": @""};
        cache = [NSMutableDictionary new];
    }
    NSString *n = art[NSStringFromSelector(a)];
    if (!(*mapped = n != nil) || !n.length) return nil;
    NSImage *i = cache[n];
    if (!i && (i = [[TPSCarousel icon:[@"sb-" stringByAppendingString:n]] copy])) cache[n] = i;   // a copy: the sidebar shares the original
    if (!i) *mapped = NO;
    return i;
}
@interface TPS_NSMenuItem_go : NSMenuItem @end
@implementation TPS_NSMenuItem_go
- (NSImage *)image {
    SEL a = self.action;
    BOOL mapped = NO;
    NSImage *i = a && !strncmp(sel_getName(a), "cmdGo", 5) ? go_icon(a, &mapped) : nil;
    return mapped ? i : ZKOrig(NSImage *);
}
@end

// the sidebar controller (Finder's or FinderKit's twin): rows styled once populated, SEARCH FOR's header unselectable, open/shut state
static BOOL sb_vc_hooks(Class vc) {
    // a row is fully populated when the delegate hears of it (rows are built lazily while drawing): style it then
    SEL as = @selector(outlineView:didAddRowView:forRow:);
    Method am = vc ? class_getInstanceMethod(vc, as) : NULL;
    BOOL a = NO;
    if (am) {
        IMP o = method_getImplementation(am);
        method_setImplementation(am, imp_implementationWithBlock(^(id me, NSOutlineView *ov, NSTableRowView *rv, NSInteger row) {
            ((void (*)(id, SEL, id, id, NSInteger))o)(me, as, ov, rv, row); sb_style_row(rv); }));
        a = YES;
    } else if (vc) a = class_addMethod(vc, as, imp_implementationWithBlock(^(id me, NSOutlineView *ov, NSTableRowView *rv, NSInteger row) { sb_style_row(rv); }), "v40@0:8@16@24q32");
    sb_places_shut = [NSUserDefaults.standardUserDefaults boolForKey:kPlacesShutKey];
    sb_search_shut = [NSUserDefaults.standardUserDefaults boolForKey:kSearchShutKey];
    SEL ss = @selector(outlineView:shouldSelectItem:);                          // SEARCH FOR closed: its header row isn't a search to open
    Method sm = vc ? class_getInstanceMethod(vc, ss) : NULL;
    if (sm) {
        IMP o = method_getImplementation(sm);
        method_setImplementation(sm, imp_implementationWithBlock(^BOOL(id me, NSOutlineView *ov, id item) {
            return !(sb_search_shut && [sb_heads containsObject:item] && sb_window(ov.window)) && ((BOOL (*)(id, SEL, id, id))o)(me, ss, ov, item); }));
    }
    for (NSString *n in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { sb_places = nil; sb_devices = nil; }];
    return a;
}

void sidebar_install(void) {
    sb_zones();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ sb_seed_searches(); sb_show_startup_disk(); });
    BOOL v = objc_getClass("TSidebarView") && ZKSwizzle(TPS_TSidebarView, TSidebarView);
    BOOL prefs = objc_getClass("TSidebarPaneController") && ZKSwizzle(TPS_TSidebarPaneController, TSidebarPaneController);
    BOOL c = objc_getClass("TSidebarItemCell") && ZKSwizzle(TPS_TSidebarItemCell, TSidebarItemCell);
    BOOL i = objc_getClass("TImageView") && ZKSwizzle(TPS_TImageView_sidebar, TImageView);
    BOOL r = ZKSwizzle(TPS_NSTableRowView_sidebar, NSTableRowView);
    BOOL go = ZKSwizzle(TPS_NSMenuItem_go, NSMenuItem);
    Class vc = objc_getClass("TSidebarViewController");
    SEL hs = @selector(outlineView:heightOfRowByItem:);
    BOOL h = vc && !class_getInstanceMethod(vc, hs) && class_addMethod(vc, hs, (IMP)sb_height, "d32@0:8@16@24");
    BOOL a = sb_vc_hooks(vc);
    FILE *log = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (log) { fprintf(log, "%ld install: sidebar TSidebarView %s TSidebarItemCell %s TImageView %s NSTableRowView %s heights %s rows-added %s settings %s go-menu %s\n", (long)time(NULL),
                       v ? "OK" : "FAILED", c ? "OK" : "FAILED", i ? "OK" : "FAILED", r ? "OK" : "FAILED", h ? "OK" : "FAILED", a ? "OK" : "FAILED", prefs ? "OK" : "FAILED", go ? "OK" : "FAILED"); fclose(log); }
}

#pragma mark - toolbar

static void tl_log(NSString *s) {
    FILE *f = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL tl_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static BOOL tl_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }

static NSImage *tl_px(NSString *n) { return [TPSCarousel pixelArt:n]; }
// SL darkens a pressed bezel to ~0.78 of its rest value and leaves the glyph alone. 0.18 black SourceAtop
// is the multiplier this project already ships on the Get Info privs +/- (tpsfinder.m:1277) and it lands
// within 6/255 of the ratio measured off SL's own back/eye pressed-vs-rest pairs. SourceAtop respects the
// source alpha, so a sprite's transparent surround stays transparent and only drawn pixels darken.
static void tps_press(NSRect r) {
    [[NSColor colorWithWhite:0 alpha:0.18] set];
    NSRectFillUsingOperation(NSInsetRect(r, 1, 1), NSCompositingOperationSourceAtop);
}
static void tl_slice(NSString *n, NSRect r) {
    [tl_px(n) drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
static NSString *tl_art(BOOL active, NSString *part) {      // behind-window art falls back to the key-window slice it lacks
    NSString *n = [NSString stringWithFormat:@"tb-%@-%@", active ? @"active" : @"inactive", part];
    return tl_px(n) ? n : [@"tb-active-" stringByAppendingString:part];
}
// r: the control's 23-pt art rect (flipped); state: normal | on | pressed; sep: nil | sep | sep-onleft | sep-onright (at r's left edge)
static void tl_bezel(NSRect r, BOOL capL, BOOL capR, NSString *state, BOOL active, NSString *sep) {
    tl_slice(tl_art(active, [state stringByAppendingString:@"-fill"]), r);
    if (capL) tl_slice(tl_art(active, [state stringByAppendingString:@"-left"]), NSMakeRect(NSMinX(r), NSMinY(r), 5, 23));
    if (capR) tl_slice(tl_art(active, [state stringByAppendingString:@"-right"]), NSMakeRect(NSMaxX(r) - 5, NSMinY(r), 5, 23));
    if (sep) tl_slice(tl_art(active, sep), NSMakeRect(NSMinX(r), NSMinY(r), 1, 23));
}
// SL's etched templates: dark gradient + white emboss below; disabled flat grey; on a selected segment white over a dark shadow
static NSImage *tl_glyph_image(NSString *name) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    if (!cache[name]) {
        NSImage *img = [TPSCarousel vector:[@"glyph-" stringByAppendingString:name]];
        if (img) cache[name] = img;
    }
    return cache[name];
}
static NSImage *tl_tinted(NSImage *mask, void (^fill)(NSRect)) {
    NSSize sz = mask.size;
    return [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect r) {
        [mask drawInRect:r]; fill(r);
        return YES;
    }];
}
static void tl_glyph(NSString *name, NSRect r, NSString *style, BOOL flipped) {
    NSImage *m = tl_glyph_image(name);
    if (!m) return;
    NSSize sz = m.size;
    NSRect g = NSMakeRect(round(NSMidX(r) - sz.width / 2), round(NSMidY(r) - sz.height / 2), sz.width, sz.height);
    BOOL on = [style isEqualToString:@"on"], off = [style isEqualToString:@"disabled"];
    NSImage *shade = tl_tinted(m, ^(NSRect q) { [(on ? [NSColor colorWithWhite:0 alpha:0.5] : [NSColor colorWithWhite:1 alpha:0.4]) set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); });
    NSImage *ink = tl_tinted(m, ^(NSRect q) {
        if (on) { [NSColor.whiteColor set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); }
        else if (off) { [[NSColor colorWithWhite:146 / 255.0 alpha:1] set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); }
        else {
            [NSGraphicsContext.currentContext saveGraphicsState];
            NSGraphicsContext.currentContext.compositingOperation = NSCompositingOperationSourceIn;
            [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:0 alpha:1] endingColor:[NSColor colorWithWhite:75 / 255.0 alpha:1]] drawInRect:q angle:-90];
            [NSGraphicsContext.currentContext restoreGraphicsState];
        }
    });
    [shade drawInRect:NSOffsetRect(g, 0, flipped ? 1 : -1) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    [ink drawInRect:g fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}

// an SL toolbar button (the eye, the gear): one textured segment; the gear pops Finder's own menu below it
@interface TPSToolbarArtButton : NSButton
@property (copy) NSString *art;
@property (weak) NSToolbarItem *menuItem;
@property (strong) NSPopUpButton *popup;      // Finder's own pop-up (the gear's menu), kept out of sight
@property BOOL pressed;
@end
@implementation TPSToolbarArtButton
- (NSSize)intrinsicContentSize { return NSMakeSize(40, 23); }
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return NO; }
- (void)viewDidMoveToWindow {
    for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window)
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:n object:self.window];
}
- (void)refresh { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    NSRect f = NSMakeRect(floor((NSWidth(self.bounds) - 40) / 2), floor((NSHeight(self.bounds) - 23) / 2), 40, 23);
    tl_bezel(f, YES, YES, self.pressed ? @"pressed" : @"normal", tl_active(self.window), nil);
    NSString *style = self.isEnabled ? @"normal" : @"disabled";
    if ([self.art isEqualToString:@"gear"]) {           // SL: gear, then the pull-down's ▾
        tl_glyph(@"gear", NSMakeRect(NSMinX(f) + 6, NSMinY(f), 17, 22), style, YES);
        tl_glyph(@"menuarrow", NSMakeRect(NSMinX(f) + 24, NSMinY(f), 10, 22), style, YES);
    } else tl_glyph(self.art, NSMakeRect(NSMinX(f), NSMinY(f), 40, 22), style, YES);
}
- (void)mouseDown:(NSEvent *)e {
    if (!self.isEnabled) return;
    self.pressed = YES; [self display];
    if (self.popup) {           // Finder's pop-up does the menu (pull-down, its delegate's items) as if it sat here
        [self.popup.cell performClickWithFrame:self.bounds inView:self];
    } else if ([self.menuItem respondsToSelector:@selector(menu)] && [(id)self.menuItem menu]) {
        [[(id)self.menuItem menu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(self.bounds) + 2) inView:self];
    } else {                    // track like a button: pressed while the pointer's inside, act on release inside
        BOOL inside = YES;
        for (NSEvent *ev = e; ev.type != NSEventTypeLeftMouseUp; ) {
            ev = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
            inside = NSPointInRect([self convertPoint:ev.locationInWindow fromView:nil], self.bounds);
            if (inside != self.pressed) { self.pressed = inside; [self display]; }
            if (ev.type == NSEventTypeLeftMouseUp) break;
        }
        self.pressed = NO; [self display];
        if (inside) [self sendAction:self.action to:self.target];
        return;
    }
    self.pressed = NO; [self display];
}
@end

static NSArray<NSView *> *tl_segments(NSView *control) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSView *v in control.subviews) if (tl_is(v, "NSSegmentItemView")) [a addObject:v];
    [a sortUsingComparator:^NSComparisonResult(NSView *x, NSView *y) { return [@(NSMinX(x.frame)) compare:@(NSMinX(y.frame))]; }];
    return a;
}
static BOOL tl_bool(id o, NSString *k) { @try { return [[o valueForKey:k] boolValue]; } @catch (__unused NSException *e) { return NO; } }
static NSView *tl_toolbar_view(NSView *v) { for (; v; v = v.superview) if (tl_is(v, "NSToolbarView")) return v; return nil; }
static BOOL tl_seg_ours(NSView *bezel) {
    return [tb_kind(bezel.window) isEqualToString:@"unified"] && tl_toolbar_view(bezel) && tl_is(bezel.superview, "NSSegmentItemView");
}

@interface TPS_NSSegmentItemBezelView : NSView @end
@implementation TPS_NSSegmentItemBezelView
- (BOOL)wantsUpdateLayer { return tl_seg_ours(self) ? NO : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window && [tb_kind(self.window) isEqualToString:@"unified"])
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tps_refresh) name:n object:self.window];
}
- (void)tps_refresh { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    if (!tl_seg_ours(self)) return ZKOrig(void, r);
    NSView *item = self.superview, *control = item.superview;
    NSArray *segs = tl_segments(control);
    NSUInteger i = [segs indexOfObjectIdenticalTo:item], n = segs.count;
    if (i == NSNotFound) return;
    for (NSView *v in item.subviews) if (tl_is(v, "NSSegmentItemImageView") && v.alphaValue > 0) v.alphaValue = 0;   // SL's glyph is drawn here
    BOOL sel = tl_bool(item, @"selected"), hi = tl_bool(item, @"highlighted"), en = tl_bool(item, @"enabled");
    BOOL prevSel = i > 0 && tl_bool(segs[i - 1], @"selected");
    NSString *state = hi ? @"pressed" : sel ? @"on" : @"normal";
    NSString *sep = i == 0 ? nil : sel ? @"sep-onright" : prevSel ? @"sep-onleft" : @"sep";
    CGFloat top = floor((NSHeight(self.bounds) - 23) / 2);                     // the art's 23 rows, centred (the row puts them 2 pt down)
    NSRect art = NSMakeRect(0, self.isFlipped ? top : NSHeight(self.bounds) - top - 23, NSWidth(self.bounds), 23);
    tl_bezel(art, i == 0, i == n - 1, state, tl_active(self.window), sep);
    NSArray *names = n == 2 ? @[@"back", @"forward"] : n == 4 ? @[@"icon", @"list", @"column", @"coverflow"] : nil;
    NSRect gr = NSMakeRect(NSMinX(art) + (i == 0 ? 1 : 0), self.isFlipped ? NSMinY(art) : NSMinY(art) + 1, NSWidth(art), 22);   // above the highlight row
    if (names) tl_glyph(names[i], gr, !en ? @"disabled" : sel ? @"on" : @"normal", self.isFlipped);
}
@end

#pragma mark - searchfield

// SL's search fields, CoreUI art: textfieldround regular (12|1|12), magnifier s053 at the origin, cancel s057/s059 at maxX-22
static BOOL sp_service;                                                                   // savepanel_install ran: this is the panel service
static BOOL sp_search(NSView *v);
static BOOL tl_search_ours(NSView *v) {                                                  // Finder's toolbar, the identity picker, and the "Other..." attribute sheet
    if (![v isKindOfClass:NSSearchField.class]) return NO;
    if (sp_service) return sp_search(v) || iw_criteria_sheet(v.window);
    return ip_related(v.window) || iw_criteria_sheet(v.window) || ([tb_kind(v.window) isEqualToString:@"unified"] && tl_toolbar_view(v));
}
static BOOL tl_editing(NSControl *c) { id fr = c.window.firstResponder; return [fr isKindOfClass:NSText.class] && [(NSText *)fr delegate] == (id)c; }
static NSRect tl_search_cap(NSRect b) { return NSMakeRect(NSMinX(b), NSMinY(b) + floor((NSHeight(b) - 22) / 2), NSWidth(b), 22); }
static char kSearchStyledKey;
static void tl_search_soon(NSSearchField *f);
static void tl_search_observe(NSSearchField *f) {               // key/main, sheets, and the frame/bounds of the field and every ancestor: the ring follows them (tps_refresh is TPS_NSSearchField_tl's)
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    NSArray *ns = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification,
                    NSWindowWillBeginSheetNotification, NSWindowDidEndSheetNotification];
    for (NSString *n in [ns arrayByAddingObjectsFromArray:@[NSWindowDidUpdateNotification, NSViewFrameDidChangeNotification, NSViewBoundsDidChangeNotification]]) [nc removeObserver:f name:n object:nil];
    if (!f.window || !tl_search_ours(f)) return;
    SEL s = NSSelectorFromString(@"tps_refresh");
    for (NSString *n in ns) [nc addObserver:f selector:s name:n object:f.window];
    f.postsFrameChangedNotifications = YES;
    for (NSView *v = f; v; v = v.superview) {                    // the picker's field sits still in a 158x22 band that moves: its own frame never changes
        [nc addObserver:f selector:s name:NSViewFrameDidChangeNotification object:v];
        [nc addObserver:f selector:s name:NSViewBoundsDidChangeNotification object:v];
    }
}
static void tl_search_buttons(NSSearchFieldCell *c) {
    c.searchButtonCell.image = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];     // magnifier is drawn with the bezel
    c.searchButtonCell.alternateImage = c.searchButtonCell.image;
    c.cancelButtonCell.image = tl_px(c.isEnabled ? @"searchfield-cancel" : @"searchfield-cancel-disabled");   // SL s057 / s058
    c.cancelButtonCell.alternateImage = tl_px(@"searchfield-cancel-pressed");
    c.cancelButtonCell.imageScaling = NSImageScaleNone;
    c.cancelButtonCell.imageDimsWhenDisabled = NO;                                   // s058 is SL's dimmed art already
}
static NSAttributedString *tl_search_ph(NSView *v) {          // only SL's panel "Other…" sheet shows one (sl-vm-other-now): grey Lucida "Search"; pre-Lion, gone while editing
    if (!sp_service || !iw_criteria_sheet(v.window) || tl_editing((NSControl *)v)) return nil;
    static NSAttributedString *s;
    if (!s) s = [[NSAttributedString alloc] initWithString:@"Search" attributes:@{NSFontAttributeName: [NSFont fontWithName:@"LucidaGrande" size:13] ?: [NSFont systemFontOfSize:13],
                                                                                    NSForegroundColorAttributeName: iw_gray(128)}];
    return s;
}
static void tl_search_ph_set(NSSearchFieldCell *c, NSAttributedString *ph) {   // nil alone brings back NSSearchField's own "Search"
    c.placeholderAttributedString = ph;
    if (!ph) c.placeholderString = @"";
}
static void tl_search_setup(NSSearchField *f) {
    if (objc_getAssociatedObject(f, &kSearchStyledKey) || !tl_search_ours(f)) return;
    objc_setAssociatedObject(f, &kSearchStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    f.focusRingType = NSFocusRingTypeNone;
    f.placeholderString = @"";
    tl_search_buttons(f.cell);
    f.font = [NSFont fontWithName:@"LucidaGrande" size:13];
    f.textColor = NSColor.blackColor;
    tl_search_observe(f);                                        // the sheet's and picker's gates only open after viewDidMoveToWindow
    tl_search_soon(f);
}

// SL's focus ring: CoreUI BeginFocus (alpha .8, CUI colour 0x3e, Generic RGB) as 10.6 CG drew it round the bezel:
// the 1-px outline outside its >=50% alpha, blurred [1 2 3 2 1]/9 in x then y, x3, clamped; h > 0: round a w x h rect instead
static NSImage *tl_search_ring(int w, int h, BOOL clipTop) {
    static NSMutableDictionary<NSString *, NSImage *> *cache;
    NSString *key = [NSString stringWithFormat:@"%d %d %d", w, h, clipTop];
    if (cache[key]) return cache[key];
    CGImageRef art = h ? NULL : [[TPSCarousel art:@"searchfield"] CGImageForProposedRect:NULL context:nil hints:nil];
    if ((!h && !art) || w < 24) return nil;
    int W = w + 6, H = (h ?: 22) + 6;
    CGContextRef m = CGBitmapContextCreate(NULL, W, H, 8, W, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!m) return nil;
    CGContextSetInterpolationQuality(m, kCGInterpolationNone);
    CGRect src[3] = {{{0, 0}, {12, 22}}, {{12, 0}, {1, 22}}, {{29, 0}, {12, 22}}}, dst[3] = {{{3, 3}, {12, 22}}, {{15, 3}, {w - 24, 22}}, {{w - 9, 3}, {12, 22}}};
    if (h) CGContextFillRect(m, CGRectMake(3, 3, w, h));
    else for (int i = 0; i < 3; i++) { CGImageRef p = CGImageCreateWithImageInRect(art, src[i]); CGContextDrawImage(m, dst[i], p); CGImageRelease(p); }
    const uint8_t *a = CGBitmapContextGetData(m);
    size_t br = CGBitmapContextGetBytesPerRow(m);
    #define TL_IN(x, y) ((x) >= 0 && (y) >= 0 && (x) < W && (y) < H && a[(y) * br + (x)] >= 128)
    float *o = calloc(W * H, sizeof(float)), *t = calloc(W * H, sizeof(float));
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
        o[y * W + x] = !TL_IN(x, y) && (TL_IN(x - 1, y) || TL_IN(x + 1, y) || TL_IN(x, y - 1) || TL_IN(x, y + 1));
    #undef TL_IN
    static const float k[5] = {1, 2, 3, 2, 1};
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
        float s = 0; for (int i = -2; i <= 2; i++) if (x + i >= 0 && x + i < W) s += k[i + 2] * o[y * W + x + i];
        t[y * W + x] = s / 9;
    }
    CGColorSpaceRef gen = CGColorSpaceCreateWithName(kCGColorSpaceGenericRGB);
    CGContextRef c1 = CGBitmapContextCreate(NULL, W, H, 8, 0, gen, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextRef c2 = CGBitmapContextCreate(NULL, W * 2, H * 2, 8, 0, gen, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    uint8_t *p1 = CGBitmapContextGetData(c1), *p2 = CGBitmapContextGetData(c2);
    size_t b1 = CGBitmapContextGetBytesPerRow(c1), b2 = CGBitmapContextGetBytesPerRow(c2);
    static const double col[3] = {0.29411766, 0.53725493, 0.81568629};
    for (int y = clipTop ? 1 : 0; y < H; y++) for (int x = 0; x < W; x++) {
        float s = 0; for (int i = -2; i <= 2; i++) if (y + i >= 0 && y + i < H) s += k[i + 2] * t[(y + i) * W + x];
        double A = 0.8 * fmin(1, 3 * s / 9);
        if (A <= 0) continue;
        uint8_t q[4] = {(uint8_t)lround(col[0] * A * 255), (uint8_t)lround(col[1] * A * 255), (uint8_t)lround(col[2] * A * 255), (uint8_t)lround(A * 255)};
        memcpy(p1 + y * b1 + x * 4, q, 4);
        for (int j = 0; j < 4; j++) memcpy(p2 + (2 * y + j / 2) * b2 + (2 * x + j % 2) * 4, q, 4);
    }
    free(o); free(t);
    CGImageRef i1 = CGBitmapContextCreateImage(c1), i2 = CGBitmapContextCreateImage(c2);
    NSImage *img = [[NSImage alloc] initWithSize:NSMakeSize(W, H)];
    NSBitmapImageRep *r1 = [[NSBitmapImageRep alloc] initWithCGImage:i1], *r2 = [[NSBitmapImageRep alloc] initWithCGImage:i2];
    r1.size = img.size; r2.size = img.size;
    [img addRepresentation:r1]; [img addRepresentation:r2];
    CGImageRelease(i1); CGImageRelease(i2); CGContextRelease(c1); CGContextRelease(c2); CGContextRelease(m); CGColorSpaceRelease(gen);
    if (!cache || cache.count > 8) cache = [NSMutableDictionary dictionary];        // one per size; live resize would grow it unbounded
    cache[key] = img;
    return img;
}

// the ring reaches 3 px outside the field, so it lives in the nearest ancestor that holds it, above everything
@interface TPSSearchRing : NSView
@property BOOL clipTop;
@end
@implementation TPSSearchRing
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    [tl_search_ring((int)NSWidth(self.bounds) - 6, 0, self.clipTop) drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                                                               fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end
static char kSearchRingKey;
static void tl_search_ring_sync(NSSearchField *f) {
    TPSSearchRing *r = objc_getAssociatedObject(f, &kSearchRingKey);
    NSWindow *w = f.window;
    if (!w) { [r removeFromSuperview]; return; }
    if (!tl_search_ours(f) || !tl_editing(f) || !(sp_service ? w.isKeyWindow : iw_active(w)) || w.attachedSheet || f.isHiddenOrHasHiddenAncestor) { if (r && !r.hidden) r.hidden = YES; return; }
    NSRect rr = NSInsetRect(tl_search_cap(f.bounds), -3, -3);
    NSView *host = f.superview;
    while (host && !NSContainsRect(host.bounds, [f convertRect:rr toView:host])) host = host.superview;
    if (!host) { r.hidden = YES; return; }
    if (!r) { r = [[TPSSearchRing alloc] initWithFrame:NSZeroRect]; objc_setAssociatedObject(f, &kSearchRingKey, r, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    if (host.subviews.lastObject != r) [host addSubview:r positioned:NSWindowAbove relativeTo:nil];
    NSRect fr = [f convertRect:rr toView:host];
    if (!NSEqualRects(r.frame, fr)) r.frame = fr;
    BOOL ct = tl_toolbar_view(f) != nil;                                                 // SL's toolbar clipped the ring's top row
    if (r.clipTop != ct) { r.clipTop = ct; r.needsDisplay = YES; }
    if (r.hidden) r.hidden = NO;
}
// SL under a sheet: disabled bezel, #808080 text, no ring
static void tl_search_refresh(NSSearchField *f) {
    if (!f) return;
    if (tl_search_ours(f)) {
        NSColor *tc = f.window.attachedSheet ? iw_gray(128) : NSColor.blackColor;
        if (![f.textColor isEqual:tc]) f.textColor = tc;
        f.needsDisplay = YES;
    }
    tl_search_ring_sync(f);
}
static void tl_search_soon(NSSearchField *f) {                                           // after the field editor / sheet has settled
    __weak NSSearchField *wf = f;
    dispatch_async(dispatch_get_main_queue(), ^{ tl_search_refresh(wf); });
}

@interface TPS_NSSearchField_tl : NSSearchField @end
@implementation TPS_NSSearchField_tl
- (BOOL)wantsUpdateLayer { return tl_search_ours(self) ? NO : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    tl_search_setup(self);
    tl_search_observe(self);
    tl_search_refresh(self);
}
- (void)tps_refresh { self.needsDisplay = YES; tl_search_soon(self); }
- (BOOL)becomeFirstResponder {
    if (tl_search_ours(self) && ((NSSearchFieldCell *)self.cell).placeholderAttributedString.length) tl_search_ph_set(self.cell, nil);   // tl_search_ph's: the field editor copies it here; SL showed none while editing
    BOOL ok = ZKOrig(BOOL); if (tl_search_ours(self)) [self tps_refresh]; return ok;
}
- (void)textDidBeginEditing:(NSNotification *)n { ZKOrig(void, n); if (tl_search_ours(self)) [self tps_refresh]; }   // a click gives the FIELD EDITOR first responder, not us
// AppKit traces its own ring unless both answer None and no mask is drawn
- (NSFocusRingType)focusRingType { return tl_search_ours(self) ? NSFocusRingTypeNone : ZKOrig(NSFocusRingType); }
- (void)drawFocusRingMask { if (!tl_search_ours(self)) ZKOrig(void); }
- (void)textDidEndEditing:(NSNotification *)n { ZKOrig(void, n); if (tl_search_ours(self)) [self tps_refresh]; }
@end

@interface TPS_NSSearchFieldCell_tl : NSSearchFieldCell @end
@implementation TPS_NSSearchFieldCell_tl
- (NSFocusRingType)focusRingType { return tl_search_ours(self.controlView) ? NSFocusRingTypeNone : ZKOrig(NSFocusRingType); }
- (void)drawFocusRingMaskWithFrame:(NSRect)f inView:(NSView *)v { if (!tl_search_ours(v)) ZKOrig(void, f, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!tl_search_ours(v)) return ZKOrig(void, f, v);
    tl_search_setup((NSSearchField *)v);
    NSAttributedString *ph = tl_search_ph(v);
    if (ph ? ![self.placeholderAttributedString isEqual:ph] : self.placeholderString.length || self.placeholderAttributedString.length) tl_search_ph_set(self, ph);   // Finder sets "Search" again later
    if (self.searchButtonCell.image.representations.count || self.cancelButtonCell.image != tl_px(self.isEnabled ? @"searchfield-cancel" : @"searchfield-cancel-disabled")) tl_search_buttons(self);   // a reset*ButtonCell (Finder's field, the panel's SGTSearchFieldCell) put AppKit's magnifier back over SL's
    NSRect cap = tl_search_cap(f);
    iw_three(!self.isEnabled || v.window.attachedSheet ? @"searchfield-disabled" : @"searchfield", cap, 12, 12);
    iw_art(self.isEnabled ? @"searchfield-find" : @"searchfield-find-disabled", NSMakeRect(NSMinX(cap), NSMinY(cap), 25, 22), 1);   // SL s053 / s054; under a sheet SL kept s053
    [self drawInteriorWithFrame:f inView:v];
}
// SL AppKit: text from x+18 to maxX-19, cancel at maxX-22; ink then lands where SL's did (sl-vm-search-text, -searchbar-other-sheet), baseline 16 down
- (NSRect)searchTextRectForBounds:(NSRect)b {
    if (!tl_search_ours(self.controlView)) return ZKOrig(NSRect, b);
    NSRect cap = tl_search_cap(b);
    return NSMakeRect(NSMinX(cap) + 18, NSMinY(cap) + 3, NSWidth(cap) - 37, 17);
}
- (NSRect)cancelButtonRectForBounds:(NSRect)b {
    if (!tl_search_ours(self.controlView)) return ZKOrig(NSRect, b);
    NSRect cap = tl_search_cap(b);
    return NSMakeRect(NSMaxX(cap) - 22, NSMinY(cap), 22, 22);
}
@end

// Finder's search field is Suggestions' SGTSearchField: its cell answers "Search" from its own getters whatever's set
@interface TPS_SGTSearchFieldCell : NSSearchFieldCell @end
@implementation TPS_SGTSearchFieldCell
- (NSString *)placeholderString { return tl_search_ours(self.controlView) ? @"" : ZKOrig(NSString *); }
- (NSAttributedString *)placeholderAttributedString { return tl_search_ours(self.controlView) ? nil : ZKOrig(NSAttributedString *); }
@end

#pragma mark - toolbar (row layout)

// SL's toolbar row: 32 pt, controls 2 pt under its top; back/forward at x 8, the rest from the sidebar's edge + 6 (where
// Finder puts back/forward) with SL's gaps, the search field 250 wide 8 from the right edge
static const CGFloat kSearchArt = 250;      // SL's field; frame = capsule
static char kSegTriesKey, kSearchWidthKey;
// SL's segment widths, measured on the segment views: AppKit pads explicit widths per style and cap, so correct by what it drew
static void tl_seg_widths(NSSegmentedControl *s, NSArray<NSNumber *> *want) {
    NSArray<NSView *> *segs = tl_segments(s);
    if (s.segmentCount != (NSInteger)want.count || segs.count != want.count) return;
    if (s.segmentDistribution != NSSegmentDistributionFit) s.segmentDistribution = NSSegmentDistributionFit;
    NSInteger tries = [objc_getAssociatedObject(s, &kSegTriesKey) integerValue];
    if (tries >= 4) return;
    BOOL changed = NO;
    for (NSInteger i = 0; i < s.segmentCount; i++) {
        CGFloat have = NSWidth(segs[i].frame), d = want[i].doubleValue - have, cur = [s widthForSegment:i];
        if (have <= 0 || d == 0) continue;
        [s setWidth:(cur > 0 ? cur : have - 5) + d forSegment:i]; changed = YES;
    }
    if (!changed) return;
    objc_setAssociatedObject(s, &kSegTriesKey, @(tries + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [s invalidateIntrinsicContentSize]; [s.superview invalidateIntrinsicContentSize];
}
static CGFloat tl_top(NSView *tv, NSView *c) {
    NSRect cf = [c convertRect:c.bounds toView:tv];
    return tv.isFlipped ? NSMinY(cf) : NSHeight(tv.bounds) - NSMaxY(cf);
}
static char kPinXKey;                 // the x we gave a viewer: Sequoia's own passes can't move it in between (no flicker)
static void tl_move(NSView *tv, NSView *viewer, NSView *c, CGFloat x, CGFloat top) {
    NSRect vf = viewer.frame;
    vf.origin.x += x - NSMinX([c convertRect:c.bounds toView:tv]);
    CGFloat t = tl_top(tv, c);
    vf.origin.y += tv.isFlipped ? top - t : t - top;
    objc_setAssociatedObject(viewer, &kPinXKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!NSEqualRects(vf, viewer.frame)) viewer.frame = vf;
    objc_setAssociatedObject(viewer, &kPinXKey, @(vf.origin.x), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void tl_pin_viewers(void) {
    Class vc = objc_getClass("NSToolbarItemViewer");
    if (!vc) return;
    static IMP setFrame, setOrigin;
    setFrame = class_getMethodImplementation(NSView.class, @selector(setFrame:));
    setOrigin = class_getMethodImplementation(vc, @selector(setFrameOrigin:));
    class_addMethod(vc, @selector(setFrame:), imp_implementationWithBlock(^(NSView *me, NSRect f) {
        NSNumber *x = objc_getAssociatedObject(me, &kPinXKey); if (x) f.origin.x = x.doubleValue;
        ((void (*)(id, SEL, NSRect))setFrame)(me, @selector(setFrame:), f);
    }), "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16");
    method_setImplementation(class_getInstanceMethod(vc, @selector(setFrameOrigin:)), imp_implementationWithBlock(^(NSView *me, NSPoint p) {
        NSNumber *x = objc_getAssociatedObject(me, &kPinXKey); if (x) p.x = x.doubleValue;
        ((void (*)(id, SEL, NSPoint))setOrigin)(me, @selector(setFrameOrigin:), p);
    }));
}
static CGFloat tl_extent(NSView *tv, NSView *c) {            // a segmented control's drawn width: its segments (a group's picker keeps its first width)
    NSRect cf = [c convertRect:c.bounds toView:tv];
    __block CGFloat right = -1; __block void (^walk)(NSView *) = nil;
    void (^w)(NSView *) = ^(NSView *v) { if (tl_is(v, "NSSegmentItemView")) right = MAX(right, NSMaxX([v convertRect:v.bounds toView:tv])); else for (NSView *s in v.subviews) walk(s); };
    walk = w; walk(c);
    return right > 0 ? right - NSMinX(cf) : NSWidth(cf);
}
static NSSearchField *tl_search_in(NSView *v) {
    if ([v isKindOfClass:NSSearchField.class]) return (NSSearchField *)v;
    for (NSView *s in v.subviews) { NSSearchField *f = tl_search_in(s); if (f) return f; }
    return nil;
}

static const CGFloat kSLMinW = 328, kSLMinH = 384;           // SL's smallest browser window (VM)
// SL's »: what doesn't fit (the gear, the search field) is simply not shown, and listed here; nothing else moves
@interface TPSToolbarChevron : NSButton
@property (weak) TPSToolbarArtButton *gear;
@property BOOL gearOut, searchOut;
@end
@implementation TPSToolbarChevron
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { tl_glyph(@"chevron", self.bounds, self.isHighlighted ? @"on" : @"normal", YES); }
- (void)mouseDown:(NSEvent *)e {
    NSMenu *m = [[NSMenu alloc] init];
    if (self.gearOut && self.gear.popup.menu) {
        NSMenuItem *a = [m addItemWithTitle:@"Action" action:nil keyEquivalent:@""];
        NSMenu *sub = [self.gear.popup.menu copy];
        if (sub.numberOfItems && [sub itemAtIndex:0].title.length == 0) [sub removeItemAtIndex:0];   // a pull-down's title item
        a.submenu = sub;
    }
    if (self.searchOut) {
        if (m.numberOfItems) [m addItem:NSMenuItem.separatorItem];                       // SL: Action ▸, a line, Search
        [m addItemWithTitle:@"Search" action:NSSelectorFromString(@"cmdFindFile:") keyEquivalent:@""];
    }
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMaxX(self.bounds), NSMaxY(self.bounds) - 10) inView:self];   // SL: 2 right of the glyph, 6 above its top
}
@end
// SL's row (Finder 10.6's default: back · flexible · views · space · eye · gear · flexible × 2 · search 60–250, RE'd): what
// doesn't fit leaves from the right - search, then the gear - for the » 4 pt from the edge. Items are put or removed, no fades.
static const CGFloat kSLSearchMin = 60, kChevronW = 14;
static void tl_set_hidden(NSView *tv, NSToolbarItem *it, BOOL h) {
    if (!it || it.hidden == h) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0; c.allowsImplicitAnimation = NO; it.hidden = h; }];
    [CATransaction commit];
    __weak NSView *wtv = tv;                       // set mid-layout, Sequoia's relayout mark is lost: ask again once this pass is over
    dispatch_async(dispatch_get_main_queue(), ^{ NSView *t = wtv; if (!t) return; t.needsLayout = YES; [t layoutSubtreeIfNeeded]; });
}
// searchOut/gearOut from SL's geometry (gearEnd: where the gear ends with the views at their leftmost); Sequoia's own verdict
// (a must-stay item pulled, or its » up) only as a safety net, remembered per width
static void tl_overflow(NSView *tv, CGFloat gearEnd, BOOL *searchOutP, BOOL *gearOutP) {
    NSToolbar *tb = tv.window.toolbar;
    NSToolbarItem *search = nil, *gearItem = nil;
    for (NSToolbarItem *it in tb.items) { if ([it isKindOfClass:NSSearchToolbarItem.class] || tl_is(it, "TSearchToolbarItem")) search = it; else if (tl_is(it, "TActionToolbarItem")) gearItem = it; }
    CGFloat W = NSWidth(tv.bounds);
    NSMutableSet *shown = [NSMutableSet set];
    BOOL clipped = NO;
    for (NSView *v in tv.subviews) {
        if (tl_is(v, "NSToolbarClippedItemsIndicatorViewer")) { if (!v.hidden) clipped = YES; v.hidden = YES; }
        else if ([v respondsToSelector:@selector(item)]) { id it = [v performSelector:@selector(item)]; if (it) [shown addObject:it]; }
    }
    BOOL dropped = clipped;
    for (NSToolbarItem *it in tb.items)
        if (!it.hidden && (tl_is(it, "TBackForwardToolbarItem") || [it isKindOfClass:NSToolbarItemGroup.class] || tl_is(it, "TQuickLookToolbarItem") || it == gearItem) && ![shown containsObject:it]) dropped = YES;
    static char kSearchOutW, kGearOutW;
    CGFloat sw = [objc_getAssociatedObject(tv, &kSearchOutW) doubleValue], gw = [objc_getAssociatedObject(tv, &kGearOutW) doubleValue];
    BOOL searchOut = search && (gearEnd + 8 + kSLSearchMin + 8 > W || W <= sw);              // the field 8 from the edge
    BOOL gearOut = gearItem && searchOut && (gearEnd + 3 + kChevronW + 4 > W || W <= gw);
    if (dropped && searchOut == (search ? search.hidden : NO) && gearOut == (gearItem ? gearItem.hidden : NO)) {   // Sequoia still disagrees once ours has settled
        if (!searchOut && search) { objc_setAssociatedObject(tv, &kSearchOutW, @(W), OBJC_ASSOCIATION_RETAIN_NONATOMIC); searchOut = YES; }
        else if (!gearOut && gearItem) { objc_setAssociatedObject(tv, &kGearOutW, @(W), OBJC_ASSOCIATION_RETAIN_NONATOMIC); gearOut = YES; }
    }
    static NSString *lastState;
    NSString *state = [NSString stringWithFormat:@"searchOut %d gearOut %d (sequoia dropped %d; gear ends %.0f)", searchOut, gearOut, dropped, gearEnd];
    if (![state isEqualToString:lastState]) { lastState = state; tl_log([NSString stringWithFormat:@"overflow W %.0f sw %.0f gw %.0f: %@", W, sw, gw, state]); }
    tl_set_hidden(tv, search, searchOut);
    tl_set_hidden(tv, gearItem, gearOut);
    TPSToolbarChevron *ch = nil;
    for (NSView *v in tv.subviews) if ([v isKindOfClass:TPSToolbarChevron.class]) ch = (TPSToolbarChevron *)v;
    if (!ch && (searchOut || gearOut)) {
        ch = [[TPSToolbarChevron alloc] initWithFrame:NSZeroRect];
        ch.bordered = NO; ch.title = @"";
        [tv addSubview:ch];
    }
    ch.hidden = !(searchOut || gearOut);
    ch.searchOut = searchOut; ch.gearOut = gearOut;
    if ([gearItem.view isKindOfClass:TPSToolbarArtButton.class]) ch.gear = (TPSToolbarArtButton *)gearItem.view;
    NSRect r = NSMakeRect(W - 4 - kChevronW, tv.isFlipped ? 7 : NSHeight(tv.bounds) - 7 - 12, kChevronW, 12);   // SL: 4 pt from the right edge
    if (ch && !NSEqualRects(ch.frame, r)) ch.frame = r;
    *searchOutP = searchOut; *gearOutP = gearOut;
}

static NSSplitView *tl_split(NSView *v) {          // the browser's sidebar | content split (the outermost)
    if ([v isKindOfClass:NSSplitView.class] && ((NSSplitView *)v).isVertical) return (NSSplitView *)v;
    for (NSView *s in v.subviews) { NSSplitView *f = tl_split(s); if (f) return f; }
    return nil;
}

@interface TPS_NSToolbarView_tl : NSView @end
@implementation TPS_NSToolbarView_tl
// Sequoia starts every item after the sidebar (and pulls viewers out when that leaves too little room); SL's toolbar runs the
// full width with a flexible space before the views, so its own layout starts at the edge - the sidebar is ours to track
- (double)sidebarDividerPosition { return [tb_kind(self.window) isEqualToString:@"unified"] ? 0 : ZKOrig(double); }
- (void)setSidebarDividerPosition:(double)x { ZKOrig(void, [tb_kind(self.window) isEqualToString:@"unified"] ? 0 : x); }
- (void)layout {
    ZKOrig(void);
    if (![tb_kind(self.window) isEqualToString:@"unified"]) return;
    NSWindow *bw = self.window;
    if (bw.minSize.width > kSLMinW || bw.minSize.height > kSLMinH) [bw setMinSize:bw.minSize];   // capped at SL's (through the hook)
    NSAppearance *aqua = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    if (![self.appearance.name isEqualToString:aqua.name]) self.appearance = aqua;   // the titlebar's vibrancy plus-darkens SL's light art
    NSArray *items = bw.toolbar.items;                                            // the toolbar's order (pinned x's can't be trusted to sort)
    NSUInteger (^rank)(NSView *) = ^NSUInteger(NSView *v) { id it = [v respondsToSelector:@selector(item)] ? [v performSelector:@selector(item)] : nil; NSUInteger i = it ? [items indexOfObjectIdenticalTo:it] : NSNotFound; return i == NSNotFound ? 10000 : i; };
    NSArray *viewers = [self.subviews sortedArrayUsingComparator:^NSComparisonResult(NSView *a, NSView *b) { return [@(rank(a)) compare:@(rank(b))]; }];
    NSView *back = nil, *search = nil;
    CGFloat afterGear = 0;
    for (NSView *viewer in viewers) {
        NSView *c = viewer.subviews.firstObject;
        if ([c isMemberOfClass:NSSegmentedControl.class] && ((NSSegmentedControl *)c).segmentCount == 2) { back = viewer; tl_seg_widths((NSSegmentedControl *)c, @[@26, @27]); }
        else if ([c isKindOfClass:NSSegmentedControl.class]) tl_seg_widths((NSSegmentedControl *)c, @[@28, @27, @27, @29]);
        else if (tl_is(c, "NSToolbarItemGroupPickerView")) for (NSView *s in c.subviews) if ([s isKindOfClass:NSSegmentedControl.class]) tl_seg_widths((NSSegmentedControl *)s, @[@28, @27, @27, @29]);
        if (tl_search_in(viewer)) search = viewer;
    }
    NSSplitView *split = tl_split(bw.contentView);
    CGFloat sbEdge = 0, sbLeft = CGFLOAT_MAX;                                          // the leftmost pane (Finder lists its content first)
    for (NSView *pane in split.arrangedSubviews) {
        NSRect r = [pane convertRect:pane.bounds toView:self];
        if (!pane.hidden && NSWidth(r) > 20 && NSMinX(r) < sbLeft) { sbLeft = NSMinX(r); sbEdge = NSMaxX(r); }
    }
    if (split.arrangedSubviews.count < 2) sbEdge = 0;                                 // no sidebar showing: just after back/forward
    NSView *bc = back.subviews.firstObject;
    if (bc) tl_move(self, back, bc, 8, 2 - floor((NSHeight(bc.frame) - 23) / 2));
    // the row after back/forward, laid from x0 (or just measured): SL's 8 between controls, 42 across a space
    __block CGFloat eyeEnd = 0, gearEnd = 0;
    __block BOOL hasGear = NO;
    NSMapTable *viewerOf = [NSMapTable strongToStrongObjectsMapTable];
    for (NSView *viewer in viewers) { id it = [viewer respondsToSelector:@selector(item)] ? [viewer performSelector:@selector(item)] : nil; if (it) [viewerOf setObject:viewer forKey:it]; }
    void (^run)(CGFloat, BOOL) = ^(CGFloat x0, BOOL move) {
        CGFloat x = x0; BOOL first = YES; eyeEnd = gearEnd = 0;
        for (NSToolbarItem *it in items) {
            if ([it.itemIdentifier isEqualToString:NSToolbarSpaceItemIdentifier]) { if (!first) x += 26 + 8; continue; }   // SL's space: 26 (+ 8)
            NSView *viewer = [viewerOf objectForKey:it];
            NSView *c = viewer.subviews.firstObject;
            if (!viewer || viewer == back || viewer == search || !c) continue;
            if (tl_is(c, "_NSToolbarFlexibleSpace") || NSHeight(c.frame) < 20) continue;
            CGFloat top = 2 - floor((NSHeight(c.frame) - 23) / 2);              // the 23-pt art 2 pt down; the control's extra splits around it
            if (move) tl_move(self, viewer, c, x, top);
            x += tl_extent(self, c) + 8;
            if ([c isKindOfClass:TPSToolbarArtButton.class]) {
                if ([((TPSToolbarArtButton *)c).art isEqualToString:@"gear"]) { gearEnd = x - 8; hasGear = YES; } else eyeEnd = x - 8;
            }
            first = NO;
        }
    };
    if (bc) {
        CGFloat W = NSWidth(self.bounds), L0 = 8 + tl_extent(self, bc) + 8;   // the views' leftmost: the flexible space before them at 0
        run(L0, NO);
        BOOL gearItem = NO; for (NSToolbarItem *it in items) if (tl_is(it, "TActionToolbarItem")) gearItem = YES;
        CGFloat gear0 = hasGear ? gearEnd : gearItem ? eyeEnd + 8 + 40 : eyeEnd;   // a hidden gear's place: 40 + 8 after the eye
        BOOL searchOut = NO, gearOut = NO;
        tl_overflow(self, gear0, &searchOut, &gearOut);
        CGFloat last0 = gearOut ? eyeEnd : gear0;
        CGFloat limit = searchOut ? W - 4 - kChevronW - 3 : W - 8 - kSLSearchMin - 8;   // where the last button may end
        CGFloat vx = MAX(L0, MIN(sbEdge > 0 ? sbEdge + 6 : L0, L0 + limit - last0));   // SL: the sidebar's edge + 6 while there's room
        run(vx, YES);
        afterGear = (hasGear ? gearEnd : eyeEnd) + 8;
    }
    NSSearchField *f = tl_search_in(search);          // 8 from the right edge, 1 pt under the top
    NSView *item = f.superview;
    if (f && item != search && NSWidth(item.bounds) > 0 && !objc_getAssociatedObject(item, &kSearchWidthKey)) {
        NSLayoutConstraint *c = [item.widthAnchor constraintLessThanOrEqualToConstant:kSearchArt - (NSWidth(f.frame) - NSWidth(item.bounds))];
        c.active = YES;
        objc_setAssociatedObject(item, &kSearchWidthKey, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSLayoutConstraint *sc = item ? objc_getAssociatedObject(item, &kSearchWidthKey) : nil;   // SL: 250 at most, shrinking to 60 into the room after the gear
    if (sc && afterGear > 0) {
        CGFloat art = MAX(kSLSearchMin, MIN(kSearchArt, NSWidth(self.bounds) - 8 - afterGear));
        CGFloat k = art - (NSWidth(f.frame) - NSWidth(item.bounds));
        if (fabs(sc.constant - k) > 0.5) sc.constant = k;
    }
    if (f) { tl_move(self, search, f, NSWidth(self.bounds) - 8 - NSWidth(f.frame), 1); tl_search_ring_sync(f); }
    static CGFloat lastW; static int logs;                               // what the live row holds, and what holds the window open
    if (NSWidth(self.bounds) != lastW && NSWidth(self.bounds) < 520 && logs < 80) {
        lastW = NSWidth(self.bounds); logs++;
        NSMutableString *d = [NSMutableString stringWithFormat:@"toolbar row W %.0f, window %.0f min %@ contentMin %@ contentFitting %@ |", lastW, NSWidth(bw.frame),
            NSStringFromSize(bw.minSize), NSStringFromSize(bw.contentMinSize), NSStringFromSize(bw.contentView.fittingSize)];
        [d appendFormat:@" splitview %s delegate %s fit %@:", object_getClassName(split), object_getClassName(split.delegate), NSStringFromSize(split.fittingSize)];
        for (NSView *sv in split.subviews) [d appendFormat:@" [%s w %.0f fit %.0f]", object_getClassName(sv), NSWidth(sv.frame), sv.fittingSize.width];
        if (lastW < 470) {                                                        // at the floor: what pins the content pane's width
            NSView *content = nil; for (NSView *pane in split.arrangedSubviews) if (NSWidth(pane.frame) > NSWidth(content.frame)) content = pane;
            NSMutableArray *req = [NSMutableArray array];
            for (NSLayoutConstraint *c in [content constraintsAffectingLayoutForOrientation:NSLayoutConstraintOrientationHorizontal])
                if (c.priority >= 999 && c.constant > 40) [req addObject:[NSString stringWithFormat:@"%s.%ld %s %.0f (%s)", object_getClassName(c.firstItem), (long)c.firstAttribute,
                    c.relation == NSLayoutRelationGreaterThanOrEqual ? ">=" : c.relation == NSLayoutRelationEqual ? "==" : "<=", c.constant, object_getClassName(c.secondItem)]];
            [d appendFormat:@" content-required: %@;", [req componentsJoinedByString:@", "]];
        }
        NSSplitViewController *svc = [split.delegate isKindOfClass:NSSplitViewController.class] ? (NSSplitViewController *)split.delegate : nil;
        for (NSSplitViewItem *i in svc.splitViewItems) [d appendFormat:@" split %s min %.0f collapsed %d width %.0f fit %.0f;", object_getClassName(i.viewController), i.minimumThickness, i.collapsed,
            NSWidth(i.viewController.view.frame), i.viewController.view.fittingSize.width];
        SEL mv = NSSelectorFromString(@"minimumViewSize");
        for (NSViewController *c in svc.childViewControllers) for (NSViewController *g in [@[c] arrayByAddingObjectsFromArray:c.childViewControllers])
            if ([g respondsToSelector:mv]) [d appendFormat:@" %s minimumViewSize %@;", object_getClassName(g), NSStringFromSize(((NSSize (*)(id, SEL))objc_msgSend)(g, mv))];
        for (NSView *v in viewers) [d appendFormat:@" %s>%s %@%@", object_getClassName(v), object_getClassName(v.subviews.firstObject), NSStringFromRect(v.frame), v.hidden ? @" HIDDEN" : @""];
        tl_log(d);
    }
}
@end

static void tl_button(NSToolbarItem *it, NSString *art, BOOL menu) {
    if ([it.view isKindOfClass:TPSToolbarArtButton.class]) return;
    TPSToolbarArtButton *b = [[TPSToolbarArtButton alloc] initWithFrame:NSMakeRect(0, 0, 40, 23)];
    b.art = art; b.bordered = NO; b.title = @"";
    b.target = it.target; b.action = it.action;
    if (menu) { b.menuItem = it; if ([it.view isKindOfClass:NSPopUpButton.class]) b.popup = (NSPopUpButton *)it.view; }
    b.toolTip = it.toolTip;
    it.view = b;
}

static NSString *tl_ql_identifier(id controller, NSToolbar *tb) {
    static NSString *found;
    if (found) return found;
    NSArray *allowed = [controller respondsToSelector:@selector(toolbarAllowedItemIdentifiers:)] ? [controller toolbarAllowedItemIdentifiers:tb] : nil;
    SEL plain = @selector(toolbar:itemForItemIdentifier:willBeInsertedIntoToolbar:), plist = NSSelectorFromString(@"toolbar:itemForItemIdentifier:withPropertyListRepresentation:willBeInsertedIntoToolbar:");
    for (NSString *ident in allowed) {
        id item = nil;
        @try {
            if ([controller respondsToSelector:plain]) item = ((id (*)(id, SEL, id, id, BOOL))objc_msgSend)(controller, plain, tb, ident, NO);
            else if ([controller respondsToSelector:plist]) item = ((id (*)(id, SEL, id, id, id, BOOL))objc_msgSend)(controller, plist, tb, ident, nil, NO);
        } @catch (__unused NSException *e) {}
        if (tl_is(item, "TQuickLookToolbarItem")) { found = ident; break; }
    }
    tl_log([NSString stringWithFormat:@"toolbar: quick look identifier %@ (of %lu allowed)", found, (unsigned long)allowed.count]);
    return found;
}

// SL's set: Quick Look in grouping's place (Finder's own item; the toolbar saves it like any customisation)
static void tl_insert_quicklook(id controller, NSToolbar *tb) {
    for (NSToolbarItem *i in tb.items) if (tl_is(i, "TQuickLookToolbarItem")) return;
    NSString *ql = tl_ql_identifier(controller, tb);
    NSUInteger at = NSNotFound;
    for (NSUInteger k = 0; k < tb.items.count; k++) if (tl_is(tb.items[k], "TArrangementToolbarItem")) at = k;
    if (!ql || at == NSNotFound) return;
    [tb insertItemWithItemIdentifier:ql atIndex:at];
}

static void tl_style_item(NSToolbarItem *it) {
    if (tl_is(it, "TArrangementToolbarItem") || tl_is(it, "TShareToolbarItem") || tl_is(it, "TTagsToolbarItem")
        || [it.itemIdentifier isEqualToString:NSToolbarSpaceItemIdentifier]) {          // spaces: laid out by us (Sequoia counts 24 each toward overflowing)
        if ([it respondsToSelector:@selector(setHidden:)] && !it.hidden) it.hidden = YES;
    } else if (tl_is(it, "TQuickLookToolbarItem")) {
        if (!it.action) it.action = NSSelectorFromString(@"cmdQuickLookFromToolbar:");
        tl_button(it, @"eye", NO);
    } else if (tl_is(it, "TActionToolbarItem")) tl_button(it, @"gear", YES);
}

@interface TPS_TToolbarController : NSObject @end
@implementation TPS_TToolbarController
- (NSMenu *)historySearchTemplate { return nil; }    // SL's field had no Recent Searches menu (-configureSuggestions sets this on the cell)
- (void)toolbarWillAddItem:(NSNotification *)n {
    ZKOrig(void, n);
    NSToolbarItem *it = n.userInfo[@"item"];
    NSToolbar *tb = n.object;
    if (![tb isKindOfClass:NSToolbar.class] || !tl_is(tb, "TToolbar")) return;
    tl_style_item(it);
    if ([it isKindOfClass:NSToolbarItemGroup.class]) ((NSToolbarItemGroup *)it).controlRepresentation = NSToolbarItemGroupControlRepresentationExpanded;
    if ([it respondsToSelector:@selector(setAllowsButtonRepresentation:)]) ((void (*)(id, SEL, BOOL))objc_msgSend)(it, @selector(setAllowsButtonRepresentation:), NO);
    // SL's order of giving way (VM, narrow window): Search, then Action, into »; back/forward, the views and the eye stay
    it.visibilityPriority = tl_is(it, "TSearchToolbarItem") ? NSToolbarItemVisibilityPriorityLow - 1 : tl_is(it, "TActionToolbarItem") ? NSToolbarItemVisibilityPriorityLow
        : tl_is(it, "TViewSwitcherToolbarItemGroup") || tl_is(it, "TQuickLookToolbarItem") || tl_is(it, "TBackForwardToolbarItem") ? NSToolbarItemVisibilityPriorityUser : it.visibilityPriority;
    tl_log([NSString stringWithFormat:@"toolbar item %s %@ priority %ld size %@", object_getClassName(it), it.itemIdentifier, (long)it.visibilityPriority, NSStringFromSize(it.view.fittingSize)]);
    if (tl_is(it, "TArrangementToolbarItem")) {
        __weak id c = self; __weak NSToolbar *wt = tb;
        dispatch_async(dispatch_get_main_queue(), ^{ if (c && wt) tl_insert_quicklook(c, wt); });
    }
}
@end

@interface TPSToolbarPill : NSButton @end
@implementation TPSToolbarPill {
    BOOL _hover;
    NSTrackingArea *_track;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return NO; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil];
    [self addTrackingArea:_track];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    NSWindow *w = self.window;
    NSString *state = self.isHighlighted ? @"pressed" : _hover ? @"rollover" : NSApp.isActive && w.isKeyWindow ? @"active" : @"inactive";   // SL: no main-not-key state; a key sheet leaves the pill inactive
    [[TPSCarousel pixelArt:[@"tl-toolbar-" stringByAppendingString:state]] drawInRect:NSMakeRect(0, 0, 20, 13) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                                                                              fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
- (void)toggle:(id)sender { [self.window toggleToolbarShown:sender]; }
- (void)refresh { self.needsDisplay = YES; }
@end

static void tl_pill(NSView *bar) {
    NSWindow *w = bar.window;
    if (![tb_kind(w) isEqualToString:@"unified"] || !w.toolbar) return;
    TPSToolbarPill *p = nil;
    for (NSView *v in bar.subviews) if ([v isKindOfClass:TPSToolbarPill.class]) p = (TPSToolbarPill *)v;
    if (!p) {
        p = [[TPSToolbarPill alloc] initWithFrame:NSMakeRect(0, 0, 20, 13)];
        p.bordered = NO; p.title = @""; p.target = p; p.action = @selector(toggle:);
        [p setButtonType:NSButtonTypeMomentaryChange];
        [bar addSubview:p];
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:p selector:@selector(refresh) name:n object:w];
    }
    NSRect f = NSMakeRect(NSWidth(bar.bounds) - 28, bar.isFlipped ? 6 : NSHeight(bar.bounds) - 6 - 13, 20, 13);   // SL: 8 pt from the right, 6 under the top
    if (!NSEqualRects(p.frame, f)) p.frame = f;
}
@interface TPS_NSTitlebarView_toolbar : NSView @end
@implementation TPS_NSTitlebarView_toolbar
- (void)layout { ZKOrig(void); tl_pill(self); }
@end

// The window's floor is its views' minimums (Finder builds >= constraints from them), as in SL: SL Finder's numbers
// (-[TBrowserViewController minimumViewSize], TFlowViewController, TColumnViewController, +minimumSidebarWidth) put its
// smallest window at 135 + 1 + 192 = 328; Sequoia's (316 x 200, sidebar scroller + 128) held ours at 460
static const CGFloat kSLViewMinW = 192, kSLViewMinH = 128, kSLFlowMinH = 180, kSLColumnMinW = 208;
@interface TPS_TBrowserViewController_min : NSObject @end
@implementation TPS_TBrowserViewController_min
- (NSSize)minimumViewSize {
    NSScrollView *sv = [self respondsToSelector:@selector(scrollView)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(scrollView)) : nil;
    NSEdgeInsets in = [sv isKindOfClass:NSScrollView.class] ? sv.contentInsets : NSEdgeInsetsZero;           // Finder adds its insets too
    CGFloat h = kSLViewMinH + (tl_is(self, "TGalleryCollectionViewController") ? kSLFlowMinH : 0);           // Cover Flow: SL's flow view on top
    return NSMakeSize(kSLViewMinW + in.left + in.right, h + in.top + in.bottom);
}
@end
@interface TPS_TColumnViewController_min : NSObject @end
@implementation TPS_TColumnViewController_min
- (NSSize)minimumViewSize { NSSize s = ZKOrig(NSSize); s.width += kSLColumnMinW - kSLViewMinW; return s; }
@end
@interface TPS_TSidebarViewController_min : NSObject @end
@implementation TPS_TSidebarViewController_min
- (double)minimumSidebarWidth { return ZKOrig(double) - 8; }                   // SL's floor: scroller + 120 (Sequoia: + 128); a shrinking window squeezes it there
@end
@interface TPS_TSidebarSplitViewController : NSSplitViewController @end
@implementation TPS_TSidebarSplitViewController
- (CGFloat)splitView:(NSSplitView *)sv constrainSplitPosition:(CGFloat)p ofSubviewAt:(NSInteger)i {   // a drag stops where Finder snaps it (every name whole)
    CGFloat r = ZKOrig(CGFloat, sv, p, i);
    SEL ow = NSSelectorFromString(@"sidebarOptimalWidth");
    return [self respondsToSelector:ow] ? MAX(r, ((double (*)(id, SEL))objc_msgSend)(self, ow)) : r;
}
@end
static char kPillLockKey;                                                       // the pill's frame: Finder's own resizes (at once, and animated later) don't land
static NSRect tl_pill_frame(NSWindow *w, NSRect f) { NSValue *v = objc_getAssociatedObject(w, &kPillLockKey); return v ? v.rectValue : f; }
@interface TPS_TBrowserWindow_min : NSWindow @end
@implementation TPS_TBrowserWindow_min
- (void)setMinSize:(NSSize)s { ZKOrig(void, NSMakeSize(MIN(s.width, kSLMinW), MIN(s.height, kSLMinH))); }   // never above SL's: the views' constraints decide
- (void)setFrame:(NSRect)f display:(BOOL)d { ZKOrig(void, tl_pill_frame(self, f), d); }
- (void)setFrame:(NSRect)f display:(BOOL)d animate:(BOOL)a { ZKOrig(void, tl_pill_frame(self, f), d, a); }
@end
@interface TPS_TSidebarSplitViewItem : NSSplitViewItem @end
@implementation TPS_TSidebarSplitViewItem
- (BOOL)canCollapseFromWindowResize { return NO; }
- (BOOL)canCollapse { return NO; }                 // a drag stops at the floor (SL's splitter never collapses); hiding still collapses it
@end
// SL's pill, as SL Finder does it (RE'd: -[TBrowserWindowController animateToBrowseMode:], getBrowseModeAnimationInfo:,
// getContainerModeAnimationInfo:, configureForBrowseMode:): the window is photographed (its toolbar items apart), hidden,
// switched at once, photographed again, and an overlay window of layers cut from the two photos plays the change -
// the title/toolbar band stretched (100-pt caps, TCA3PartLayer) and cross-faded, the toolbar items faded, the sidebar
// shrunk to nothing at the window's new left edge (its content pinned left), the file area and status bar moved/faded,
// the window's shadow following - 0.33 s ease-in-out; then the real window comes back. Shared with the harness: apply()
// makes the change (Finder: its own browse-mode switch) and returns the height it adds/frees
static const CGFloat kSLPillDuration = 0.33, kSLBandCap = 100;
static char kPillSideKey, kPillFramesKey;
static BOOL gPillRunning;
BOOL tl_pill_active(NSWindow *w) { return gPillRunning; }

@interface TLPhoto : NSObject                                                     // one state of the window: images + rects (top-left)
@property CGImageRef full, items;
@property NSRect frame, band, items_r, sidebar, main, status;
@property CGFloat scale;
@end
@implementation TLPhoto
- (void)dealloc { if (_full) CGImageRelease(_full); if (_items) CGImageRelease(_items); }
@end
static CGImageRef tl_snap(NSView *v, NSRect r) {                                 // r in v's coordinates
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:r];
    if (!rep) return NULL;
    [v cacheDisplayInRect:r toBitmapImageRep:rep];
    return CGImageRetain(rep.CGImage);
}
static NSView *tl_find(NSView *v, BOOL (^ok)(NSView *)) {
    if (ok(v)) return v;
    for (NSView *s in v.subviews) { NSView *f = tl_find(s, ok); if (f) return f; }
    return nil;
}
static NSRect tl_top_left(NSView *tf, NSView *v) {                               // v's frame in the window, origin top-left
    NSRect r = [v convertRect:v.bounds toView:tf];
    if (!tf.isFlipped) r.origin.y = NSHeight(tf.bounds) - NSMaxY(r);
    return r;
}
static TLPhoto *tl_photo(NSWindow *w) {
    NSView *tf = w.contentView.superview;
    [tf layoutSubtreeIfNeeded];
    TLPhoto *p = [TLPhoto new];
    p.frame = w.frame; p.scale = w.backingScaleFactor ?: 2;
    CGFloat W = NSWidth(tf.bounds), H = NSHeight(tf.bounds);
    p.band = NSMakeRect(0, 0, W, H - NSMaxY(w.contentLayoutRect));             // title row (+ toolbar row)
    NSView *tv = w.toolbar.isVisible ? tl_find(tf, ^BOOL(NSView *v) { return tl_is(v, "NSToolbarView"); }) : nil;
    if (tv && !tv.hidden) {                                                     // the toolbar's items apart, as SL does
        p.items = tl_snap(tv, tv.bounds); p.items_r = tl_top_left(tf, tv);
        tv.hidden = YES; p.full = tl_snap(tf, tf.bounds); tv.hidden = NO;
    } else p.full = tl_snap(tf, tf.bounds);
    NSSplitView *sp = tl_split(w.contentView);
    NSView *sb = nil;
    for (NSView *pane in sp.arrangedSubviews) if (!pane.hidden && NSWidth(pane.frame) > 1 && NSMinX(pane.frame) < 1 && NSWidth(pane.frame) < NSWidth(sp.bounds) - 1) sb = pane;
    p.sidebar = sb ? tl_top_left(tf, sb) : NSZeroRect;
    if (sb) p.sidebar = NSMakeRect(NSMinX(p.sidebar), NSMinY(p.sidebar), NSWidth(p.sidebar) + sp.dividerThickness, NSHeight(p.sidebar));
    NSView *st = tl_find(w.contentView, ^BOOL(NSView *v) { return [NSStringFromClass(v.class) containsString:@"StatusBar"] && !v.hidden && NSHeight(v.frame) > 1 && NSWidth(v.frame) > 40; });
    p.status = st ? tl_top_left(tf, st) : NSZeroRect;
    CGFloat top = NSMaxY(p.band), bottom = H;                                    // the file area: under the band, beside the sidebar, off the status bar
    if (st && NSMinY(p.status) <= top + 1) top = NSMaxY(p.status);
    if (st && NSMinY(p.status) > top + 1) bottom = NSMinY(p.status);
    CGFloat left = sb ? NSMaxX(p.sidebar) : 0;
    p.main = NSMakeRect(left, top, W - left, MAX(0, bottom - top));
    return p;
}
static CALayer *tl_piece(CGImageRef img, NSRect r, NSSize full, CGFloat scale) { // a layer cut from a photo (r: top-left points)
    CALayer *l = [CALayer layer];
    l.contents = (__bridge id)img; l.contentsScale = scale;
    l.contentsRect = CGRectMake(NSMinX(r) / full.width, (full.height - NSMaxY(r)) / full.height, NSWidth(r) / full.width, NSHeight(r) / full.height);   // unit space: y from the image's bottom
    return l;
}
static CALayer *tl_strip(CGImageRef img, NSRect r, NSSize full, CGFloat scale) {  // stretched across only: SL's 100-pt caps
    CALayer *l = tl_piece(img, r, full, scale);
    CGFloat cap = MIN(kSLBandCap, NSWidth(r) / 2 - 1);
    l.contentsCenter = CGRectMake(cap / NSWidth(r), 0, (NSWidth(r) - 2 * cap) / NSWidth(r), 1);
    return l;
}
static CALayer *tl_pinned(CGImageRef img, CGFloat scale) {                     // a photo shown unscaled in a clip (placed by tl_pin)
    CALayer *c = [CALayer layer]; c.masksToBounds = YES;
    CALayer *l = [CALayer layer]; l.contents = (__bridge id)img; l.contentsScale = scale;
    [c addSublayer:l];
    return c;
}
static CGRect tl_bl(NSRect r, CGFloat ch) { return CGRectMake(NSMinX(r), ch - NSMaxY(r), NSWidth(r), NSHeight(r)); }   // top-left → a parent's bottom-left
static void tl_pin(CALayer *c, NSRect frame, CGFloat parentH, NSRect crop, NSSize full) {   // c at frame; its photo's crop pinned to c's top-left
    c.frame = tl_bl(frame, parentH);
    c.sublayers.firstObject.frame = tl_bl(NSMakeRect(-NSMinX(crop), -NSMinY(crop), full.width, full.height), NSHeight(frame));
}
static __weak NSWindow *gPillOverlay;
NSWindow *tl_pill_overlay(void) { return gPillOverlay; }                         // the harness watches it
void tl_browse_animate(NSWindow *w, BOOL show, CGFloat side, CGFloat (^apply)(void)) {
    if (!w.isVisible || gPillRunning) { [NSAnimationContext beginGrouping]; NSAnimationContext.currentContext.duration = 0; apply(); [NSAnimationContext endGrouping]; return; }
    gPillRunning = YES;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSDisableScreenUpdates();                                                   // SL: CGSDisableUpdate while it photographs and swaps
#pragma clang diagnostic pop
    TLPhoto *A = tl_photo(w);
    NSRect fA = w.frame;
    // the overlay goes up first, showing photo A (the window as it is), and the real window goes out of sight under it
    NSRect O = NSInsetRect(fA, -(side + 80), -120);                             // room for the motion and the shadow
    NSWindow *ov = [[NSWindow alloc] initWithContentRect:O styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    ov.opaque = NO; ov.backgroundColor = NSColor.clearColor; ov.hasShadow = NO; ov.level = w.level; ov.ignoresMouseEvents = YES; ov.releasedWhenClosed = NO;
    gPillOverlay = ov;
    NSView *host = ov.contentView; host.wantsLayer = YES;
    CALayer *root = host.layer;                                                 // bottom-left throughout (flipping isn't inherited by grandchildren)
    CALayer *interim = [CALayer layer]; interim.contents = (__bridge id)A.full; interim.contentsScale = A.scale;
    interim.frame = CGRectMake(NSMinX(fA) - NSMinX(O), NSMinY(fA) - NSMinY(O), NSWidth(fA), NSHeight(fA));
    interim.shadowOpacity = 0.5; interim.shadowRadius = 12; interim.shadowOffset = CGSizeMake(0, -8);
    [CATransaction begin]; [CATransaction setDisableActions:YES]; [root addSublayer:interim]; [CATransaction commit];
    [ov orderWindow:NSWindowAbove relativeTo:w.windowNumber];
    [ov displayIfNeeded]; [CATransaction flush];
    w.alphaValue = 0;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSEnableScreenUpdates();
#pragma clang diagnostic pop
    // the switch, out of sight and at once (Finder shows/collapses the sidebar and moves the status bar on later turns)
    NSValue *lock = [NSValue valueWithRect:fA];
    objc_setAssociatedObject(w, &kPillLockKey, lock, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0; NSAnimationContext.currentContext.allowsImplicitAnimation = NO;
    CGFloat dh = apply();
    NSSplitView *sp = tl_split(w.contentView);
    NSSplitViewController *svc = [sp.delegate isKindOfClass:NSSplitViewController.class] ? (NSSplitViewController *)sp.delegate : nil;
    NSSplitViewItem *sbItem = nil;
    for (NSSplitViewItem *it in svc.splitViewItems)
        if (it.behavior == NSSplitViewItemBehaviorSidebar || [NSStringFromClass(it.class) containsString:@"Sidebar"]) sbItem = it;
    if (sbItem.collapsed == show) sbItem.collapsed = !show;
    NSArray *was = objc_getAssociatedObject(w, &kPillFramesKey);               // SL: hiding shrinks by the sidebar and the row, showing goes straight back
    NSRect fT;
    if (show && was.count == 2 && NSEqualRects([was[1] rectValue], fA)) fT = [was[0] rectValue];
    else { CGFloat dx = show ? -side : side, sh = show ? dh : -dh; fT = NSMakeRect(NSMinX(fA) + dx, NSMinY(fA) - sh, NSWidth(fA) - dx, NSHeight(fA) + sh); }
    objc_setAssociatedObject(w, &kPillLockKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [w setFrame:fT display:NO];
    lock = [NSValue valueWithRect:w.frame];
    objc_setAssociatedObject(w, &kPillLockKey, lock, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(w, &kPillFramesKey, show ? nil : @[[NSValue valueWithRect:fA], lock], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [NSAnimationContext endGrouping];
    // ... and let it: the second photo has to be the final window (else the real one differs from the overlay's last frame)
    NSView *sbPane = nil;
    for (NSView *pane in sp.arrangedSubviews) if ([sbItem.viewController.view isDescendantOf:pane]) sbPane = pane;
    NSString *(^state)(void) = ^NSString *{
        NSView *st = tl_find(w.contentView, ^BOOL(NSView *v) { return [NSStringFromClass(v.class) containsString:@"StatusBar"] && !v.hidden && NSHeight(v.frame) > 1 && NSWidth(v.frame) > 40; });
        return [NSString stringWithFormat:@"%@|%@|%@|%d", NSStringFromRect(w.frame), st ? NSStringFromRect([st convertRect:st.bounds toView:nil]) : @"-", NSStringFromRect(sbPane.frame), sbPane.hidden];
    };
    NSString *last = nil; int still = 0;
    for (int k = 0; k < 50 && still < 3; k++) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        [w.contentView.superview layoutSubtreeIfNeeded];
        BOOL there = !sbPane || (show ? !sbPane.hidden && NSWidth(sbPane.frame) > 1 : sbPane.hidden);
        NSString *now = state();
        still = there && [now isEqualToString:last] ? still + 1 : 0;
        last = now;
    }
    TLPhoto *B = tl_photo(w);
    NSRect (^whole)(TLPhoto *) = ^NSRect(TLPhoto *p) {                           // a state's window, in the overlay
        return NSMakeRect(NSMinX(p.frame) - NSMinX(O), NSMaxY(O) - NSMaxY(p.frame), NSWidth(p.frame), NSHeight(p.frame));
    };
    TLPhoto *wide = show ? B : A;                                              // the state with the sidebar
    CGFloat tbA = NSHeight(A.band) - 22, tbB = NSHeight(B.band) - 22;              // toolbar rows (title row: 22)
    TLPhoto *tbp = tbA > tbB ? A : B;
    BOOL (^atBottom)(TLPhoto *) = ^BOOL(TLPhoto *p) { return NSMinY(p.status) > NSHeight(p.frame) / 2; };
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    CALayer *body = [CALayer layer];                                            // the window's shadow, following its rect (an opaque body: shadowPath won't animate)
    body.backgroundColor = NSColor.whiteColor.CGColor;
    body.shadowOpacity = 0.5; body.shadowRadius = 12; body.shadowOffset = CGSizeMake(0, -8);
    [root addSublayer:body];
    CALayer *clip = [CALayer layer]; clip.masksToBounds = YES; [root addSublayer:clip];   // the real window's outline (10-pt corners, measured)
    clip.cornerRadius = body.cornerRadius = 10;
    CALayer *side_l = NSIsEmptyRect(wide.sidebar) ? nil : tl_pinned(wide.full, wide.scale);   // pinned left
    if (side_l) [clip addSublayer:side_l];
    CALayer *mainA = tl_pinned(A.full, A.scale), *mainB = tl_pinned(B.full, B.scale);   // over the sidebar; the old file area fading into the new
    [clip addSublayer:mainA]; [clip addSublayer:mainB];
    CALayer *stA = NSIsEmptyRect(A.status) ? nil : tl_piece(A.full, A.status, A.frame.size, A.scale);
    CALayer *stB = NSIsEmptyRect(B.status) ? nil : tl_piece(B.full, B.status, B.frame.size, B.scale);
    if (stA) [clip addSublayer:stA];
    if (stB) [clip addSublayer:stB];
    CALayer *titleA = tl_strip(A.full, NSMakeRect(0, 0, NSWidth(A.frame), 22), A.frame.size, A.scale);
    CALayer *titleB = tl_strip(B.full, NSMakeRect(0, 0, NSWidth(B.frame), 22), B.frame.size, B.scale);
    CALayer *row = [CALayer layer]; row.masksToBounds = YES;                     // the toolbar row: covered/uncovered from below
    CALayer *rowBg = MAX(tbA, tbB) > 0 ? tl_strip(tbp.full, NSMakeRect(0, 22, NSWidth(tbp.frame), MAX(tbA, tbB)), tbp.frame.size, tbp.scale) : nil;
    CALayer *items = tbp.items ? tl_piece(tbp.items, NSMakeRect(0, 0, NSWidth(tbp.items_r), NSHeight(tbp.items_r)), tbp.items_r.size, tbp.scale) : nil;
    if (rowBg) [row addSublayer:rowBg];
    if (items) [row addSublayer:items];
    for (CALayer *l in @[titleA, titleB, row]) [clip addSublayer:l];
    CGFloat OH = NSHeight(O);
    void (^lay)(BOOL) = ^(BOOL end) {
        TLPhoto *p = end ? B : A;
        NSRect W = whole(p);
        CGFloat ww = NSWidth(W), hh = NSHeight(W);
        clip.frame = body.frame = tl_bl(W, OH);
        titleA.frame = titleB.frame = tl_bl(NSMakeRect(0, 0, ww, 22), hh);
        titleA.opacity = end ? 0 : 1; titleB.opacity = end ? 1 : 0;
        CGFloat tb = end ? tbB : tbA, tbMax = MAX(tbA, tbB);
        row.frame = tl_bl(NSMakeRect(0, 22, ww, tb), hh);
        rowBg.frame = tl_bl(NSMakeRect(0, 0, ww, tbMax), tb);                   // pinned to the row's top: the content's edge covers it
        if (items) { items.frame = tl_bl(NSMakeRect(NSMinX(tbp.items_r), NSMinY(tbp.items_r) - 22, NSWidth(tbp.items_r), NSHeight(tbp.items_r)), tb); items.opacity = (tbp == B) == end ? 1 : 0; }
        tl_pin(mainA, p.main, hh, A.main, A.frame.size); mainA.opacity = end ? 0 : 1;   // the file area: p's rect, each photo pinned top-left in it
        tl_pin(mainB, p.main, hh, B.main, B.frame.size); mainB.opacity = end ? 1 : 0;
        if (side_l) {                                                           // from the window's edge to the file area, below the band
            NSRect crop = NSMakeRect(NSMinX(wide.sidebar), NSMinY(wide.main), NSWidth(wide.sidebar), NSMaxY(wide.sidebar) - NSMinY(wide.main));
            tl_pin(side_l, NSMakeRect(0, NSMinY(p.main), NSMinX(p.main), NSHeight(crop)), hh, crop, wide.frame.size);
        }
        if (stA) { NSRect r = A.status; if (end && atBottom(A)) r.origin.y += NSHeight(B.frame) - NSHeight(A.frame); stA.frame = tl_bl(r, hh); stA.opacity = end ? 0 : 1; }
        if (stB) { NSRect r = B.status; if (!end && atBottom(B)) r.origin.y += NSHeight(A.frame) - NSHeight(B.frame); stB.frame = tl_bl(r, hh); stB.opacity = end ? 1 : 0; }
    };
    lay(NO);
    [interim removeFromSuperlayer];                                             // the same picture, now in pieces
    [CATransaction commit];
    [CATransaction flush];
    NSTimeInterval d = (NSEvent.modifierFlags & NSEventModifierFlagShift) ? 3.0 : kSLPillDuration;   // SL: shift = slow motion
    [CATransaction begin];
    [CATransaction setAnimationDuration:d];
    [CATransaction setAnimationTimingFunction:[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut]];
    [CATransaction setCompletionBlock:^{                                          // the real window back OVER the overlay, freshly drawn;
        [w displayIfNeeded];                                                    // the overlay leaves a beat later, unseen underneath
        w.alphaValue = 1;
        [w orderWindow:NSWindowAbove relativeTo:ov.windowNumber];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [ov orderOut:nil]; gPillRunning = NO; });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (objc_getAssociatedObject(w, &kPillLockKey) == lock) objc_setAssociatedObject(w, &kPillLockKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); });
    }];
    lay(YES);
    [CATransaction commit];
}
@interface TPS_TBrowserWindowController_mode : NSObject @end
@implementation TPS_TBrowserWindowController_mode
- (void)animateToBrowseMode:(BOOL)browse {
    NSWindow *w = [self respondsToSelector:@selector(window)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(window)) : nil;
    if (!bb_ours(w) || w.toolbar.isVisible == browse || (w.styleMask & NSWindowStyleMaskFullScreen)) { ZKOrig(void, browse); return; }
    NSSplitView *sp = tl_split(w.contentView);
    CGFloat side = 0;
    if (browse) side = [objc_getAssociatedObject(w, &kPillSideKey) doubleValue];   // exactly what hiding took (no creeping)
    else {
        for (NSView *pane in sp.arrangedSubviews) if (!pane.hidden && NSMinX(pane.frame) < 1 && NSWidth(pane.frame) < NSWidth(sp.bounds) - 1) side = NSWidth(pane.frame);
        if (side > 0) side += sp.dividerThickness;
        objc_setAssociatedObject(w, &kPillSideKey, @(side), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    IMP orig = (IMP)ZKOriginalImplementation(self, _cmd, __PRETTY_FUNCTION__);
    id me = self; SEL cmd = _cmd;
    tl_browse_animate(w, browse, side, ^CGFloat {
        ((void (*)(id, SEL, BOOL))orig)(me, cmd, browse);
        SEL cs = sel_registerName("cmdToggleStatusBar:");                  // SL: the toolbar brings the status bar back
        if (browse && !bb_call_bool(me, "isStatusBarVisible") && [me respondsToSelector:cs]) ((void (*)(id, SEL, id))objc_msgSend)(me, cs, nil);
        return 32;                                                             // the toolbar row (titlebar.m's 32); Finder resizes for its status bar itself
    });
    tl_log([NSString stringWithFormat:@"pill: browse %d, sidebar %.0f, frame now %@", browse, side, NSStringFromRect(w.frame)]);
}
@end

@interface TPS_NSToolbarItemGroup : NSToolbarItem @end
@implementation TPS_NSToolbarItemGroup
- (NSToolbarItemGroupControlRepresentation)controlRepresentation { return NSToolbarItemGroupControlRepresentationExpanded; }
@end

// SL keeps the view buttons and sends what doesn't fit to the » menu (Search, Action): never a picker or a magnifier button
@interface TPS_NSSearchToolbarItem : NSToolbarItem @end
@implementation TPS_NSSearchToolbarItem
- (NSToolbarItemVisibilityPriority)visibilityPriority { return tl_is(self.toolbar, "TToolbar") ? NSToolbarItemVisibilityPriorityLow - 1 : ZKOrig(NSToolbarItemVisibilityPriority); }   // Finder's answers 1001
- (BOOL)allowsButtonRepresentation { return tl_is(self.toolbar, "TToolbar") ? NO : ZKOrig(BOOL); }
@end
@interface TPS_NSToolbarItemViewer : NSView @end
@implementation TPS_NSToolbarItemViewer
- (BOOL)alwaysWantsOverflowTransitions { return tl_toolbar_view(self) ? NO : ZKOrig(BOOL); }   // SL: no fade in or out
- (NSSize)compressedMinSize {
    NSSize s = ZKOrig(NSSize);
    NSToolbarItem *it = [self valueForKey:@"item"];
    if ([it isKindOfClass:NSToolbarItemGroup.class] && ((NSToolbarItemGroup *)it).subitems.count == 4 && tl_toolbar_view(self))
        s.width = MAX(s.width, 28 + 27 + 27 + 29 + 2);
    if ([it isKindOfClass:NSSearchToolbarItem.class] && tl_toolbar_view(self) && [tb_kind(self.window) isEqualToString:@"unified"])
        s.width = MIN(s.width, kSLSearchMin);                                       // SL's search item: 60 at its narrowest (Sequoia keeps 166)
    return s;
}
@end

// SL's » (SArtFile s157), etched like the other toolbar glyphs
@interface TPS_NSToolbarClippedItemsIndicator : NSPopUpButton @end
@implementation TPS_NSToolbarClippedItemsIndicator
- (id)clipIndicatorImage {
    if (!tl_glyph_image(@"chevron")) return ZKOrig(id);
    static int n; if (n++ < 2) tl_log(@"toolbar: sl's chevron given to the overflow button");
    static NSImage *img;
    if (!img) img = [NSImage imageWithSize:NSMakeSize(14, 12) flipped:YES drawingHandler:^BOOL(NSRect r) { tl_glyph(@"chevron", r, @"normal", YES); return YES; }];
    return img;
}
@end

void toolbar_install(void) {
    tl_pin_viewers();
    BOOL c = objc_getClass("TToolbarController") && ZKSwizzle(TPS_TToolbarController, TToolbarController);
    BOOL p = objc_getClass("NSTitlebarView") && ZKSwizzle(TPS_NSTitlebarView_toolbar, NSTitlebarView);
    BOOL g = objc_getClass("NSSegmentItemBezelView") && ZKSwizzle(TPS_NSSegmentItemBezelView, NSSegmentItemBezelView);
    BOOL v = objc_getClass("NSToolbarView") && ZKSwizzle(TPS_NSToolbarView_tl, NSToolbarView);
    BOOL sf = ZKSwizzle(TPS_NSSearchField_tl, NSSearchField) && ZKSwizzle(TPS_NSSearchFieldCell_tl, NSSearchFieldCell)
        && (!objc_getClass("SGTSearchFieldCell") || ZKSwizzle(TPS_SGTSearchFieldCell, SGTSearchFieldCell));
    BOOL mw = objc_getClass("TBrowserWindow") && ZKSwizzle(TPS_TBrowserWindow_min, TBrowserWindow)
        && (!objc_getClass("TBrowserViewController") || ZKSwizzle(TPS_TBrowserViewController_min, TBrowserViewController))
        && (!objc_getClass("TColumnViewController") || ZKSwizzle(TPS_TColumnViewController_min, TColumnViewController))
        && (!objc_getClass("TSidebarViewController") || ZKSwizzle(TPS_TSidebarViewController_min, TSidebarViewController));
    BOOL sv = objc_getClass("TSidebarSplitViewItem") && ZKSwizzle(TPS_TSidebarSplitViewItem, TSidebarSplitViewItem)
        && (!objc_getClass("TSidebarSplitViewController") || ZKSwizzle(TPS_TSidebarSplitViewController, TSidebarSplitViewController))
        && (!objc_getClass("TBrowserWindowController") || ZKSwizzle(TPS_TBrowserWindowController_mode, TBrowserWindowController))
;
    BOOL ig = ZKSwizzle(TPS_NSToolbarItemGroup, NSToolbarItemGroup) && ZKSwizzle(TPS_NSSearchToolbarItem, NSSearchToolbarItem)
        && (!objc_getClass("NSToolbarItemViewer") || ZKSwizzle(TPS_NSToolbarItemViewer, NSToolbarItemViewer))
        &&(!objc_getClass("NSToolbarClippedItemsIndicator") || ZKSwizzle(TPS_NSToolbarClippedItemsIndicator, NSToolbarClippedItemsIndicator));
    tl_log([NSString stringWithFormat:@"install: toolbar TToolbarController %@ NSTitlebarView(pill) %@ segments %@ toolbar-row %@ search %@ min-size %@ sidebar-stays %@ groups-expanded %@",
            c ? @"OK" : @"FAILED", p ? @"OK" : @"FAILED", g ? @"OK" : @"FAILED", v ? @"OK" : @"FAILED", sf ? @"OK" : @"FAILED", mw ? @"OK" : @"FAILED", sv ? @"OK" : @"FAILED", ig ? @"OK" : @"FAILED"]);
}

#pragma mark - listview

static const CGFloat kListRow = 19, kListBand = 18, kHeader = 16, kFinderRow = 20;
static const CGFloat kRowCaps = 5.5, kHeaderCaps = 4;
static const CGFloat kNameX = 20, kListTextX = 12, kSizeRight = 12;
static const CGFloat kHeaderNameX = 46, kHeaderX = 12, kHeaderSizeRight = 15;

static void lv_log(NSString *s) {
    FILE *f = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL lv_is(id o, const char *c) {                    // the panel service: FinderKit's FI_ twin of the Finder class
    Class k = objc_getClass(c);
    if (!k && cv_service) { char t[64]; snprintf(t, sizeof t, "FI_%s", c); k = objc_getClass(t); }
    return k && [o isKindOfClass:k];
}
static NSColor *lv_rgb(unsigned c) { return [NSColor colorWithSRGBRed:(c >> 16) / 255.0 green:((c >> 8) & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; }
static NSFont *lv_font(CGFloat size) { return [NSFont fontWithName:@"LucidaGrande" size:size] ?: [NSFont systemFontOfSize:size]; }
static id lv_kv(id o, NSString *k) { @try { return [o valueForKey:k]; } @catch (__unused NSException *e) { return nil; } }
static BOOL lv_bool(id o, NSString *k) { return [lv_kv(o, k) boolValue]; }
static BOOL lv_active(NSWindow *w) { return cv_service ? w.isKeyWindow : NSApp.isActive && (w.isKeyWindow || w.isMainWindow); }   // the service is never the active app

// a label's frame putting its caps `caps` under `top` (flipped distance from the host's top), from x, `right` short of the end
static void lv_place(NSTextField *t, NSView *host, CGFloat caps, CGFloat x, CGFloat right) {
    if (!t) return;
    NSFont *f = t.font;
    CGFloat h = ceil(f.ascender - f.descender) + 1, y = caps + f.capHeight - f.ascender - kLabelTop;
    NSRect r = NSMakeRect(x, host.isFlipped ? y : NSHeight(host.bounds) - y - h, MAX(0, NSWidth(host.bounds) - x - right), h);
    if (!NSEqualRects(t.frame, r)) t.frame = r;
}

@interface TPS_NSColor_list : NSColor @end
@implementation TPS_NSColor_list
+ (NSArray<NSColor *> *)alternatingContentBackgroundColors { return @[NSColor.whiteColor, lv_rgb(0xedf3fe)]; }
+ (NSArray<NSColor *> *)controlAlternatingRowBackgroundColors { return @[NSColor.whiteColor, lv_rgb(0xedf3fe)]; }
@end

static NSFont *lv_sl_font(NSFont *f) { return !f || [f.fontName isEqualToString:@"LucidaGrande"] ? f : lv_font(f.pointSize == 13 ? 12 : f.pointSize); }

// Finder keeps its cell fonts in the controller and hands them to every cell it fills: SL's Lucida there, before rows are made
static void lv_fonts(id vc) {
    for (NSString *n in @[@"_nameCellViewFont", @"_cellViewFont", @"_monospacedDigitsCellViewFont"]) {
        Ivar iv = class_getInstanceVariable(object_getClass(vc), n.UTF8String);
        id f = iv ? object_getIvar(vc, iv) : nil;
        if ([f isKindOfClass:NSFont.class] && lv_sl_font(f) != f) object_setIvarWithStrongDefault(vc, iv, lv_sl_font(f));
    }
}

// SL: an opened folder wears the open-folder icon - disclosed in list view and Cover Flow's list, and every folder of the
// path in column view (each column's selected folder, i.e. any column but the last). The grid keeps its own.
// Finder fills a row's icon before the cell is in its table (-[TListViewController updateIconForNameCellView:node:] /
// -[TColumnViewController updateColumnCellView:...]), so those only remember the node's verdict and the cell's own layout
// (plus the expand / selection callbacks) decides.
static NSString *st_art_dir(void);
static char kLvStock, kLvFolder;
static NSImage *lv_open_art(void) {
    static NSImage *art;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ art = [[NSImage alloc] initWithContentsOfFile:[st_art_dir() stringByAppendingPathComponent:@"doc-CoreTypes-OpenFolderIcon.icns"]]; });
    return art;
}
static id lv_icon_view(id cell) {                                          // TListNameCellView's _iconImageView: a TBasicImageView (NOT an NSImageView), image/setImage:
    id iv = lv_kv(cell, @"iconImageView");
    if ([iv respondsToSelector:@selector(image)]) return iv;
    if ([cell respondsToSelector:@selector(imageView)] && [((NSTableCellView *)cell).imageView respondsToSelector:@selector(image)]) return ((NSTableCellView *)cell).imageView;
    for (NSView *v in [(NSView *)cell subviews]) if ([v respondsToSelector:@selector(image)] && NSMinX(v.frame) < 24) return v;
    return nil;
}
static NSImage *lv_icon_now(id cell) {
    id iv = lv_icon_view(cell);
    id img = [iv respondsToSelector:@selector(image)] ? ((id (*)(id, SEL))objc_msgSend)(iv, @selector(image)) : nil;
    return [img isKindOfClass:NSImage.class] ? img : nil;
}
static void lv_set_icon(id cell, NSImage *img) {
    if (!img) return;
    SEL s = @selector(setIconImage:);
    if ([cell respondsToSelector:s]) ((void (*)(id, SEL, id))objc_msgSend)(cell, s, img);      // Finder's own setter keeps its bookkeeping
    id iv = lv_icon_view(cell);                                                               // …and the view itself, for the cells it doesn't cover
    if (lv_icon_now(cell) != img && [iv respondsToSelector:@selector(setImage:)]) ((void (*)(id, SEL, id))objc_msgSend)(iv, @selector(setImage:), img);
}
static BOOL lv_special_folder(NSURL *u) {                                  // Applications, Music, Public…: SL kept their own art
    static NSSet<NSString *> *abs, *home;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        abs = [NSSet setWithArray:@[@"/Applications", @"/Applications/Utilities", @"/Library", @"/System", @"/System/Library", @"/System/Applications",
                                    @"/Users", @"/Users/Shared", @"/Network", @"/Developer"]];
        home = [NSSet setWithArray:@[@"Applications", @"Desktop", @"Documents", @"Downloads", @"Library", @"Movies", @"Music", @"Pictures", @"Public", @"Sites", @"Public/Drop Box"]];
    });
    NSString *p = u.URLByStandardizingPath.path, *h = NSHomeDirectory();
    if (!p.length || [abs containsObject:p] || [p isEqualToString:h]) return YES;
    return [p hasPrefix:[h stringByAppendingString:@"/"]] && [home containsObject:[p substringFromIndex:h.length + 1]];
}
static BOOL lv_plain_folder(const struct TFENode *node) {                  // a folder with the plain icon: not a volume, package or special folder
    NSURL *u = nil;
    @try { if (node && node->ref) u = tps_url_for((TPSNodeRet *)node); } @catch (__unused NSException *e) { return NO; }
    static int n; static BOOL slashless;                       // Finder's URL for a folder ends in "/": a file's row asks the disk nothing (a round trip
    if (!u.hasDirectoryPath && !slashless && n >= 8) return NO; // per row on a share); the first rows check anyway, and one slashless folder ends that
    static NSCache *seen; NSString *key = u.absoluteString; NSNumber *was = key ? [seen objectForKey:key] : nil;
    if (was) return was.boolValue;                              // a folder's verdict: once per session (row refreshes re-ask)
    NSNumber *dir = nil, *pkg = nil, *vol = nil;
    BOOL ok = [u getResourceValue:&dir forKey:NSURLIsDirectoryKey error:NULL] && dir.boolValue;
    if (ok && !u.hasDirectoryPath) slashless = YES;
    if (ok) { [u getResourceValue:&pkg forKey:NSURLIsPackageKey error:NULL]; [u getResourceValue:&vol forKey:NSURLIsVolumeKey error:NULL]; }
    BOOL plain = ok && !pkg.boolValue && !vol.boolValue && !lv_special_folder(u);
    if (!seen) seen = [NSCache new];
    if (key && dir) [seen setObject:@(plain) forKey:key];
    if (n++ < 8) lv_log([NSString stringWithFormat:@"openfolder: mark %@ dir %d slash %d pkg %d vol %d -> %d", u.path ?: @"(no url)", dir.boolValue, u.hasDirectoryPath, pkg.boolValue, vol.boolValue, plain]);
    return plain;
}
static void lv_mark(id cell, const struct TFENode *node) {                 // Finder just set this cell's icon: remember it and the verdict
    NSImage *now = lv_icon_now(cell);
    if (now && now != lv_open_art()) objc_setAssociatedObject(cell, &kLvStock, now, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kLvFolder, lv_plain_folder(node) ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void lv_tables(NSView *v, NSMutableArray<NSTableView *> *out) { for (NSView *s in v.subviews) { if ([s isKindOfClass:NSTableView.class]) [out addObject:(NSTableView *)s]; lv_tables(s, out); } }
static BOOL lv_right_column(NSTableView *tv) {                             // a column further right = this folder's contents are showing
    NSView *browser = tv;
    while (browser && ![browser isKindOfClass:NSBrowser.class]) browser = browser.superview;
    if (!browser) return NO;
    NSMutableArray<NSTableView *> *all = [NSMutableArray array];
    lv_tables(browser, all);
    CGFloat mine = NSMinX([tv convertRect:tv.bounds toView:browser]);
    for (NSTableView *t in all) if (t != tv && NSMinX([t convertRect:t.bounds toView:browser]) > mine + 1) return YES;
    return NO;
}
static void lv_apply(id cell) {                                            // open or shut, from where the cell actually sits
    if (![objc_getAssociatedObject(cell, &kLvFolder) boolValue]) return;
    BOOL open = NO;
    for (NSView *v = [cell superview]; v; v = v.superview) {
        if ([v isKindOfClass:NSOutlineView.class]) {                       // list view, Cover Flow: disclosed
            NSOutlineView *ov = (NSOutlineView *)v;
            NSInteger row = [ov rowForView:cell];
            open = row >= 0 && [ov isItemExpanded:[ov itemAtRow:row]];
            break;
        }
        if ([v isKindOfClass:NSTableView.class]) {                         // column view: this column's selected folder, with a column to its right
            NSTableView *tv = (NSTableView *)v;
            NSInteger row = [tv rowForView:cell];
            open = row >= 0 && [tv isRowSelected:row] && lv_right_column(tv);
            break;
        }
    }
    NSImage *want = open ? lv_open_art() : objc_getAssociatedObject(cell, &kLvStock);
    static int n; if (n++ < 14) lv_log([NSString stringWithFormat:@"openfolder: apply %s open %d art %d stock %d change %d", object_getClassName(cell), open,
                                        lv_open_art() != nil, objc_getAssociatedObject(cell, &kLvStock) != nil, want && lv_icon_now(cell) != want]);
    if (want && lv_icon_now(cell) != want) lv_set_icon(cell, want);
}
static void lv_apply_all(NSView *root) { for (NSView *s in root.subviews) { if ([s respondsToSelector:@selector(setIconImage:)]) lv_apply(s); lv_apply_all(s); } }
// a column's selection moves: the folder it opens wears the open icon and the old path's goes back (Finder refills
// cells only when it must, and no delegate callback follows the change - the table's own notification does)
static void lv_watch_columns(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:NSTableViewSelectionDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
            NSView *v = [n.object isKindOfClass:NSTableView.class] ? n.object : nil;
            while (v && ![v isKindOfClass:NSBrowser.class]) v = v.superview;
            if (!v) return;
            dispatch_async(dispatch_get_main_queue(), ^{ lv_apply_all(v); });                 // the clicked folder opens at once…
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ lv_apply_all(v); });   // …and again once its column is there
        }];
    });
}
static void lv_open_refresh(NSNotification *n, BOOL open) {                // the row that just opened or shut, before any layout
    NSOutlineView *ov = [n.object isKindOfClass:NSOutlineView.class] ? n.object : nil;
    id item = n.userInfo[@"NSObject"];
    NSInteger row = ov && item ? [ov rowForItem:item] : -1;
    id cell = row >= 0 ? [ov viewAtColumn:0 row:row makeIfNecessary:NO] : nil;
    if (!cell) return;
    if (open) { if ([objc_getAssociatedObject(cell, &kLvFolder) boolValue]) lv_set_icon(cell, lv_open_art()); }
    else lv_set_icon(cell, objc_getAssociatedObject(cell, &kLvStock));
}

@interface TPS_TListViewController : NSViewController @end
@implementation TPS_TListViewController
- (void)updateIconForNameCellView:(id)cell node:(const struct TFENode *)node {
    ZKOrig(void, cell, node);
    if (cv_service) return;                              // the panel's list has no open folder
    static int n; if (n++ < 4) lv_log(@"openfolder: list updateIcon hook fired");
    lv_mark(cell, node); lv_apply(cell);
}
- (void)outlineViewItemDidExpand:(NSNotification *)n { ZKOrig(void, n); lv_open_refresh(n, YES); }
- (void)outlineViewItemDidCollapse:(NSNotification *)n { ZKOrig(void, n); lv_open_refresh(n, NO); }
- (double)rowHeightForIconAndText {
    if (CV_OFF([(NSViewController *)self viewIfLoaded])) return ZKOrig(double);
    lv_fonts(self); double h = ZKOrig(double); return h == kFinderRow ? kListRow : h;
}
- (double)outlineView:(NSOutlineView *)ov heightOfRowByItem:(id)item {
    if (CV_OFF(ov)) return ZKOrig(double, ov, item);   // the panel's first pass, before the window: sp_views_adopt asks again
    lv_fonts(self);
    double h = ZKOrig(double, ov, item);
    if ([self respondsToSelector:@selector(outlineView:isGroupItem:)] && [(id<NSOutlineViewDelegate>)self outlineView:ov isGroupItem:item]) return kHeader;
    return h == kFinderRow ? kListRow : h;
}
@end

static NSView *lv_list(NSView *v) {
    for (; v; v = v.superview) if ([v isKindOfClass:NSScrollView.class]) return lv_is(((NSScrollView *)v).documentView, "TListView") ? ((NSScrollView *)v).documentView : nil;
    return nil;
}

@interface TPS_TListView : NSOutlineView @end
@implementation TPS_TListView
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window || CV_OFF(self)) return;
    if (self.style != NSTableViewStylePlain) self.style = NSTableViewStylePlain;           // no Sequoia inset pills
    if (self.enclosingScrollView) [TPSCarousel adoptLegacyScrollers:self.enclosingScrollView];
}
- (NSRect)frameOfOutlineCellAtRow:(NSInteger)row {            // SL: centred 13.5 left of the row's icon (Finder's name cell starts at it)
    static BOOL busy;
    NSRect f = ZKOrig(NSRect, row);
    NSUInteger oc = [self.tableColumns indexOfObject:self.outlineTableColumn];
    if (busy || NSWidth(f) <= 0 || oc == NSNotFound || CV_OFF(self)) return f;
    if (cv_service) return NSZeroRect;                // the panel: SL's save mode shows none (-[NSSavePanel _restoreDefaultSettingsForSaveMode] 0x4de81e)
    busy = YES;
    NSRect cell = [self frameOfCellAtColumn:oc row:row];
    busy = NO;
    return NSMakeRect(NSMinX(cell) - 20, NSMinY([self rectOfRow:row]), 13, 17);
}
- (NSView *)makeViewWithIdentifier:(NSUserInterfaceItemIdentifier)ident owner:(id)owner {
    if (![ident isEqualToString:NSOutlineViewDisclosureButtonKey] || CV_OFF(self)) return ZKOrig(NSView *, ident, owner);
    TPSDisclosureButton *b = [[TPSDisclosureButton alloc] initWithFrame:NSMakeRect(0, 0, 13, 17)];
    b.identifier = ident; b.bordered = NO; b.title = @""; b.imagePosition = NSNoImage;
    [b setButtonType:NSButtonTypeOnOff];
    b.target = self; b.action = NSSelectorFromString(@"_outlineControlClicked:");
    return b;
}
- (void)_outlineControlClicked:(id)sender {
    ZKOrig(void, sender);
    if (![sender isKindOfClass:TPSDisclosureButton.class]) return;
    NSInteger row = [self rowForView:sender];
    if (row >= 0) [(TPSDisclosureButton *)sender animateToggleTo:[self isItemExpanded:[self itemAtRow:row]]];
}
@end

static void lv_band(NSTableRowView *rv) {
    [(rv.isEmphasized ? lv_rgb(0x3875d7) : lv_rgb(0xd4d4d4)) setFill];
    CGFloat h = MIN(kListBand, NSHeight(rv.bounds));
    NSRectFill(NSMakeRect(0, rv.isFlipped ? 0 : NSHeight(rv.bounds) - h, NSWidth(rv.bounds), h));
}
// ---- labels (SL TListView -drawRow:clipRect: 0x1000845db): CoreUI's StyledRects Label capsule from 4 + the row's indent to
// the last visible column's end, the row's height less 1; selected, a 17-pt disc there instead, behind the triangle. One label
// per item as SL: the newest colour tag (Finder's -setTags: vector is tag order, ≤ 3 colours) ----

static char kLvLabel;
static NSInteger lv_row_label(NSTableRowView *rv) {
    for (NSView *c in rv.subviews) if (lv_is(c, "TListNameCellView")) return [objc_getAssociatedObject(c, &kLvLabel) integerValue];
    return 0;
}
static void lv_note_label(NSView *cell, const void *tags) {   // -setTags:'s libc++ vector<int>: begin, end
    const int *const *v = tags;
    int label = v && v[1] > v[0] ? v[1][-1] : 0;
    objc_setAssociatedObject(cell, &kLvLabel, label > 0 && label < 8 ? @(label) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([cell.superview isKindOfClass:NSTableRowView.class]) { cell.superview.needsDisplay = YES; cell.superview.needsLayout = YES; }
}
static void lv_draw_label(NSView *v, NSRect r, NSInteger label, CGFloat radius) {   // SL 0x1000de339: floor origin, ceil size; v nil = an unflipped context
    static NSAppearance *aqua;
    SEL s = NSSelectorFromString(@"_drawInRect:context:options:");
    if (!aqua) aqua = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    if (![aqua respondsToSelector:s]) return;
    r = NSMakeRect(floor(NSMinX(r)), floor(NSMinY(r)), ceil(NSWidth(r)), ceil(NSHeight(r)));
    NSDictionary *o = @{@"widget": @"StyledRects", @"kCUIVariantKey": @"kCUIVariantStyledRectsLabel", @"value": @(label), @"state": @"normal",
                        @"Rectangles": @[@(NSMinX(r)), @(NSMinY(r)), @(NSWidth(r)), @(NSHeight(r))], @"CurveRadius": @(radius), @"is.flipped": @(v.isFlipped)};
    ((void (*)(id, SEL, NSRect, CGContextRef, id))objc_msgSend)(aqua, s, r, NSGraphicsContext.currentContext.CGContext, o);
}
static void lv_row_label_draw(NSTableRowView *rv, BOOL disc) {
    NSInteger label = lv_row_label(rv);
    NSOutlineView *ov = (NSOutlineView *)rv.superview;
    NSInteger row = label > 0 && label < 8 && lv_is(ov, "TListView") ? [ov rowForView:rv] : -1;
    if (row < 0) return;
    NSRect rr = [ov rectOfRow:row];
    if (cv_service) {                                 // the panel: SL -[NSTableView(NSNavTableView) labelRectOfRow:] 0x707c82 in save mode (no outline cell)
        NSRect r = disc ? NSMakeRect(NSMinX(rr) + 1, NSMinY(rr) + floor((NSHeight(rr) - 12) / 2), 12, 12) : NSMakeRect(NSMinX(rr) + 4, NSMinY(rr), NSWidth(rr) - 8, NSHeight(rr) - 1);
        return lv_draw_label(rv, [rv convertRect:r fromView:ov], label, NSHeight(r) / 2);
    }
    NSUInteger oc = [ov.tableColumns indexOfObject:ov.outlineTableColumn];             // SL: 4 + level x indent = 8.5 left of the triangle's centre,
    CGFloat x = oc != NSNotFound ? NSMinX([ov frameOfCellAtColumn:oc row:row]) - 22      // which TPS puts 13.5 left of the name cell (frameOfOutlineCellAtRow:)
                                 : NSMinX(rr) + [ov levelForRow:row] * ov.indentationPerLevel + 4, h = NSHeight(rr) - 1, d = MIN(h, 17), end = x;
    for (NSInteger c = ov.numberOfColumns - 1; c >= 0; c--) if (!ov.tableColumns[c].hidden) { end = NSMaxX([ov rectOfColumn:c]); break; }
    NSRect r = disc ? NSMakeRect(x, NSMinY(rr) + (h - d) / 2, d, d) : NSMakeRect(x, NSMinY(rr), end - x, h);
    lv_draw_label(rv, [rv convertRect:r fromView:ov], label, ceil(NSHeight(r)) / 2);
}

@interface TPS_TListRowView : NSTableRowView @end
@implementation TPS_TListRowView
- (void)drawBackgroundInRect:(NSRect)r { ZKOrig(void, r); if (!self.selected) lv_row_label_draw(self, NO); }
- (void)drawSelectionInRect:(NSRect)r { lv_band(self); lv_row_label_draw(self, YES); }
- (void)didAddSubview:(NSView *)v { ZKOrig(void, v); if (lv_is(v, "TListNameCellView")) self.needsDisplay = YES; }   // a reused row's label
@end

// a label runs to the last column's end, but a column's width or visibility changing (a header drag, Finder's own sizing, autoresizing,
// View Options) leaves the rows' frames alone, so AppKit redraws none of them and posts no notification for most: every path is setWidth:/setHidden:
static void lv_relabel(NSTableView *t) {
    static Class cf;
    if (!cf) cf = NSClassFromString(@"_TtC11TenPointSix10TPSOutline");   // Cover Flow's list
    BOOL list = lv_is(t, "TListView");
    if (list || (cf && [t isKindOfClass:cf])) [t enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) { if (!list || lv_row_label(rv)) rv.needsDisplay = YES; }];
}
@interface TPS_NSTableColumn_list : NSTableColumn @end
@implementation TPS_NSTableColumn_list
- (void)setWidth:(CGFloat)w { CGFloat o = self.width; ZKOrig(void, w); if (self.width != o) lv_relabel(self.tableView); }
- (void)setHidden:(BOOL)h { BOOL o = self.isHidden; ZKOrig(void, h); if (self.isHidden != o) lv_relabel(self.tableView); }
@end

@interface TPSListHeaderBack : NSView @end
@implementation TPSListHeaderBack
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {
    NSArray *names = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    for (NSString *n in names) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window) for (NSString *n in names) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:n object:self.window];
}
- (void)refresh { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty {
    BOOL active = lv_active(self.window);
    CGFloat end = 0;
    for (NSView *c in self.superview.subviews) {
        if (!lv_is(c, "TListHeaderCellView") || c.hidden || NSWidth(c.frame) <= 0) continue;
        NSRect f = [self convertRect:c.bounds fromView:c];
        sl_header_cell(NSMakeRect(NSMinX(f), -1, NSWidth(f), 17), !lv_bool(c, @"sortTriangleHidden"), lv_bool(c, @"sortAscending"), active, lv_bool(c, @"pressed"));
        end = MAX(end, NSMaxX(f));
    }
    if (end < NSWidth(self.bounds)) [TPSCarousel drawHeaderCell:NSMakeRect(end, -1, NSWidth(self.bounds) - end, 17) piece:@"clear" arrow:nil];
}
@end

static void lv_header_redraw(NSView *cell) {
    for (NSView *v in cell.superview.subviews) if ([v isKindOfClass:TPSListHeaderBack.class]) v.needsDisplay = YES;
}

// which column a header cell heads: the outline's own (names, 48 in) or one whose rows are sizes (right-aligned)
static NSInteger lv_column(NSView *cell, NSOutlineView **outline) {
    NSOutlineView *ov = (NSOutlineView *)lv_list(cell);
    if (outline) *outline = ov;
    if (!ov) return -1;
    NSRect f = [ov convertRect:cell.bounds fromView:cell];
    return [ov columnAtPoint:NSMakePoint(NSMidX(f), MAX(0, NSMinY(ov.visibleRect)) + 1)];   // the panel's clip starts 152 above the table (top inset)
}
static BOOL lv_size_column(NSOutlineView *ov, NSInteger col) {
    if (!ov || col < 0) return NO;
    NSRange rows = [ov rowsInRect:ov.visibleRect];
    for (NSUInteger r = rows.location; r < NSMaxRange(rows); r++) {
        NSView *v = [ov viewAtColumn:col row:r makeIfNecessary:NO];
        if (v) return lv_is(v, "TListSizeCellView");
    }
    return NO;
}

static void lv_style_header_cell(NSView *cell) {
    NSOutlineView *ov = nil;
    NSInteger col = lv_column(cell, &ov);
    BOOL name = ov && col >= 0 && col == (NSInteger)[ov.tableColumns indexOfObject:ov.outlineTableColumn], size = lv_size_column(ov, col);
    for (NSView *v in cell.subviews) {
        if ([v isKindOfClass:NSTextField.class]) {
            NSTextField *t = (NSTextField *)v;
            if (![t.font.fontName isEqualToString:@"LucidaGrande"] || t.font.pointSize != 11) t.font = lv_font(11);
            if (![t.textColor isEqual:NSColor.blackColor]) t.textColor = NSColor.blackColor;
            NSTextAlignment a = size ? NSTextAlignmentRight : NSTextAlignmentLeft;
            if (t.alignment != a) t.alignment = a;
            lv_place(t, cell, kHeaderCaps, name ? kHeaderNameX - (cv_service ? ov.indentationPerLevel : 0) : size ? 0 : kHeaderX, size ? kHeaderSizeRight : 0);   // the panel: its names moved left (TPS_FI_TListView_sp)
        } else if ((lv_is(v, "TUpdateLayerView") || v == lv_kv(cell, @"sortTriangleView")) && v.alphaValue > 0) v.alphaValue = 0;   // SL's art has both
    }
    lv_header_redraw(cell);
}

@interface TPS_TListHeaderCellView : NSTableCellView @end
@implementation TPS_TListHeaderCellView
- (void)layout { ZKOrig(void); lv_style_header_cell(self); }
- (void)updateLayer { ZKOrig(void); self.layer.backgroundColor = nil; }   // pressed/drag fills: SL's art says it
- (void)setPressed:(BOOL)p { ZKOrig(void, p); lv_header_redraw(self); }
- (void)setSortAscending:(BOOL)a { ZKOrig(void, a); lv_header_redraw(self); }
- (void)setSortTriangleHidden:(BOOL)h { ZKOrig(void, h); lv_header_redraw(self); }
@end

@interface TPS_TListHeaderRowView : NSTableRowView @end
@implementation TPS_TListHeaderRowView
- (void)layout {
    ZKOrig(void);
    TPSListHeaderBack *bg = nil;
    for (NSView *v in self.subviews) {
        if ([v isKindOfClass:TPSListHeaderBack.class]) bg = (TPSListHeaderBack *)v;
        else if (lv_is(v, "NSBannerView") && v.alphaValue > 0) v.alphaValue = 0;          // Sequoia's vibrant strip
    }
    if (!bg) {
        bg = [[TPSListHeaderBack alloc] initWithFrame:self.bounds];
        [self addSubview:bg positioned:NSWindowBelow relativeTo:nil];
    }
    if (!NSEqualRects(bg.frame, self.bounds)) bg.frame = self.bounds;
    bg.needsDisplay = YES;
    for (NSView *v in self.subviews) if (lv_is(v, "TListHeaderCellView") && !v.hidden) lv_style_header_cell(v);
}
@end

@interface TPS_TListBaseCellView : NSTableCellView @end
@implementation TPS_TListBaseCellView
- (void)setTitleFont:(NSFont *)f { ZKOrig(void, lv_sl_font(f)); }
@end
@interface TPS_TListTextField : NSTextField @end
@implementation TPS_TListTextField
- (void)setFont:(NSFont *)f { ZKOrig(void, lv_sl_font(f)); }
@end

static NSTextField *lv_title(NSView *cell) { id t = lv_kv(cell, @"titleTextField"); return [t isKindOfClass:NSTextField.class] ? t : nil; }

@interface TPS_TListNameCellView : NSTableCellView @end
@implementation TPS_TListNameCellView
- (void)layout {
    ZKOrig(void);
    NSView *icon = lv_kv(self, @"iconImageView");
    if ([icon isKindOfClass:NSView.class] && NSWidth(icon.frame) == 16) {
        NSRect r = NSMakeRect(NSMinX(icon.frame), self.isFlipped ? 2 : NSHeight(self.bounds) - 2 - 16, 16, 16);
        if (!NSEqualRects(icon.frame, r)) icon.frame = r;
    }
    NSView *dots = lv_kv(self, @"tagsImageView");
    if ([dots isKindOfClass:NSView.class] && dots.alphaValue > 0 && lv_list(self)) dots.alphaValue = 0;   // SL: the row's label, no tag dots
    NSTextField *t = lv_title(self);
    lv_place(t, self, kRowCaps, kNameX, MAX(2, tps_badge_room(self, t, kNameX)));
    lv_apply(self);                                      // now that the cell is in its table: SL's open folder, or back to Finder's icon
}
- (void)setTags:(const void *)tags { ZKOrig(void, tags); lv_note_label(self, tags); }
@end

@interface TPS_TListCellView : NSTableCellView @end
@implementation TPS_TListCellView
- (void)layout {
    ZKOrig(void);
    NSTextField *t = lv_title(self);
    if (cv_service && t && lv_sl_font(t.font) != t.font) t.font = lv_sl_font(t.font);   // the panel's dates come in FinderKit's own 13 pt
    lv_place(t, self, kRowCaps, kListTextX, 2);
}
@end

@interface TPS_TListSizeCellView : NSTableCellView @end
@implementation TPS_TListSizeCellView
- (void)layout {
    ZKOrig(void);
    NSTextField *t = lv_title(self);
    if (t.alignment != NSTextAlignmentRight) t.alignment = NSTextAlignmentRight;
    lv_place(t, self, kRowCaps, 0, kSizeRight);
}
@end

@interface TPSListCorner : NSView @end
@implementation TPSListCorner
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { [TPSCarousel drawHeaderCell:NSMakeRect(0, -1, NSWidth(self.bounds), 17) piece:@"clear" arrow:nil]; }
@end

static void lv_icon_scrollers(NSScrollView *sv) {           // icon view too: SL's scrollers (browser windows; the desktop keeps none)
    if ((cv_service || [tb_kind(sv.window) isEqualToString:@"unified"]) && lv_is(sv.documentView, "TIconCollectionView")) [TPSCarousel adoptLegacyScrollers:sv];   // the service: only Finder's panel's (sp_views)
}
// Finder sizes the grid for overlay scrollers (the scroll view's full width): under SL's it'd run a scroller's width past the clip -
// a horizontal scroller, then a vertical with nothing to scroll. A width at most one scroller past the clip is the clip's.
static NSSize lv_icon_width(NSView *doc, NSSize s) {
    NSClipView *clip = [doc.superview isKindOfClass:NSClipView.class] ? (NSClipView *)doc.superview : nil;
    NSScrollView *sv = (NSScrollView *)clip.superview;
    if (![sv isKindOfClass:NSScrollView.class] || sv.scrollerStyle != NSScrollerStyleLegacy || ![sv.verticalScroller isKindOfClass:NSClassFromString(@"TenPointSix.TPSLegacyScroller")]) return s;
    CGFloat cw = NSWidth(clip.bounds), sw = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
    if (s.width > cw && s.width <= cw + sw + 0.5) s.width = cw;
    return s;
}
// ── Grid-view selection ───────────────────────────────────────────────────────────────────────────
// SL draws two flat shapes: a grey plate behind the icon and a blue capsule behind the name. Sequoia
// already builds both (TIconSelectionView below the icon, TTitleBubbleView behind the text) and its
// plate geometry is ALREADY SL's rule - +selectionPaddingForIconSize: and -_cornerRadius are both
// iconSize/16 - so only the colours and the pill's shape differ. Measured off the SL VM: plate flat
// #cccccc (Sequoia: quaternaryLabelColor, #e6e6e6); pill flat #3875d7, a full capsule 15 pt tall
// (Sequoia: selectedContentBackgroundColor #0064e1 at a 1-pt radius read from an inline table with no
// accessor). The desktop and gallery subclasses override _backgroundColor themselves (black@30% + a white@30%
// rim), so the base hook deliberately leaves them alone; the desktop's geometry is fixed below (Desktop selection).
@protocol TPSBubble
- (BOOL)showBubble;
- (BOOL)_isActive;
- (BOOL)isDimmed;
- (BOOL)isDragItem;
- (NSRect)bubbleFrame;
- (NSRect)titleFrame;                                                                    // pure once the metrics are calculated
- (NSAttributedString *)attrString;
@end
@protocol TPSIconView
- (NSView *)titleBubbleView;                                                             // plain ivar getters; never -titleFrame/-titleBubbleFrame (they lay out)
- (BOOL)isTitleOnBottom;
@end
@protocol TPSDeskIcon                                                                    // TDesktopIconView's synthesized properties
- (NSUInteger)iconSize;
- (NSUInteger)titleSize;
- (double)gridSpacing;
@end

@interface TPS_TIconSelectionView : NSView @end
@implementation TPS_TIconSelectionView
- (NSColor *)_backgroundColor { return lv_rgb(0xcccccc); }
@end

// SL's pill is the name + 8 a side (ceil(advance) + 16) by the text line; Finder sizes this label view to the name + 3. Never
// widen the VIEW: its frame and its text box come from different places, and all three tries cost every name a
// character - inflating the rect at -layoutTitleBubbleView: (frame grew, text box didn't), setIncludeShadowPadding:
// (the padding comes out of the text box), inflating -idealSize (cached in _idealSize, text laid out against
// -maxSize/-frame); -setMaxSize: is only an upper bound. So the capsule is a plain CALayer in TIconView's own layer,
// under this view (gv_cap_sync): placed from this view's bounds convertRect:'d into TIconView after layout (no Finder
// rect accessor: their spaces bit us), driven by the setters Finder's bindings land on, never written back. This view
// still draws its own pill in the same opaque fill - invisible inside the capsule, and what drag images show (they
// cacheDisplayInRect: this view alone; a sibling layer never gets in).
static BOOL gv_no_bubble;                                                                // set only while Finder's own drawRect: runs
static const char kGvCap;                                                                // TIconView -> its capsule layer

static BOOL gv_win(NSView *v) { static Class k; if (!k) k = objc_getClass(cv_service ? "FI_TIconView" : "TIconView"); return v && [v class] == k && !CV_OFF(v); }   // exact; -class sees through the bindings' KVO isa swizzle
static void sp_icon_adopt(NSView *iv);
// SL: #3875d7 focused (Finder's rule: active or a drag item), #cccccc not. Dimmed: Finder's 0.66 pre-composited on white, opaque so the bubble's own pill stays invisible
static NSColor *gv_fill(id<TPSBubble> b) {
    BOOL on = [b _isActive] || [b isDragItem];
    return lv_rgb([b isDimmed] ? (on ? 0x7ca4e5 : 0xdddddd) : (on ? 0x3875d7 : 0xcccccc));
}
static const char kGvLab, kGvLabel, kGvLate;                                             // TIconView -> its label layer, its label (the newest colour tag), tags taken ungated
static NSInteger gv_label(NSView *iv) { return [objc_getAssociatedObject(iv, &kGvLabel) integerValue]; }
static int gv_tag_label(const void *tags) { const int *const *v = tags; int l = v && v[1] > v[0] ? v[1][-1] : 0; return l > 0 && l < 8 ? l : 0; }   // the node's libc++ vector<int>
static BOOL gv_late;                                                                     // set while viewDidMoveToWindow re-sends the empty vector
static CALayer *gv_layer(NSView *iv, const char *key, CGFloat z) {
    CALayer *l = objc_getAssociatedObject(iv, key);
    if (!l) {
        l = [CALayer layer];
        l.zPosition = z;                                                                 // under the bubble whatever order AppKit re-sorts to
        l.actions = @{@"position": NSNull.null, @"bounds": NSNull.null, @"hidden": NSNull.null, @"backgroundColor": NSNull.null, @"cornerRadius": NSNull.null, @"contents": NSNull.null};
        objc_setAssociatedObject(iv, key, l, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (l.superlayer != iv.layer) [iv.layer insertSublayer:l atIndex:0];
    return l;
}
// the selection capsule, TIconView space (flipped, bounds at 0,0). Labelled (SL -[TIconViewCell constructTitleImage] 0x1001e72d8, VM pixels):
// *lab = the label's capsule, 1 taller (and 1 left); the selection then sits inside its 3-pt ring, half a point right
static NSRect gv_cap_rect(NSView *iv, NSView *b, BOOL *one, NSRect *lab) {
    NSRect bf = [iv convertRect:b.bounds fromView:b];
    BOOL o = NSHeight(bf) <= 20;
    CGFloat W = NSWidth(iv.bounds), w = NSWidth(bf) + 10;                                // the bubble is the text + 3 a side
    id a = [(id<TPSBubble>)b attrString];
    if (o && [a isKindOfClass:NSAttributedString.class]) w = MIN(w, ceil([(NSAttributedString *)a size].width) + 16);
    w = MIN(MAX(w, NSWidth(bf)), W);                                                     // covers the bubble's own pill; never past the cell
    CGFloat x = MAX(0, MIN(NSMinX(bf) + round((NSWidth(bf) - w) / 2), W - w));
    NSRect c = NSMakeRect(x, NSMinY(bf) + 1, w, NSHeight(bf) - 2);                       // the text lines: Finder's view is them + 1 a side at 12-14 pt (15 at 12, as SL); its per-size offsets @0x100868408 skew 10/11/15/16
    if (one) *one = o;
    if (lab) *lab = NSZeroRect;
    if (!gv_label(iv)) return c;
    NSRect l = NSMakeRect(NSMinX(c) - 1, NSMinY(c) - 1, NSWidth(c), NSHeight(c) + 1);
    if (lab) *lab = l;
    return NSOffsetRect(NSInsetRect(l, 3, 3), 0.5, 0);
}
static void gv_cap_sync(NSView *iv) {
    if (!gv_win(iv)) return;
    if (cv_service) sp_icon_adopt(iv);
    NSView *b = [(id<TPSIconView>)iv titleBubbleView];
    id<TPSBubble> me = (id)b;
    CALayer *cap = objc_getAssociatedObject(iv, &kGvCap), *lab = objc_getAssociatedObject(iv, &kGvLab);
    NSInteger label = gv_label(iv);
    BOOL on = iv.layer && b.superview == iv && !b.hidden && [(id<TPSIconView>)iv isTitleOnBottom] && !NSIsEmptyRect(b.frame), sel = on && [me showBubble];
    if (!on || !label) lab.hidden = YES;
    if (!sel) cap.hidden = YES;
    if (!sel && !(on && label)) return;
    BOOL one;
    NSRect l, c = gv_cap_rect(iv, b, &one, &l);
    if (label) {                                                                         // SL's label art: CoreUI's StyledRects Label, as list view's
        lab = gv_layer(iv, &kGvLab, -2);
        lab.frame = [iv convertRectToLayer:l];
        CGFloat rad = one ? NSHeight(l) / 2 : MIN(8, NSHeight(l) / 2), sc = iv.window.backingScaleFactor ?: 2;
        NSString *key = [NSString stringWithFormat:@"%ld %@ %g %g", (long)label, NSStringFromSize(l.size), rad, sc];
        if (![[lab valueForKey:@"tpsKey"] isEqual:key]) {
            CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGContextRef c = CGBitmapContextCreate(NULL, (size_t)ceil(NSWidth(l) * sc), (size_t)ceil(NSHeight(l) * sc), 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            CGColorSpaceRelease(cs);
            if (c) {
                CGContextScaleCTM(c, sc, sc);
                [NSGraphicsContext saveGraphicsState];
                NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
                lv_draw_label(nil, NSMakeRect(0, 0, NSWidth(l), NSHeight(l)), label, rad);
                [NSGraphicsContext restoreGraphicsState];
                CGImageRef im = CGBitmapContextCreateImage(c);
                CGContextRelease(c);
                lab.contents = CFBridgingRelease(im);
                lab.contentsScale = sc;
                [lab setValue:key forKey:@"tpsKey"];
            }
        }
        lab.hidden = NO;
    }
    if (sel) {
        cap = gv_layer(iv, &kGvCap, -1);
        cap.frame = [iv convertRectToLayer:c];
        cap.cornerRadius = one ? NSHeight(c) / 2 : MIN(8, NSHeight(c) / 2);
        cap.backgroundColor = gv_fill(me).CGColor;
        cap.hidden = NO;
    }
    static int n; if (n < 8) { n++; lv_log([NSString stringWithFormat:@"grid cap: bubble %@ cell %.0f -> %@ label %ld %@ active %d dimmed %d", NSStringFromRect([iv convertRect:b.bounds fromView:b]), NSWidth(iv.bounds), NSStringFromRect(c), (long)label, NSStringFromRect(l), [me _isActive], [me isDimmed]]); }   // remove once confirmed live
}

@interface TPS_TIconView : NSView @end
@implementation TPS_TIconView
- (void)layoutTitleBubbleView:(const NSRect *)r { ZKOrig(void, r); gv_cap_sync(self); }   // the one place Finder frames/adds/removes the bubble; read only
- (void)viewDidMoveToWindow {                                                            // the panel: tags taken before the window, redone before its first layout there
    ZKOrig(void);
    NSNumber *late = objc_getAssociatedObject(self, &kGvLate);
    if (!late || !gv_win(self)) return;
    objc_setAssociatedObject(self, &kGvLabel, late.integerValue ? late : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    const void *none[3] = {0};
    gv_late = YES;
    [self setTagColorIndexes:none];                                                      // clears kGvLate
    gv_late = NO;
}
// the node's libc++ vector<int>. Finder's -updateTitleFieldAttributes prepends a clear placeholder for its dots (10 + 5 a dot more, + 6)
// to the title and hands the bubble this vector to draw them in it: emptied here, SL's label has neither dots nor their room
- (void)setTagColorIndexes:(const void *)tags {
    if (!gv_win(self)) {                                                                 // the panel's items can take them before they are in its window (a view switch)
        const int *const *v = tags;
        if (cv_service) objc_setAssociatedObject(self, &kGvLate, v && v[1] > v[0] ? @(gv_tag_label(tags)) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return ZKOrig(void, tags);
    }
    if (!gv_late) objc_setAssociatedObject(self, &kGvLabel, gv_tag_label(tags) ? @(gv_tag_label(tags)) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (cv_service) objc_setAssociatedObject(self, &kGvLate, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    const void *none[3] = {0};
    ZKOrig(void, none);
    gv_cap_sync(self);
}
@end

// ── Desktop selection ─────────────────────────────────────────────────────────────────────────────
// SL Finder's TDesktopIcon, read off its binary and checked on the SL VM. Plate: fill inset t at radius e - t/2 in black@30%, then a
// t-wide white@30% ring stroked at t/2, radius e (e = size/16, t = min(e, 2)); Finder's layer lays its border over a full fill at
// radius e instead. Label: SL's path builder (0x1000d4c20, 0x1000f954a/0x1000ea4f6, flush-left 0x1000f921c/0x1000f8efa) on Finder's own line frames, its 1-pt
// black@30% shadow under it, #3875d7 / #d0d0d0. All of it fits inside the bubble (the text shadow pads 8 pt a side, 10 under), so
// it is drawn there, behind Finder's text: drag images (cacheDisplayInRect: of the bubble) get it too.
static BOOL ds_win(NSView *v) { static Class k; if (!k) k = objc_getClass("TDesktopIconView"); return v && [v class] == k; }

typedef struct {                                                                         // Finder's TDesktopTitleMetrics, TTitleBubbleView._textMetrics
    __unsafe_unretained id ts, lm, tc, tlm, tts, ttc;
    unsigned long long maxLines; double maxWidth;
    CGRect used, avail, ideal;
    CGRect *lines, *linesEnd, *linesCap;
    NSRange *glyphs, *glyphsEnd, *glyphsCap, *chars, *charsEnd, *charsCap;
    double centeredInset, alignedInset;
    bool truncating, needsCalc;
} ds_tm;
_Static_assert(offsetof(ds_tm, lines) == 0xa0 && offsetof(ds_tm, truncating) == 0xf8, "TDesktopTitleMetrics");

#define DS_RECT "{CGRect=\"origin\"{CGPoint=\"x\"d\"y\"d}\"size\"{CGSize=\"width\"d\"height\"d}}"
static const ds_tm *ds_metrics(NSView *b) {                                              // only while the ivar's encoding is the layout ds_tm mirrors
    static ptrdiff_t off = -2;
    if (off == -2) {
        static const char head[] = "{TDesktopTitleMetrics=\"fTextStorage\"@\"NSTextStorage\"\"fLayoutManager\"@\"TDesktopTitleLayoutManager\"\"fTextContainer\"@\"NSTextContainer\""
            "\"fTruncatedLayoutManager\"@\"TDesktopTitleLayoutManager\"\"fTruncatedTextStorage\"@\"NSTextStorage\"\"fTruncatedTextContainer\"@\"NSTextContainer\""
            "\"fMaxLines\"Q\"fMaxTextWidth\"d\"fUsedTextFrame\"" DS_RECT "\"fAvailableTextFrame\"" DS_RECT "\"fIdealTextFrame\"" DS_RECT "\"fLineFrames\"{vector<CGRect",
            mid[] = "\"fLineGlyphRanges\"{vector<_NSRange", mid2[] = "\"fLineCharRanges\"{vector<_NSRange",
            tail[] = "\"fCenteredHorizontalInset\"d\"fAlignedHorizontalInset\"d\"fIsTruncatingLastLine\"B\"fNeedsCalculation\"B}";
        Ivar iv = class_getInstanceVariable(objc_getClass("TTitleBubbleView"), "_textMetrics");
        const char *t = iv ? ivar_getTypeEncoding(iv) : NULL, *g = t ? strstr(t, mid) : NULL;
        size_t n = t ? strlen(t) : 0;
        BOOL ok = t && !strncmp(t, head, sizeof head - 1) && g && strstr(g, mid2) && n >= sizeof tail && !strcmp(t + n - (sizeof tail - 1), tail);
        off = ok ? ivar_getOffset(iv) : -1;
        lv_log([NSString stringWithFormat:@"desk label: _textMetrics %@", ok ? @"OK" : [NSString stringWithFormat:@"REFUSED %s", t ?: "(no ivar)"]]);
    }
    return off < 0 ? NULL : (const ds_tm *)((const char *)(__bridge const void *)b + off);
}

// SL's line rects, bubble space: where Finder drew each line (its frames; the truncated line from its own layout), the first measured
// with its trailing space as SL's are (Finder trims it)
static int ds_lines(NSView *b, const ds_tm *m, BOOL bottom, CGRect *l, int cap) {
    int n = (int)(m->linesEnd - m->lines);
    if (n < 1 || n > cap || m->needsCalc) return 0;
    NSRect tf = [(id<TPSBubble>)b titleFrame];
    for (int i = 0; i < n; i++) {
        CGRect f = m->lines[i];
        l[i] = CGRectMake(NSMinX(tf) + f.origin.x - m->avail.origin.x, NSMinY(tf) + f.origin.y - m->avail.origin.y, f.size.width, f.size.height);
        if (i == n - 1 && m->truncating && m->tlm && m->ttc) {                          // its frame spans the width; the text is drawn at its origin
            NSRect u = [m->tlm usedRectForTextContainer:m->ttc];
            if (!NSIsEmptyRect(u)) { l[i].origin.x = f.origin.x + NSMinX(u); l[i].size.width = NSWidth(u); }
        }
    }
    if (n == 2 && m->lm && m->glyphsEnd > m->glyphs) {                                  // the space at its advance: a label shrunk to its text clips it
        CGFloat w = NSWidth([m->lm lineFragmentUsedRectForGlyphAtIndex:m->glyphs[0].location effectiveRange:NULL]);
        if (m->ts && m->charsEnd > m->chars) w = MAX(w, [[m->ts attributedSubstringFromRange:m->chars[0]] size].width);
        if (w > l[0].size.width) { if (bottom) l[0].origin.x -= (w - l[0].size.width) / 2; l[0].size.width = w; }
    }
    for (int i = 0; i < n; i++) {                                                        // SL rounds them before its path (0x10001808e in 0x1000c94b4)
        CGFloat x = round(l[i].origin.x), y = round(l[i].origin.y);
        l[i] = CGRectMake(x, y, round(CGRectGetMaxX(l[i]) - x), round(CGRectGetMaxY(l[i]) - y));
    }
    return n;
}

static void ds_arc(CGMutablePathRef p, CGFloat x, CGFloat y, CGFloat r, CGFloat q0, CGFloat q1, bool cw) { CGPathAddArc(p, NULL, x, y, r, q0 * M_PI_2, q1 * M_PI_2, cw); }   // quarter turns, y down
// SL's label path (flipped): one rounded rect over the lines, or (two lines >= 3R apart, R = line/2 + 1) a capsule-ended band for the
// wider line, the narrower's corners at R, joined by fillets of R/2; centred under the icon, flush-left beside it (0x1000f921c, 0x1000f8efa).
static CGPathRef ds_path(const CGRect *l, int n, CGFloat m, BOOL bottom) {
    CGRect u = l[0];
    for (int i = 1; i < n; i++) u = CGRectUnion(u, l[i]);
    BOOL two = n == 2 && l[0].size.height == l[1].size.height;
    CGFloat R = two ? l[1].size.height / 2 + 1 : u.size.height / n / 2, h = R / 2, d = floor(R - m);
    CGMutablePathRef p = CGPathCreateMutable();
    if (!two || fabs(l[1].size.width - l[0].size.width) < 3 * R) {
        CGRect r = CGRectInset(u, d - R, 0);                                             // arcs of R on CGRectInset(u, floor(R - m), R)
        CGFloat k = MIN(R, MIN(r.size.width, r.size.height) / 2);                        // a 1-letter name at 16 pt
        CGPathAddRoundedRect(p, NULL, r, k, k);
        return p;
    }
    BOOL second = l[1].size.width > l[0].size.width;
    if (!bottom) {                                                                       // flush-left: both bands keyed to the second line's bottom or the first's top (0x1000f8b22)
        CGRect U = CGRectInset(u, m, 0), b = l[1], a = l[0];
        if (second) { U.origin.y += 1; b.size.width -= 2 * m; a.size.width -= 2 * m; } else { b.size.width -= m; a.size.width -= round(2.5 * m); }
        b = CGRectInset(b, 0, -1); a = CGRectInset(a, 0, -1);
        CGFloat dx = U.origin.x - (second ? b : a).origin.x, dy = second ? CGRectGetMaxY(U) - CGRectGetMaxY(b) : U.origin.y - a.origin.y;
        b = CGRectInset(CGRectOffset(b, dx, dy), -5, 0); a = CGRectInset(CGRectOffset(a, dx, dy), -5, 0);
        ds_arc(p, b.origin.x + h, CGRectGetMidY(b), R, 1, 2, false);
        ds_arc(p, a.origin.x + h, CGRectGetMidY(a), R, 2, 3, false);
        if (second) {
            ds_arc(p, CGRectGetMaxX(a) - h, CGRectGetMidY(a), R, 3, 4, false);
            ds_arc(p, CGRectGetMaxX(a) + R, CGRectGetMidY(b) - R - h, h, 2, 1, true);
            ds_arc(p, CGRectGetMaxX(b) - h, CGRectGetMidY(b), R, 3, 5, false);
        } else {
            ds_arc(p, CGRectGetMaxX(a) - h, CGRectGetMidY(a), R, 3, 5, false);
            ds_arc(p, CGRectGetMaxX(b) + R, CGRectGetMaxY(a) + h, h, 3, 2, true);
            ds_arc(p, CGRectGetMaxX(b) - h, CGRectGetMidY(b), R, 0, 1, false);
        }
    } else if (second) {                                                                 // second line wider: its band holds the bottom, 2 pt into the first
        CGRect a = CGRectInset(l[1], 0, -1), b = l[0];
        b.size.height += 1;
        CGFloat dx = u.origin.x - a.origin.x, dy = CGRectGetMaxY(u) - CGRectGetMaxY(a);
        a = CGRectInset(CGRectOffset(a, dx, dy), d, 0); b = CGRectInset(CGRectOffset(b, dx, dy), d - 5, 0);
        ds_arc(p, a.origin.x, CGRectGetMidY(a), R, 1, 3, false);
        ds_arc(p, b.origin.x - R, a.origin.y - h, h, 1, 0, true);
        ds_arc(p, b.origin.x + h, b.origin.y + R, R, 2, 3, false);
        ds_arc(p, CGRectGetMaxX(b) - h, b.origin.y + R, R, 3, 4, false);
        ds_arc(p, CGRectGetMaxX(b) + R, a.origin.y - h, h, 2, 1, true);
        ds_arc(p, CGRectGetMaxX(a), CGRectGetMidY(a), R, 3, 5, false);
    } else {                                                                             // first line wider: SL shortens it by floor(m / 2) (its trailing space) first
        CGRect q = l[0], a = CGRectInset(l[1], 0, -1);
        q.size.width -= floor(m / 2);
        q = CGRectInset(q, 0, -1);
        a.size.height -= 2;
        CGFloat dx = u.origin.x - q.origin.x, dy = u.origin.y - q.origin.y;
        q = CGRectInset(CGRectOffset(q, dx, dy), d, 0); a = CGRectInset(CGRectOffset(a, dx, dy), d - 5, 0);
        ds_arc(p, a.origin.x + h, CGRectGetMidY(a), R, 1, 2, false);
        ds_arc(p, a.origin.x - R, CGRectGetMaxY(q) + h, h, 0, -1, true);
        ds_arc(p, q.origin.x, CGRectGetMidY(q), R, 1, 3, false);
        ds_arc(p, CGRectGetMaxX(q), CGRectGetMidY(q), R, 3, 5, false);
        ds_arc(p, CGRectGetMaxX(a) + R, CGRectGetMaxY(q) + h, h, 3, 2, true);
        ds_arc(p, CGRectGetMaxX(a) - h, CGRectGetMidY(a), R, 0, 1, false);
    }
    CGPathCloseSubpath(p);
    return p;
}

static void ds_label(NSView *b, const ds_tm *m) {                                       // after Finder's drawRect: under its text (destination-over)
    id<TPSBubble> me = (id)b;
    NSInteger label = gv_label(b.superview);
    BOOL bottom = [(id<TPSIconView>)b.superview isTitleOnBottom], sel = [me showBubble];
    CGRect l[4];
    int n = ds_lines(b, m, bottom, l, 4);
    if (!n) return;
    CGPathRef p = ds_path(l, n, bottom ? 9 : 5, bottom);                                 // SL's labelHorizontalMargin
    BOOL on = [me _isActive] || [me isDragItem], dim = [me isDimmed];
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(c);
    CGContextClipToRect(c, CGRectMake(-1e4, l[0].origin.y, 2e4, 2e4));                   // SL's label layer starts at the text's top
    CGContextSetBlendMode(c, kCGBlendModeDestinationOver);                               // SL's order shadow, fill, text = text, then fill, then shadow behind
    if (label) {                                                                         // SL 0x1000ea0d8: the shadow (selected), the label in the path, the selection 3 pt inside it
        CGRect r = CGPathGetBoundingBox(p);
        if (dim) CGContextSetAlpha(c, 0.66);
        CGContextBeginTransparencyLayer(c, NULL);                                        // composited behind the text as one
        CGContextSetBlendMode(c, kCGBlendModeNormal);
        if (sel && !dim) {
            CGContextTranslateCTM(c, 0, 1); CGContextAddPath(c, p); CGContextSetRGBFillColor(c, 0, 0, 0, 0.3); CGContextFillPath(c); CGContextTranslateCTM(c, 0, -1);
        }
        CGContextSaveGState(c);
        CGContextAddPath(c, p); CGContextClip(c);
        lv_draw_label(b, r, label, NSHeight(r) / n / 2);
        if (sel) {
            CGContextAddPath(c, p); CGContextSetLineWidth(c, 6); CGContextReplacePathWithStrokedPath(c);
            CGContextAddRect(c, CGRectInset(r, -10, -10)); CGContextEOClip(c);
            CGContextSetFillColorWithColor(c, lv_rgb(on ? 0x3875d7 : 0xd0d0d0).CGColor); CGContextFillRect(c, r);
        }
        CGContextRestoreGState(c);
        CGContextEndTransparencyLayer(c);
        CGContextRestoreGState(c);
        CGPathRelease(p);
        return;
    }
    CGContextAddPath(c, p);
    CGContextSetFillColorWithColor(c, [lv_rgb(on ? 0x3875d7 : 0xd0d0d0) colorWithAlphaComponent:dim ? 0.66 : 1].CGColor);
    CGContextFillPath(c);
    if (!dim) {                                                                          // Finder's dimmed bubble has no shadow; SL has no dimmed state
        CGContextTranslateCTM(c, 0, 1);
        CGContextAddPath(c, p);
        CGContextSetFillColorWithColor(c, [NSColor colorWithSRGBRed:0 green:0 blue:0 alpha:0.3].CGColor);
        CGContextFillPath(c);
    }
    CGContextRestoreGState(c);
    static int logged; if (logged < 6) { logged++; lv_log([NSString stringWithFormat:@"desk label: %d line(s) %@%@ bubble %@ on %d dim %d", n, NSStringFromRect(l[0]), n > 1 ? NSStringFromRect(l[1]) : @"", NSStringFromRect(b.bounds), on, dim]); }   // remove once confirmed live
    CGPathRelease(p);
}

// SL's label text: theme font 1000/4 (-[TDesktopIcon font] 0x1000c9425) at the text size draws Lucida Grande Bold (VM captures match it
// glyph for glyph), in TextKit's lines for that font (15 pt, baseline 12 at 12 pt); Finder's 10.2-typesetter lines are 16/13 (19/16 in
// Lucida). Named, with a marker: under the swap Finder's bold system font isEqual: it and attribute dictionaries are uniqued, so without
// one the system font stays (its CJK/emoji fallbacks wrap differently).
// A labelled item's name: theme font 3, the views font (Lucida Grande), and no halo: dark on the label (labelTextColor:, ds_ink)
static NSAttributedString *ds_text(NSAttributedString *s, BOOL label) {
    NSString *fn = label ? @"LucidaGrande" : @"LucidaGrande-Bold";
    NSFont *f = s.length ? [s attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
    NSFont *b = [f isKindOfClass:NSFont.class] ? [NSFont fontWithName:fn size:f.pointSize] : nil;
    if (!b) return s;
    NSMutableAttributedString *m = [s mutableCopy];
    NSRange all = NSMakeRange(0, m.length);
    CGFloat lh = round(b.ascender) + round(-b.descender);
    [m enumerateAttribute:NSFontAttributeName inRange:all options:0 usingBlock:^(id v, NSRange r, BOOL *stop) {
        NSFont *x = [v isKindOfClass:NSFont.class] ? [NSFont fontWithName:fn size:[(NSFont *)v pointSize]] : nil;
        if (x) [m addAttributes:@{NSFontAttributeName: x, @"TPSDeskLabel": @YES} range:r];
    }];
    if (label) [m removeAttribute:NSShadowAttributeName range:all];
    [m enumerateAttribute:NSParagraphStyleAttributeName inRange:all options:0 usingBlock:^(id v, NSRange r, BOOL *stop) {
        if (![v isKindOfClass:NSParagraphStyle.class]) return;
        NSMutableParagraphStyle *p = [v mutableCopy];
        p.minimumLineHeight = p.maximumLineHeight = lh;
        [m addAttribute:NSParagraphStyleAttributeName value:p range:r];
    }];
    return m;
}

// SL's label width (0x10002416d, -[TDesktopIcon getNameLabelLayout:labelFrame:] 0x1000c8e90): a views-font "0" per character, 4..17
// characters + 18 between the icon's width and the grid spacing's share; less 9-pt margins under the icon (an odd width rounds up
// first, 0x10001808e) or 5-pt beside it
static CGFloat ds_wrap(NSView *v) {
    id<TPSDeskIcon> d = (id)v;
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:[d titleSize]];
    if (!f) return 0;
    CGFloat cw = ceil([@"0" sizeWithAttributes:@{NSFontAttributeName: f}].width);
    int s = (int)[d iconSize], g = (int)[d gridSpacing];
    CGFloat lo = MAX(4 * cw + 18, s + 2 * (s / 16)), hi = 17 * cw + 18, w = floor((unsigned)g > 99 ? hi : lo + g * (hi - lo) / 100);
    return [(id<TPSIconView>)v isTitleOnBottom] ? w + ((long)w & 1) - 18 : w - 10;
}

// SL cuts the last line CoreText's way, equal halves round the ellipsis at the natural advances ('2026-…m.png'); Finder's truncating
// manager tightens, keeps more ('2026-1…am.png') and, its truncation escaping the system font swap, draws SF. Swapped into that
// manager's storage after the calculation, before Finder draws it.
static void ds_trunc(NSView *b, const ds_tm *m) {
    [(id<TPSBubble>)b titleFrame];
    if (!m->truncating || !m->ts || !m->tts || !m->ttc || m->charsEnd == m->chars) return;
    NSAttributedString *src = [m->ts attributedSubstringFromRange:m->charsEnd[-1]];
    NSFont *f = src.length ? [src attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
    NSFont *lf = [f isKindOfClass:NSFont.class] ? [NSFont fontWithName:@"LucidaGrande-Bold" size:f.pointSize] : nil;   // the ellipsis'
    NSString *had = [m->tts string];                                                     // Finder's copy, maybe behind its bidi isolate (0x10002fea0); ours ends otherwise
    if (!lf || ![had hasSuffix:src.string] || had.length > src.length + 4) return;
    NSMutableAttributedString *runs = [[NSMutableAttributedString alloc] initWithString:src.string];   // in its real runs: TextKit's fallbacks for what Lucida lacks
    [src enumerateAttribute:NSFontAttributeName inRange:NSMakeRange(0, src.length) options:0 usingBlock:^(id v, NSRange r, BOOL *stop) { if (v) [runs addAttribute:NSFontAttributeName value:v range:r]; }];
    CTLineRef l = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)runs);
    CTLineRef e = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:@"…" attributes:@{NSFontAttributeName: lf, @"tps": @YES}]);
    CGFloat w = [(NSTextContainer *)m->ttc size].width;
    CTLineRef t = CTLineCreateTruncatedLine(l, w, kCTLineTruncationMiddle, e);
    double tw = t ? CTLineGetTypographicBounds(t, NULL, NULL, NULL) : 0;
    NSUInteger head = 0, tail = NSNotFound;
    BOOL cut = NO, rtl = NO;
    for (id r in t ? (__bridge NSArray *)CTLineGetGlyphRuns(t) : @[]) {
        CTRunRef run = (__bridge CTRunRef)r;
        CFRange cr = CTRunGetStringRange(run);
        rtl |= (CTRunGetStatus(run) & kCTRunStatusRightToLeft) != 0;
        if (((__bridge NSDictionary *)CTRunGetAttributes(run))[@"tps"]) cut = YES;
        else if (!cut) head = (NSUInteger)(cr.location + cr.length);
        else if (tail == NSNotFound) tail = (NSUInteger)cr.location;
    }
    if (t) CFRelease(t);
    CFRelease(e); CFRelease(l);
    BOOL ok = cut && !rtl && tw <= w && head <= src.length;                              // else Finder's own truncation draws it
    static int logged; if (logged < 8) { logged++; lv_log([NSString stringWithFormat:@"desk label: cut '%@' %@ %.2f of %.0f", src.string, ok ? @"CoreText" : @"left to Finder", tw, w]); }   // remove once confirmed live
    if (!ok) return;
    if (tail == NSNotFound || tail < head) tail = src.length;
    NSMutableAttributedString *o = [[m->tts attributedSubstringFromRange:NSMakeRange(0, had.length - src.length)] mutableCopy];
    [o appendAttributedString:[src attributedSubstringFromRange:NSMakeRange(0, head)]];
    NSMutableDictionary *ea = [[src attributesAtIndex:MIN(head, src.length - 1) effectiveRange:NULL] mutableCopy];
    ea[NSFontAttributeName] = lf;
    [o appendAttributedString:[[NSAttributedString alloc] initWithString:@"…" attributes:ea]];
    [o appendAttributedString:[src attributedSubstringFromRange:NSMakeRange(tail, src.length - tail)]];
    [o enumerateAttribute:NSParagraphStyleAttributeName inRange:NSMakeRange(0, o.length) options:0 usingBlock:^(id v, NSRange r, BOOL *stop) {
        if (![v isKindOfClass:NSParagraphStyle.class]) return;
        NSMutableParagraphStyle *p = [v mutableCopy];
        p.lineBreakMode = NSLineBreakByClipping;
        [o addAttribute:NSParagraphStyleAttributeName value:p range:r];
    }];
    [m->tts setAttributedString:o];
}

static id ds_plate(CGFloat e, CGFloat t, CGFloat n, CGFloat sc) {                         // SL's plate as a 9-slice n pt square, one stretchable point in the middle
    static NSMutableDictionary *cache;
    NSString *key = [NSString stringWithFormat:@"%g %g %g", e, t, sc];
    if (cache[key]) return cache[key];
    size_t px = (size_t)lround(n * sc);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, px, px, 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return nil;
    CGContextScaleCTM(c, sc, sc);
    CGRect f = CGRectMake(0, 0, n, n);
    CGPathRef p = CGPathCreateWithRoundedRect(CGRectInset(f, t, t), e - t / 2, e - t / 2, NULL);
    CGContextAddPath(c, p); CGContextSetRGBFillColor(c, 0, 0, 0, 0.3); CGContextFillPath(c); CGPathRelease(p);
    p = CGPathCreateWithRoundedRect(CGRectInset(f, t / 2, t / 2), e, e, NULL);
    CGContextAddPath(c, p); CGContextSetRGBStrokeColor(c, 1, 1, 1, 0.3); CGContextSetLineWidth(c, t); CGContextStrokePath(c); CGPathRelease(p);
    CGImageRef im = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    if (!cache) cache = [NSMutableDictionary dictionary];
    return cache[key] = CFBridgingRelease(im);
}

@protocol TPSIconSelection
- (NSSize)iconSize;
@end
@interface TPS_TDesktopIconSelectionView : NSView @end
@implementation TPS_TDesktopIconSelectionView
- (void)updateLayer {                                                                    // Finder's: radius, border and fill from TIconSelectionView; then SL's art over them
    ZKOrig(void);
    static Class k; if (!k) k = objc_getClass("TDesktopIconSelectionView");
    NSSize is = [(id<TPSIconSelection>)self iconSize];
    CGFloat e = floor(MIN(is.width, is.height) / 16), t = MIN(e, 2), n = 2 * (ceil(e + t / 2) + 1) + 1, sc = self.window.backingScaleFactor ?: 2;
    CALayer *l = self.layer;
    if ([self class] != k || !l || e < 1) return;
    id art = ds_plate(e, t, n, sc);
    if (!art) return;
    l.backgroundColor = NULL; l.borderWidth = 0; l.cornerRadius = 0;
    l.contents = art; l.contentsScale = sc;
    l.contentsCenter = CGRectMake((n - 1) / 2 / n, (n - 1) / 2 / n, 1 / n, 1 / n);
    static int logged; if (logged < 4) { logged++; lv_log([NSString stringWithFormat:@"desk plate: %@ icon %.0f e %.0f t %.0f scale %.0f", NSStringFromRect(self.frame), is.width, e, t, sc]); }   // remove once confirmed live
}
@end

// SL -[TDesktopIcon labelTextColor:] 0x1000c9fdc: a labelled name black, selected white (active or a drag) or 0.4 grey; Finder's storages, after its calculation
static void ds_ink(NSView *b, const ds_tm *m) {
    id<TPSBubble> me = (id)b;
    NSColor *c = ![me showBubble] ? NSColor.blackColor : [me _isActive] || [me isDragItem] ? NSColor.whiteColor : [NSColor colorWithSRGBRed:0.4 green:0.4 blue:0.4 alpha:1];
    for (NSTextStorage *t in @[m->ts ?: NSNull.null, m->tts ?: NSNull.null])
        if ([t isKindOfClass:NSTextStorage.class] && t.length && ![[t attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:c])
            [t addAttribute:NSForegroundColorAttributeName value:c range:NSMakeRange(0, t.length)];
}
// TDesktopIconView is no TIconView: its tags come as an NSArray, and its title draws Sequoia's dots (and their room) from them
@interface TPS_TDesktopIconView : NSView @end
@implementation TPS_TDesktopIconView
- (void)setTagColorIndexes:(NSArray *)a {                                                // one label, the newest colour, as SL; no dots
    if (!ds_win(self)) return ZKOrig(void, a);
    id last = [a isKindOfClass:NSArray.class] ? a.lastObject : nil;
    NSInteger l = [last respondsToSelector:@selector(integerValue)] ? [last integerValue] : 0;
    objc_setAssociatedObject(self, &kGvLabel, l > 0 && l < 8 ? @(l) : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ZKOrig(void, @[]);
    for (NSView *v in self.subviews) if ([v isKindOfClass:objc_getClass("TTitleBubbleView")]) v.needsDisplay = YES;
}
@end

@interface TPS_TTitleBubbleView : NSView @end
@implementation TPS_TTitleBubbleView
// Finder reads bubbleFrame at 0x1006a2894 and passes it straight to the fill helper 0x1006a0a10; the TEXT
// comes from titleFrame at 0x1006a2930. So zeroing it for the
// duration of ZKOrig kills its 1-pt-radius rect and nothing else, leaving the capsule to us.
- (NSRect)bubbleFrame { return gv_no_bubble ? NSZeroRect : ZKOrig(NSRect); }
// Never clearColor here: the dimmed branch runs colorWithAlphaComponent: on whatever this returns, and
// clear is rgba(0,0,0,0) - which turned into BLACK at 66% over our pill on every hidden item and alias.
- (NSColor *)selectionColor:(BOOL)active { return lv_rgb(active ? 0x3875d7 : 0xcccccc); }
- (void)drawRect:(NSRect)r {
    id<TPSBubble> me = (id)self;
    const ds_tm *m = ds_win(self.superview) ? ds_metrics(self) : NULL;
    if (m) ds_trunc(self, m);
    if (m && gv_label(self.superview)) ds_ink(self, m);
    if ([me showBubble] && !m) [self tps_pill];
    gv_no_bubble = YES;
    ZKOrig(void, r);                                                                     // draws the text over our pill
    gv_no_bubble = NO;
    if (m && ([me showBubble] || gv_label(self.superview))) ds_label(self, m);
}
- (void)setAttrString:(NSAttributedString *)s withWordBreakMarkers:(BOOL)w { ZKOrig(void, ds_win(self.superview) ? ds_text(s, gv_label(self.superview) > 0) : s, w); }   // setAttrString: lands here
- (void)setMaxSize:(NSSize)s {                                                           // _layout's label width; never past Finder's own, its grid is sized for it
    const ds_tm *m = ds_win(self.superview) ? ds_metrics(self) : NULL;
    CGFloat w = m ? ds_wrap(self.superview) : 0;
    if (w > 0) s.width = MIN(s.width, w + 2 * ([(id<TPSIconView>)self.superview isTitleOnBottom] ? m->centeredInset : m->alignedInset));
    ZKOrig(void, s);
}
// the bindings land on these (TIconView's own setters run before the bubble is updated)
- (void)setSelected:(BOOL)v { ZKOrig(void, v); gv_cap_sync(self.superview); }
- (void)setHidden:(BOOL)v { ZKOrig(void, v); gv_cap_sync(self.superview); }            // NSView's: the rename binding
- (void)setDimmed:(BOOL)v { ZKOrig(void, v); gv_cap_sync(self.superview); }
- (void)setDragItem:(BOOL)v { ZKOrig(void, v); gv_cap_sync(self.superview); }
- (void)setUseActiveAppearance:(BOOL)v { ZKOrig(void, v); gv_cap_sync(self.superview); }
- (void)_windowChangedKeyState { ZKOrig(void); gv_cap_sync(self.superview); }
- (void)setNeedsDisplayInRect:(NSRect)r { ZKOrig(void, ds_win(self.superview) ? self.bounds : r); }   // key/main changes repaint bubbleFrame only; SL's desktop label reaches 6 pt past it
- (void)tps_pill {                                                                       // the pill inside this view: the only one in the gallery, with labels on the right and
    id<TPSBubble> me = (id)self;                                                         // on a desktop whose metrics ds_metrics refused; elsewhere hidden inside the capsule (and what drag images show)
    NSRect bd = self.bounds;
    id a = [me attrString];
    CGFloat adv = [a isKindOfClass:NSAttributedString.class] ? ceil([(NSAttributedString *)a size].width) + 16 : 0;
    CGFloat w = adv > 0 ? MIN(adv, NSWidth(bd)) : NSWidth(bd);
    NSRect b = NSHeight(bd) <= 20 ? NSMakeRect(round((NSWidth(bd) - w) / 2), 1, w, NSHeight(bd) - 2)
                                  : NSInsetRect(bd, round((NSWidth(bd) - w) / 2), 1);     // a wrapped name: one capsule round the block
    BOOL win = gv_win(self.superview);
    if (win && gv_label(self.superview)) b = NSIntersectionRect(bd, [self convertRect:gv_cap_rect(self.superview, self, NULL, NULL) fromView:self.superview]);   // inside the label's ring
    if (NSIsEmptyRect(b)) return;
    NSColor *fill = win ? gv_fill(me) : [me _isActive] ? lv_rgb(0x3875d7) : lv_rgb(0xd4d4d4);
    if (!win && [me isDimmed]) fill = [fill colorWithAlphaComponent:0.66];               // desktop/gallery: unchanged
    [fill setFill];
    CGFloat rad = NSHeight(b) / 2;
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:rad yRadius:rad] fill];
}
@end

@interface TPS_TIconCollectionView : NSCollectionView @end
@implementation TPS_TIconCollectionView
- (void)setFrameSize:(NSSize)s { ZKOrig(void, lv_icon_width(self, s)); }
- (void)setFrame:(NSRect)f { f.size = lv_icon_width(self, f.size); ZKOrig(void, f); }
@end

static void cs_tile(NSScrollView *sv);
@interface TPS_TScrollView_list : NSScrollView @end
@implementation TPS_TScrollView_list
- (void)viewDidMoveToWindow { ZKOrig(void); lv_icon_scrollers(self); }
- (void)tile {
    ZKOrig(void);
    cs_tile(self);
    lv_icon_scrollers(self);
    NSView *doc = self.documentView;
    if (lv_is(doc, "TIconCollectionView")) {                  // a scroller that just came narrows the clip: the grid follows now
        NSSize want = lv_icon_width(doc, doc.frame.size);
        if (want.width != NSWidth(doc.frame)) [doc setFrameSize:want];
    }
    if (!lv_is(doc, "TListView")) return;
    BOOL v = self.hasVerticalScroller && !self.verticalScroller.hidden && self.scrollerStyle == NSScrollerStyleLegacy;
    NSEdgeInsets si = self.scrollerInsets;
    if (si.top != (v ? kHeader : 0)) { si.top = v ? kHeader : 0; self.scrollerInsets = si; }
    TPSListCorner *corner = nil;
    for (NSView *s in self.subviews) if ([s isKindOfClass:TPSListCorner.class]) corner = (TPSListCorner *)s;
    if (!v) { [corner removeFromSuperview]; return; }
    if (!corner) { corner = [[TPSListCorner alloc] initWithFrame:NSZeroRect]; [self addSubview:corner]; }
    NSRect sf = self.verticalScroller.frame;
    NSRect cf = NSMakeRect(NSMinX(sf), self.isFlipped ? NSMinY(sf) - kHeader : NSMaxY(sf), NSWidth(sf), kHeader);
    if (!NSEqualRects(corner.frame, cf)) corner.frame = cf;
}
@end

static BOOL lv_own(const char *c, SEL s) { Class k = objc_getClass(c); Method m = k ? class_getInstanceMethod(k, s) : NULL; return m && m != class_getInstanceMethod(class_getSuperclass(k), s); }
void listview_install(void) {
    BOOL tags = lv_own("TListNameCellView", @selector(setTags:)), adds = lv_own("TListRowView", @selector(didAddSubview:));   // before the hooks: ZKSwizzle adds a missing selector silently
    BOOL gtags = lv_own("TIconView", @selector(setTagColorIndexes:));
    Method dt = objc_getClass("TDesktopIconView") ? class_getInstanceMethod(objc_getClass("TDesktopIconView"), @selector(setTagColorIndexes:)) : NULL;
    BOOL dtags = dt && lv_own("TDesktopIconView", @selector(setTagColorIndexes:)) && !strcmp(method_getTypeEncoding(dt), "v24@0:8@16");   // the NSArray setter, as the hook's
    struct { const char *name; BOOL ok; } r[] = {
        {"TListNameCellView.setTags:", tags}, {"TListRowView.didAddSubview:", adds}, {"TIconView.setTagColorIndexes:", gtags},
        {"TDesktopIconView", dtags && ZKSwizzle(TPS_TDesktopIconView, TDesktopIconView)},
        {"NSColor", ZKSwizzle(TPS_NSColor_list, NSColor)},
        {"TListViewController", objc_getClass("TListViewController") && ZKSwizzle(TPS_TListViewController, TListViewController)},
        {"TListView", objc_getClass("TListView") && ZKSwizzle(TPS_TListView, TListView)},
        {"TListRowView", objc_getClass("TListRowView") && ZKSwizzle(TPS_TListRowView, TListRowView)},
        {"NSTableColumn", ZKSwizzle(TPS_NSTableColumn_list, NSTableColumn)},
        {"TListHeaderRowView", objc_getClass("TListHeaderRowView") && ZKSwizzle(TPS_TListHeaderRowView, TListHeaderRowView)},
        {"TListHeaderCellView", objc_getClass("TListHeaderCellView") && ZKSwizzle(TPS_TListHeaderCellView, TListHeaderCellView)},
        {"TListBaseCellView", objc_getClass("TListBaseCellView") && ZKSwizzle(TPS_TListBaseCellView, TListBaseCellView)},
        {"TListTextField", objc_getClass("TListTextField") && ZKSwizzle(TPS_TListTextField, TListTextField)},
        {"TListNameCellView", objc_getClass("TListNameCellView") && ZKSwizzle(TPS_TListNameCellView, TListNameCellView)},
        {"TListCellView", objc_getClass("TListCellView") && ZKSwizzle(TPS_TListCellView, TListCellView)},
        {"TListSizeCellView", objc_getClass("TListSizeCellView") && ZKSwizzle(TPS_TListSizeCellView, TListSizeCellView)},
        {"TScrollView", objc_getClass("TScrollView") && ZKSwizzle(TPS_TScrollView_list, TScrollView)},
        {"TIconCollectionView", objc_getClass("TIconCollectionView") && ZKSwizzle(TPS_TIconCollectionView, TIconCollectionView)},
        {"TIconSelectionView", objc_getClass("TIconSelectionView") && ZKSwizzle(TPS_TIconSelectionView, TIconSelectionView)},
        {"TDesktopIconSelectionView", objc_getClass("TDesktopIconSelectionView") && ZKSwizzle(TPS_TDesktopIconSelectionView, TDesktopIconSelectionView)},
        {"TIconView", objc_getClass("TIconView") && ZKSwizzle(TPS_TIconView, TIconView)},
        {"TTitleBubbleView", objc_getClass("TTitleBubbleView") && ZKSwizzle(TPS_TTitleBubbleView, TTitleBubbleView)}};
    lv_watch_columns();
    [TPSCarousel setLabelDrawer:^(NSView *v, NSRect r, NSInteger label) { lv_draw_label(v, r, label, ceil(NSHeight(r)) / 2); }];   // Cover Flow's list
    NSMutableString *m = [NSMutableString stringWithString:@"install: list view"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    lv_log(m);
}

#pragma mark - criteriasheet

static void cs_lucida(NSView *root) {
    if (sc_in_service) iw_walk(root, ^(NSView *v) {
        NSFont *f = [v isKindOfClass:NSTextField.class] ? ((NSTextField *)v).font : nil;
        if (f && ![f.fontName hasPrefix:@"LucidaGrande"]) ((NSTextField *)v).font = [NSFont fontWithName:@"LucidaGrande" size:f.pointSize] ?: f;
    });
}

@interface TPSCriteriaRowView : NSTableRowView @end
@implementation TPSCriteriaRowView
- (void)drawSelectionInRect:(NSRect)r { lv_band(self); }
- (void)didAddSubview:(NSView *)v { [super didAddSubview:v]; cs_lucida(v); }
@end

// NSLineBorder is a layer border, drawn over every subview: this one sits under them, so the header covers its top row
@interface TPSCriteriaBorder : NSView @end
@implementation TPSCriteriaBorder
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {                                     // SL's NSBezelBorder: #bebebe, its top line #8e8e8e (only the corner pixel shows)
    [iw_gray(190) set]; NSFrameRect(self.bounds);
    [iw_gray(142) set]; NSRectFill(NSMakeRect(0, NSMaxY(self.bounds) - 1, NSWidth(self.bounds), 1));
}
@end

// SL's focus ring round the list while it is first responder in the key sheet: tl_search_ring on the scroll view's frame, over its
// border lines, under the header row (corner included) and the rows (sl-vm-other-sheet-ref 202,160 / sl-vm-other-now 281,160)
@interface TPSCriteriaRing : NSView
@property (weak) NSScrollView *sv;
@end
static void cs_ring_sync(NSScrollView *sv);
@implementation TPSCriteriaRing
- (void)tps_sync { NSScrollView *sv = self.sv; if (sv) cs_ring_sync(sv); }   // key changes (FI_TTableView's -_windowChangedKeyState never reaches NSTableView's)
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    NSScrollView *sv = self.sv;
    NSTableView *t = sv.documentView;
    NSView *hc = t.headerView.superview, *cv = t.cornerView;
    NSRect b = sv.bounds, hd = hc.superview == sv && !hc.hidden ? hc.frame : NSZeroRect;
    if (cv.superview == sv && !cv.hidden) hd = NSUnionRect(hd, cv.frame);
    CGFloat top = NSIsEmptyRect(hd) ? 1 : NSMaxY(hd);
    NSBezierPath *p = [NSBezierPath bezierPathWithRect:self.bounds];
    p.windingRule = NSWindingRuleEvenOdd;
    if (!NSIsEmptyRect(hd)) [p appendBezierPathWithRect:NSOffsetRect(hd, 3, 3)];
    [p appendBezierPathWithRect:NSMakeRect(4, top + 3, NSWidth(b) - 2, NSHeight(b) - 1 - top)];
    [p addClip];
    [tl_search_ring((int)NSWidth(b), (int)NSHeight(b), NO) drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                                                              fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end
static char kCSRingKey;
static void cs_ring_sync(NSScrollView *sv) {
    NSTableView *t = sv.documentView;
    NSWindow *w = sv.window;
    TPSCriteriaRing *r = objc_getAssociatedObject(sv, &kCSRingKey);
    if (!w || !cs_table(t) || !iw_criteria_sheet(w) || !sv.superview) { [r removeFromSuperview]; return; }
    if (!r) {
        r = [[TPSCriteriaRing alloc] initWithFrame:NSZeroRect]; r.sv = sv; objc_setAssociatedObject(sv, &kCSRingKey, r, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        for (NSNotificationName n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) [NSNotificationCenter.defaultCenter addObserver:r selector:@selector(tps_sync) name:n object:w];
    }
    if (r.superview != sv.superview) [sv.superview addSubview:r positioned:NSWindowAbove relativeTo:sv];
    NSRect f = NSInsetRect(sv.frame, -3, -3);
    if (!NSEqualRects(r.frame, f)) { r.frame = f; r.needsDisplay = YES; }
    BOOL on = w.firstResponder == t && (sp_service ? w.isKeyWindow : iw_active(w)) && !w.attachedSheet;
    if (r.hidden == on) r.hidden = !on;
}
static void cs_ring_soon(NSTableView *t) {                      // after the responder / key change has settled
    if (!cs_table(t) || !iw_criteria_sheet(t.window)) return;
    __weak NSScrollView *sv = t.enclosingScrollView;
    dispatch_async(dispatch_get_main_queue(), ^{ if (sv) cs_ring_sync(sv); });
}

// no Finder class in TTableViewController's chain has this (ZKSwizzle adds it); nil keeps every other table's stock row
@interface TPS_TTableViewController_criteria : NSViewController @end
@implementation TPS_TTableViewController_criteria
- (NSTableRowView *)tableView:(NSTableView *)tv rowViewForRow:(NSInteger)row { return iw_criteria_sheet(tv.window) ? [TPSCriteriaRowView new] : nil; }
@end

// SL's nib frames: the list 50 from the top, Cancel 82 and OK 78 wide, 4 apart, 14 from the right, 12 from the bottom, 16 under
// the list (so 283 tall); the nib's constraints measure alignment rects, so each constant carries the button's insets
static void cs_buttons(NSView *root) {
    NSButton *ok = nil, *cancel = nil;
    for (NSView *v in root.subviews) if ([v isKindOfClass:NSButton.class]) {
        SEL a = ((NSButton *)v).action;
        if (a == NSSelectorFromString(@"okButtonPressed:")) ok = (NSButton *)v;
        else if (a == NSSelectorFromString(@"cancelButtonPressed:")) cancel = (NSButton *)v;
    }
    if (!ok || !cancel) return;
    NSEdgeInsets c = cancel.alignmentRectInsets, o = ok.alignmentRectInsets;
    for (NSLayoutConstraint *k in [[root.constraints arrayByAddingObjectsFromArray:ok.constraints] arrayByAddingObjectsFromArray:cancel.constraints]) {
        if (![k isMemberOfClass:NSLayoutConstraint.class]) continue;
        NSLayoutAttribute f = k.firstAttribute, s = k.secondAttribute;
        BOOL list = [k.secondItem isKindOfClass:NSScrollView.class];
        if (!k.secondItem && f == NSLayoutAttributeWidth && k.relation == NSLayoutRelationGreaterThanOrEqual && (k.firstItem == ok || k.firstItem == cancel))
            k.constant = k.firstItem == ok ? 78 - o.left - o.right : 82 - c.left - c.right;    // the nib's 66 floor: the title hugs down to it
        else if (k.firstItem == ok && f == NSLayoutAttributeLeading && k.secondItem == cancel && s == NSLayoutAttributeTrailing) k.constant = 4 + c.right + o.left;
        else if (k.firstItem == ok && f == NSLayoutAttributeTop && s == NSLayoutAttributeBottom && list) k.constant = 16 + o.top;
        else if (k.firstItem == ok && f == NSLayoutAttributeTrailing && s == NSLayoutAttributeTrailing && list) k.constant = 6 - o.right;
        else if (k.firstItem == root && f == NSLayoutAttributeBottom && k.secondItem == ok && s == NSLayoutAttributeBottom) k.constant = 12 + o.bottom;
    }
    [root layoutSubtreeIfNeeded];
    for (NSLayoutConstraint *k in root.constraints)                                      // the list hangs off the title's bottom: whatever its font, 50
        if ([k isMemberOfClass:NSLayoutConstraint.class] && [k.firstItem isKindOfClass:NSScrollView.class] && k.firstAttribute == NSLayoutAttributeTop && k.secondAttribute == NSLayoutAttributeBottom) {
            NSRect f = ((NSView *)k.firstItem).frame;
            k.constant += 50 - (root.isFlipped ? NSMinY(f) : NSHeight(root.bounds) - NSMaxY(f));
        }
}

static void cs_setup(NSWindow *w) {
    [w setContentSize:NSMakeSize(657, 393)];
    cs_buttons(w.contentView);
    [w.contentView layoutSubtreeIfNeeded];
    __block NSTableView *t = nil;
    iw_walk(w.contentView, ^(NSView *v) { if (!t && cs_table(v)) t = (NSTableView *)v; });
    NSScrollView *sv = t.enclosingScrollView;
    if (!sv || t.tableColumns.count != 3) return;
    if (sc_in_service) [TPSCarousel adoptLegacyScrollers:sv];   // Finder's: growbox's gb_adopt (not installed in the service)
    for (NSView *v in w.contentView.subviews) if ([v isKindOfClass:NSTextField.class] && !((NSTextField *)v).isEditable) cs_lucida(v);   // the title
    t.style = NSTableViewStylePlain;
    t.intercellSpacing = NSMakeSize(3, 2);                       // Finder's setView: zeroed the nib's 3
    t.columnAutoresizingStyle = NSTableViewNoColumnAutoresizing;
    t.allowsColumnReordering = YES;
    t.allowsTypeSelect = YES;
    NSTableColumn *menu = t.tableColumns[2];
    if (sc_in_service) { menu.hidden = YES; t.tableColumns[0].title = @"Name"; }   // SL's panel sheet: Name | Description (to the corner), no In Menu
    t.tableColumns[1].width = sc_in_service ? 373 + 3 + 70 : 373;
    if (!menu.sortDescriptorPrototype) menu.sortDescriptorPrototype = [NSSortDescriptor sortDescriptorWithKey:@"inMenu" ascending:YES selector:@selector(compare:)];
    t.cornerView = [[NSClassFromString(@"_TtC11TenPointSix15TPSHeaderCorner") alloc] initWithFrame:NSMakeRect(0, 0, 16, 17)];
    sv.borderType = NSLineBorder;                                 // its 1-pt insets; the line is TPSCriteriaBorder
    SEL lc = NSSelectorFromString(@"_setLineBorderColor:");
    if ([sv respondsToSelector:lc]) {
        ((void (*)(id, SEL, id))objc_msgSend)(sv, lc, NSColor.clearColor);
        [sv addSubview:[[TPSCriteriaBorder alloc] initWithFrame:sv.bounds] positioned:NSWindowBelow relativeTo:nil];
    }
    [t tile];
    [sv tile];
    if (!access(tps_file("tenpointsix.criteria-dump"), F_OK)) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        NSSortDescriptor *sd = t.sortDescriptors.firstObject;
        lv_log([NSString stringWithFormat:@"criteria sheet: scroll %@ intercell %@ cells %.0f/%.0f/%.0f header %@ corner %@ clip %@ sort %@ %d",
                NSStringFromRect(sv.frame), NSStringFromSize(t.intercellSpacing), NSWidth([t.headerView headerRectOfColumn:0]), NSWidth([t.headerView headerRectOfColumn:1]),
                NSWidth([t.headerView headerRectOfColumn:2]), NSStringFromRect(t.headerView.superview.frame), NSStringFromRect(t.cornerView.frame),
                NSStringFromRect(sv.contentView.frame), sd.key, sd.ascending]);
    });
}

// after every tile: SL's header on the scroll view's top border row, so it and the corner go 1 pt up, the clip and the
// scroller 1 pt taller (the clip runs under the header: its inset puts the first row right below it)
static void cs_tile(NSScrollView *sv) {
    NSTableView *t = sv.documentView;
    if (!cs_table(t) || !iw_criteria_sheet(sv.window) || !sv.isFlipped || sv.borderType != NSLineBorder) return;
    for (NSView *v in sv.subviews) if ([v isKindOfClass:TPSCriteriaBorder.class] && !NSEqualRects(v.frame, sv.bounds)) v.frame = sv.bounds;
    cs_ring_sync(sv);
    if (sc_in_service) growbox_refresh(sv.window);              // the grip (Finder's: NSThemeFrame -layout)
    NSView *hc = t.headerView.superview;
    CGFloat d = NSMinY(hc.frame);
    if (hc.superview != sv || d <= 0) return;
    void (^up)(NSView *, BOOL) = ^(NSView *v, BOOL grow) {
        NSRect f = v.frame;
        if (!v || NSMinY(f) < d) return;
        f.origin.y -= d;
        if (grow) f.size.height += d;
        v.frame = f;
    };
    up(hc, NO); up(t.cornerView, NO); up(sv.contentView, YES); up(sv.verticalScroller, YES);
}

@interface TPS_TSearchCriteriaSheetController : NSWindowController @end
@implementation TPS_TSearchCriteriaSheetController
- (void)windowDidLoad { ZKOrig(void); if (!sc_in_service || iw_criteria_sheet(self.window)) cs_setup(self.window); }
@end
@interface TPS_FI_TScrollView_criteria : NSScrollView @end      // the service's cs_tile (Finder's rides TPS_TScrollView_list)
@implementation TPS_FI_TScrollView_criteria
- (void)tile { ZKOrig(void); cs_tile(self); }
@end

// the sheet once came up detached at its autosaved frame; the only way found to get that is a nil parent here
@interface TPS_NSApplication_criteria : NSApplication @end
@implementation TPS_NSApplication_criteria
- (void)beginSheet:(NSWindow *)s modalForWindow:(NSWindow *)p modalDelegate:(id)d didEndSelector:(SEL)e contextInfo:(void *)c {
    if (iw_criteria_sheet(s))
        lv_log([NSString stringWithFormat:@"criteria sheet: begin on %@ %p visible %d frame %@ attached %@", p.className, p, p.isVisible, NSStringFromRect(p.frame), p.attachedSheet.className]);
    ZKOrig(void, s, p, d, e, c);
}
@end

static void cs_service_install(void) {                    // savepanel_install, Finder's instance: the panel's "Other…" sheet as Finder's
    struct { const char *name; BOOL ok; } r[] = {
        {"FI_TSearchCriteriaSheetController", objc_getClass("FI_TSearchCriteriaSheetController") && ZKSwizzle(TPS_TSearchCriteriaSheetController, FI_TSearchCriteriaSheetController)},
        {"FI_TTableViewController", objc_getClass("FI_TTableViewController") && ZKSwizzle(TPS_TTableViewController_criteria, FI_TTableViewController)},
        {"FI_TScrollView", objc_getClass("FI_TScrollView") && ZKSwizzle(TPS_FI_TScrollView_criteria, FI_TScrollView)},
        {"NSButtonCell", ZKSwizzle(TPS_NSButtonCell_info, NSButtonCell) && ZKSwizzle(TPS_NSButton_info, NSButton)},
        {"header", ZKSwizzle(TPS_NSTableHeaderView_info, NSTableHeaderView) && ZKSwizzle(TPS_NSTableView_info, NSTableView) && ZKSwizzle(TPS_NSTableHeaderCell_info, NSTableHeaderCell)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: savepanel criteria sheet"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    tps_logf(m);
}

void criteriasheet_install(void) {
    BOOL sheet = objc_getClass("TSearchCriteriaSheetController") && ZKSwizzle(TPS_TSearchCriteriaSheetController, TSearchCriteriaSheetController);
    BOOL rows = objc_getClass("TTableViewController") && ZKSwizzle(TPS_TTableViewController_criteria, TTableViewController);
    BOOL app = ZKSwizzle(TPS_NSApplication_criteria, NSApplication);
    lv_log([NSString stringWithFormat:@"install: criteria sheet TSearchCriteriaSheetController %@ TTableViewController %@ NSApplication %@", sheet ? @"OK" : @"FAILED", rows ? @"OK" : @"FAILED", app ? @"OK" : @"FAILED"]);
}

#pragma mark - quicklook

static const CGFloat kTitle = 19, kQLBand = 45;

static void ql_log(NSString *s) {
    FILE *f = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (!f) return;
    fprintf(f, "%ld quicklook: %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static BOOL ql_panel(NSWindow *w) {
    static Class c;
    if (!c) c = objc_getClass("QLPreviewPanel");
    return c && [w isKindOfClass:c] && !(w.styleMask & NSWindowStyleMaskFullScreen);
}
static BOOL ql_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static BOOL ql_fullscreen(NSWindow *w) { return ql_is(w, "QLFullscreenWindow"); }      // Sequoia's full screen is its own window

static NSString *ql_title(NSWindow *w) {
    id item = [w respondsToSelector:@selector(currentPreviewItem)] ? ((id (*)(id, SEL))objc_msgSend)(w, @selector(currentPreviewItem)) : nil;
    SEL ts = NSSelectorFromString(@"previewItemTitle"), us = NSSelectorFromString(@"previewItemURL");
    NSString *t = [item respondsToSelector:ts] ? ((id (*)(id, SEL))objc_msgSend)(item, ts) : nil;
    if (!t.length && [item respondsToSelector:us]) t = [((id (*)(id, SEL))objc_msgSend)(item, us) lastPathComponent];
    return t.length ? t : w.title;
}
static void ql_flat_text(void) { CGContextSetShouldSmoothFonts(NSGraphicsContext.currentContext.CGContext, false); }   // SL's panel text: no font smoothing (it reads bold)

@interface TPSQLHUD : NSView @property BOOL strip, audio; @end
@implementation TPSQLHUD
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {                                 // SL's inactive panel (another window key): a dark title bar, grey title
    for (NSString *n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
        if (self.window) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyChanged:) name:n object:self.window];
    }
}
- (void)keyChanged:(NSNotification *)n { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    BOOL key = self.window.isKeyWindow;
    NSImage *hud = [TPSCarousel pixelArt:key ? @"qlhud" : @"qlhud-inactive"];
    if (!hud) return;
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    CGFloat W = NSWidth(self.bounds), H = NSHeight(self.bounds);
    CGFloat cw[3] = {8, 1, 8}, sx[3] = {0, 8, 9}, dx[3] = {0, 8, W - 8}, dw[3] = {8, W - 16, 8};
    CGFloat rh[3] = {20, 1, 6}, sy[3] = {0, 20, 21}, dy[3] = {0, 20, H - 6}, dh[3] = {20, H - 26, 6};
    for (int i = 0; i < 3; i++) for (int k = 0; k < 3; k++)
        [hud drawInRect:NSMakeRect(dx[k], dy[i], dw[k], dh[i]) fromRect:NSMakeRect(sx[k], 27 - sy[i] - rh[i], cw[k], rh[i])
              operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:nn];
    if (self.strip) {                                          // a document's control strip under its page: SL's 40
        [[NSColor colorWithSRGBRed:40 / 255.0 green:40 / 255.0 blue:40 / 255.0 alpha:0.85] setFill];
        NSRectFillUsingOperation(NSMakeRect(1, H - 45, W - 2, 39), NSCompositingOperationCopy);
    }
    if (self.audio) {                                          // audio's band: play | full screen, a white 90 % separator between
        [[NSColor colorWithWhite:1 alpha:0.9] setFill];
        NSRectFillUsingOperation(NSMakeRect(floor(W / 2) - 2, H - 9 - 28, 1, 28), NSCompositingOperationSourceOver);
    }
    NSString *t = ql_title(self.window);                                          // the × is the close button itself now (pressed state)
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:11];
    if (!t.length || !f) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingMiddle;
    ps.alignment = NSTextAlignmentCenter;
    NSColor *ink = key ? NSColor.whiteColor : [NSColor colorWithSRGBRed:176 / 255.0 green:176 / 255.0 blue:176 / 255.0 alpha:1];
    NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: ps};
    CGFloat tw = MIN(ceil([t sizeWithAttributes:a].width), W - 2 * 24);
    ql_flat_text();
    [t drawWithRect:NSMakeRect(floor((W - tw) / 2), 14, tw, 14) options:0 attributes:a];      // baseline 14 under the top (caps 6..13)
}
@end

@interface TPSQLGrip : NSView @end                          // over the content: a document's page doesn't hide it
@implementation TPSQLGrip
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    [[TPSCarousel pixelArt:@"qlgrip"] drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
                                           hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

@interface TPS_QLTextScrollView : NSScrollView @end
static NSView *ql_find(NSView *v, const char *cls) {
    if (ql_is(v, cls)) return v;
    for (NSView *s in v.subviews) { NSView *f = ql_find(s, cls); if (f) return f; }
    return nil;
}
@class TPSQLFullscreenControls;
@interface TPSQLTimeSlider : NSView @property (weak) id bundle; @property BOOL remaining; @property (strong) NSBezierPath *clip; - (void)tick; @end
@interface TPSQLAudioView : NSView @property (weak) id bundle; @property (weak) TPSQLTimeSlider *slider; @property BOOL movie; - (void)tick; + (void)bandPlay:(NSButton *)b; + (void)fsPlay:(NSButton *)b; @end
static __weak TPSQLAudioView *gAudioFS;
static __weak TPSQLFullscreenControls *gFSControls;
static TPSQLAudioView *ql_audio(NSView *mc);
static NSView *ql_av_container(NSView *root);
static char kAudioKey, kPlayKey, kRowKey;
static double ql_dbl(id o, NSString *s) { SEL c = NSSelectorFromString(s); double v = [o respondsToSelector:c] ? ((double (*)(id, SEL))objc_msgSend)(o, c) : 0; return isfinite(v) ? v : 0; }
static BOOL ql_bool(id o, NSString *s) { SEL c = NSSelectorFromString(s); return [o respondsToSelector:c] && ((BOOL (*)(id, SEL))objc_msgSend)(o, c); }
static void ql_send(id o, NSString *s, double v) {              // the music bundle's own player API: setCurrentTime: (d) / setPlaying:, setMuted: (B)
    SEL c = NSSelectorFromString(s);
    if (![o respondsToSelector:c]) return;
    if ([s isEqualToString:@"setCurrentTime:"]) ((void (*)(id, SEL, double))objc_msgSend)(o, c, v); else ((void (*)(id, SEL, BOOL))objc_msgSend)(o, c, v != 0);
}

static void ql_text_hook(void) {                                // the text display bundle loads on demand: hook its scroll view once it's here
    static BOOL done;
    if (done || !objc_getClass("QLTextScrollView")) return;
    done = YES;
    ql_log([NSString stringWithFormat:@"text scroll view %@", ZKSwizzle(TPS_QLTextScrollView, QLTextScrollView) ? @"OK" : @"FAILED"]);
}
// a text document: SL's white page, Monaco 10 in black (14-pt lines, 8-space tabs, 5 in), SL's scroller, no overlay border
static char kTextKey;
// SL's QL text is BINARY - one grey level, zero antialiasing (measured on sl-vm-ql-text-ref_2026-12-02_09-13.png:
// 433 ink pixels, all #000000). Modern macOS dropped bitmap strikes, so outline Monaco can only ever be smooth
// here: QLTextView is TextKit 2 and rasterises glyphs in its own fragment layers, outside the context our
// drawRect: hook sets, which is why six CG antialias flags changed nothing. A PIXEL font is the way round it.
// TPSMonacoPixel is generated from /System/Library/Fonts/Monaco.ttf's OWN 10-ppem 1-bit strike (its `bdat`/
// `bloc` tables are still there; macOS just stopped rendering them), so the glyphs are SL's Monaco exactly
// rather than a lookalike: 346 glyphs, every printable ASCII plus Latin-1 and the common symbols. One bitmap
// pixel becomes a 100-unit square at unitsPerEm 1000, so at 10 pt one pixel is 1 pt = 2 device px on Retina -
// advance 6.00, SL's own, and 0% non-binary at every sub-pixel offset. Renamed so it cannot shadow Monaco.
static NSFont *ql_pixel_font(void) {
    static NSFont *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *b = [NSBundle bundleWithPath:@(getenv("TPS_ART_BUNDLE") ?: "/private/var/ammonia/core/tweaks/TenPointSix.bundle")];
        NSURL *u = [b URLForResource:@"TPSMonacoPixel" withExtension:@"ttf"];
        CFErrorRef e = NULL;
        BOOL ok = u && CTFontManagerRegisterFontsForURL((__bridge CFURLRef)u, kCTFontManagerScopeProcess, &e);
        f = ok ? [NSFont fontWithName:@"TPSMonacoPixel-Regular" size:10] : nil;
        ql_log([NSString stringWithFormat:@"text: pixel font %@ (%@)", f ? @"OK 16pt" : @"FAILED, falling back to Monaco 10", u.path]);
        if (e) CFRelease(e);
    });
    return f;
}
static void ql_text(NSScrollView *sv) {
    NSTextView *tv = [sv.documentView isKindOfClass:NSTextView.class] ? sv.documentView : nil;
    NSTextStorage *ts = tv.textStorage;
    NSFont *px = ql_pixel_font();
    NSFont *f = px ?: [NSFont fontWithName:@"Monaco" size:10];
    if (![sv.appearance.name isEqualToString:NSAppearanceNameAqua]) sv.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];   // full screen is DarkAqua: QLTextView remaps the page to #333
    for (NSView *v in sv.superview.subviews) if (ql_is(v, "QLOverlayBorderView") && v.alphaValue > 0) v.alphaValue = 0;   // QL adds and shows it late
    SEL cr = NSSelectorFromString(@"_cornerRadius"), scr = NSSelectorFromString(@"_setCornerRadius:");             // SL's page is square (AppKit
    if ([sv respondsToSelector:cr] && ((double (*)(id, SEL))objc_msgSend)(sv, cr) > 0) ((void (*)(id, SEL, double))objc_msgSend)(sv, scr, 0);   // re-applies the view's own)
    if (sv.layer.cornerRadius > 0) sv.layer.cornerRadius = 0;
    if (!tv || !f || [objc_getAssociatedObject(sv, &kTextKey) unsignedIntegerValue] == ts.length + 1) return;
    objc_setAssociatedObject(sv, &kTextKey, @(ts.length + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    for (NSView *v in sv.subviews) if (ql_is(v, "_NSScrollViewContentBackgroundView")) v.hidden = YES;
    sv.drawsBackground = YES; sv.backgroundColor = NSColor.whiteColor;
    tv.drawsBackground = YES; tv.backgroundColor = NSColor.whiteColor;
    [TPSCarousel adoptLegacyScrollers:sv];
    if (tv.textLayoutManager) {                                                      // touching .layoutManager drops the view to TextKit 1, whose glyphs
        (void)tv.layoutManager;                                                      // go through our drawRect: context and so honour antialiasing off
        ql_log([NSString stringWithFormat:@"text: TextKit2 %d after fallback", tv.textLayoutManager != nil]);
    }
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.tabStops = @[]; ps.defaultTabInterval = 48;
    ps.lineHeightMultiple = px ? 14.0 / 13.0 : 1.012695;                             // SL's 14-pt lines; the strike's own metrics give 13 (ascender 10, descender -3)
    tv.textContainer.lineFragmentPadding = 5;
    tv.textContainerInset = NSMakeSize(0, tv.textContainerInset.height);       // text 5 in from the page's edge
    if (ts.length) {
        [ts beginEditing];
        [ts addAttributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.blackColor, NSParagraphStyleAttributeName: ps} range:NSMakeRange(0, ts.length)];
        [ts endEditing];
    }
    tv.typingAttributes = @{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.blackColor, NSParagraphStyleAttributeName: ps};
}
// the panel's furniture, put in once and swapped out while the panel is full screen
// SL's control labels (QuickLookUI 10.6 -[QLControlButton _showTooltipWithText:]): the title in Lucida Grande Bold 14, white over a
// black shadow (blur 3, 1 down); hover is read off the pointer on a timer (Sequoia orders its panels in and out, so events don't reach us)
@protocol TPSQLHover <NSObject>
@property (weak) NSView *hover; @property (copy) NSString *hoverLabel;
- (NSArray<NSView *> *)hoverTargets;
- (NSString *)labelFor:(NSView *)target;
@end
static void ql_label(NSView *v, NSString *s, CGFloat midX, CGFloat bottom, BOOL panel) {   // bottom: the line box's lower edge in v
    static NSDictionary *as[2];                                      // panel: measured vs the panel captures; full screen keeps its 0.85 shadow
    if (!as[panel]) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = panel ? NSColor.blackColor : [NSColor colorWithWhite:0 alpha:0.85]; sh.shadowBlurRadius = 3; sh.shadowOffset = NSMakeSize(0, -1);
        as[panel] = @{NSFontAttributeName: [NSFont fontWithName:@"LucidaGrande-Bold" size:14] ?: [NSFont boldSystemFontOfSize:14],
                      NSForegroundColorAttributeName: NSColor.whiteColor, NSShadowAttributeName: sh};
    }
    NSDictionary *a = as[panel];
    NSSize z = [s sizeWithAttributes:a];
    CGFloat x = midX - round(z.width / 2);
    if (panel) { ql_flat_text(); x = floor(x); }                     // x floored: SL's tooltip window is NSIntegralRect'ed
    [s drawInRect:NSMakeRect(x, v.isFlipped ? bottom - z.height : bottom, z.width, z.height) withAttributes:a];
}
static char kPollKey;
static void ql_hover_watch(NSView<TPSQLHover> *v) {                 // polls the pointer while v's window is up
    if (!v.window || objc_getAssociatedObject(v, &kPollKey)) return;
    __weak NSView<TPSQLHover> *wv = v;
    NSTimer *t = [NSTimer timerWithTimeInterval:1 / 30.0 repeats:YES block:^(NSTimer *t) {
        NSView<TPSQLHover> *h = wv; NSWindow *w = h.window; NSView *on = nil;
        if (!h || !w.isVisible) { [t invalidate]; if (h) objc_setAssociatedObject(h, &kPollKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        else if (w.alphaValue > 0 && NSApp.isActive && !h.hiddenOrHasHiddenAncestor) {
            NSPoint m = NSEvent.mouseLocation;
            for (NSView *b in h.hoverTargets)
                if (!b.hiddenOrHasHiddenAncestor && NSPointInRect(m, [w convertRectToScreen:[b convertRect:b.bounds toView:nil]])) { on = b; break; }
        }
        NSString *s = on ? [h labelFor:on] : nil;
        if (h && (on != h.hover || (s != h.hoverLabel && ![s isEqual:h.hoverLabel]))) { h.hover = on; h.hoverLabel = s; h.needsDisplay = YES; }
    }];
    t.tolerance = 0.01;
    [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
    objc_setAssociatedObject(v, &kPollKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@interface TPSQLFooterLabel : NSView <TPSQLHover> @property (weak) NSButton *button, *play; @property (weak) id bundle; @property (weak) NSView *hover; @property (copy) NSString *hoverLabel; @end
@implementation TPSQLFooterLabel                                    // the band's "Full Screen": its line 21 over the arrows, centred on them
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSArray<NSView *> *)hoverTargets { NSMutableArray *a = [NSMutableArray array]; if (self.button) [a addObject:self.button]; if (self.play && !self.play.hidden) [a addObject:self.play]; return a; }
- (NSString *)labelFor:(NSView *)b { return b == self.play ? (ql_bool(self.bundle, @"playing") ? @"Pause" : @"Play") : @"Full Screen"; }
- (void)viewDidMoveToWindow {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (self.window) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(watch) name:NSWindowDidChangeOcclusionStateNotification object:self.window];
    [self watch];
}
- (void)watch { ql_hover_watch(self); }
- (void)drawRect:(NSRect)r {
    if (!self.hover || !self.hoverLabel.length) return;
    NSRect f = [self convertRect:self.hover.bounds fromView:self.hover];
    ql_label(self, self.hoverLabel, NSMidX(f), NSMinY(f) - 21, YES);
}
@end
static char kOrigKey, kCloseKey, kFullKey, kGripKey, kSeenKey, kTipKey;
static NSButton *ql_button(NSView *bar, SEL action) {
    for (NSView *v in bar.subviews) if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).action == action && ql_is(v, "QLPreviewWindowButton")) return (NSButton *)v;
    return nil;
}
static void ql_constraints(NSView *box, NSView *bar, NSView *content, BOOL sl, CGFloat bottom, CGFloat sides) {
    NSMutableDictionary *orig = objc_getAssociatedObject(box, &kOrigKey);
    if (!orig) { orig = [NSMutableDictionary dictionary]; objc_setAssociatedObject(box, &kOrigKey, orig, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    NSMutableArray *cs = [NSMutableArray array];
    for (NSLayoutConstraint *c in box.constraints) if (c.firstItem == bar || c.secondItem == bar || c.firstItem == content || c.secondItem == content) [cs addObject:c];
    for (NSLayoutConstraint *c in bar.constraints) if (c.firstItem == bar && c.firstAttribute == NSLayoutAttributeHeight && !c.secondItem) [cs addObject:c];
    for (NSLayoutConstraint *c in cs) {
        NSValue *k = [NSValue valueWithNonretainedObject:c];
        if (!orig[k]) orig[k] = @(c.constant);
        NSLayoutAttribute at = c.firstItem == content ? c.firstAttribute : c.secondItem == content ? c.secondAttribute : NSLayoutAttributeNotAnAttribute;
        BOOL side = at == NSLayoutAttributeLeading || at == NSLayoutAttributeTrailing || at == NSLayoutAttributeLeft || at == NSLayoutAttributeRight;
        CGFloat sl_ = c.firstAttribute == NSLayoutAttributeHeight && c.firstItem == bar ? kTitle             // a page or a picture: inside the
                    : at == NSLayoutAttributeBottom ? bottom : side ? sides : 0;                             // HUD's borders, over its bottom band
        CGFloat want = sl ? sl_ : [orig[k] doubleValue];
        if (c.constant != want) c.constant = want;
    }
}
// Sequoia's buttons, controls and title out of the title bar (it shows them again as items change); back for full screen
static char kHiddenKey, kOursKey;

// the HUD's own buttons (× and full screen): Quick Look's pan recognizer holds clicks back until mouse-up, which hides the
// pressed state - let this view's clicks through, as the scroller does
@interface TPSHUDButton : NSButton
@property (nonatomic, strong) NSImage *restImage, *hoverImage;              // SL's ×: neutral grey; lighter under the pointer; darker while held (alternateImage)
@end
@implementation TPSHUDButton
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; if (self.window) [TPSCarousel letClicksThrough:self]; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *t in self.trackingAreas) if (t.owner == self && [t.userInfo[@"tps"] boolValue]) [self removeTrackingArea:t];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:@{@"tps": @YES}]];
}
- (void)mouseEntered:(NSEvent *)e { if (self.hoverImage) self.image = self.hoverImage; }
- (void)mouseExited:(NSEvent *)e { if (self.restImage) self.image = self.restImage; }
@end
static void ql_bar(NSView *bar, BOOL sl) {
    NSHashTable *hid = objc_getAssociatedObject(bar, &kHiddenKey);
    if (!hid) { hid = [NSHashTable weakObjectsHashTable]; objc_setAssociatedObject(bar, &kHiddenKey, hid, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    if (!sl) { for (NSView *v in hid) v.hidden = NO; [hid removeAllObjects]; return; }
    for (NSView *v in bar.subviews)
        if (!v.hidden && !objc_getAssociatedObject(v, &kOursKey)) { v.hidden = YES; [hid addObject:v]; }   // its left-aligned title too: ours is centred
}
static BOOL ql_framed(NSView *pv) {                           // a picture, a movie, a PDF, an extension's…: SL's 1-pt border, the panel sized to it
    SEL sb = NSSelectorFromString(@"sizingDisplayBundle");    // (not the HUD's own icon + text previews, generic and audio, or a text page)
    id b = [pv respondsToSelector:sb] ? ((id (*)(id, SEL))objc_msgSend)(pv, sb) : nil;
    return (b && !ql_is(b, "QLImageAndTextDisplayBundle") && !ql_is(b, "QLTextDisplayBundle")) || (pv && ql_find(pv, "NSRemoteView"));
}
static void ql_style(NSView *bg) {
    NSWindow *w = bg.window;
    BOOL sl = ql_panel(w);
    if (!w || (!sl && !objc_getAssociatedObject(bg, &kOrigKey))) return;
    TPSQLHUD *hud = nil;
    NSView *box = nil;
    for (NSView *v in bg.subviews) { if ([v isKindOfClass:TPSQLHUD.class]) hud = (TPSQLHUD *)v; else if (!box) box = v; }
    NSView *bar = nil, *content = nil, *first = nil;                   // the content: the box's view holding the preview
    for (NSView *v in box.subviews) {
        if (ql_is(v, "QLPreviewTitleBarView")) bar = v;
        else if (![v isKindOfClass:NSButton.class] && !objc_getAssociatedObject(v, &kOursKey) && ![v isKindOfClass:TPSQLGrip.class]) {
            if (!first) first = v;
            if (!content && ql_find(v, "QLPreviewView")) content = v;
        }
    }
    if (!content) content = first;
    if (!box || !bar || !content) return;
    objc_setAssociatedObject(bg, &kOrigKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!hud) {
        hud = [[TPSQLHUD alloc] initWithFrame:bg.bounds];
        hud.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [bg addSubview:hud positioned:NSWindowBelow relativeTo:nil];
    }
    hud.hidden = !sl;
    if (!NSEqualRects(hud.frame, bg.bounds)) hud.frame = bg.bounds;
    hud.needsDisplay = YES;
    static NSImage *clear;
    if (!clear) { clear = [NSImage imageWithSize:NSMakeSize(1, 1) flipped:NO drawingHandler:^BOOL(NSRect r) { return YES; }]; }
    NSVisualEffectView *vev = [bg isKindOfClass:NSVisualEffectView.class] ? (NSVisualEffectView *)bg : nil;
    if (vev && (vev.maskImage == clear) != sl) vev.maskImage = sl ? clear : nil;
    NSScrollView *text = (NSScrollView *)ql_find(content, "QLTextScrollView");
    BOOL doc = text != nil;
    if (doc) ql_text_hook();
    if (sl && doc) ql_text(text);
    hud.strip = sl && doc;
    BOOL framed = !doc && ql_framed(ql_find(content, "QLPreviewView"));
    NSView *mc = sl && !doc ? ql_av_container(content) : nil;
    TPSQLAudioView *av = mc ? ql_audio(mc) : nil;
    BOOL audio = av != nil;                                     // audio or a movie: SL's play | full screen band
    if (audio && !av.movie) framed = NO;                        // AVKit's view inside reads as an extension's
    hud.audio = audio;
    NSString *seen = [NSString stringWithFormat:@"content %s doc %d framed %d audio %d sl %d clip %d", object_getClassName(content), doc, framed, audio, sl, content.layer.masksToBounds];
    if (![objc_getAssociatedObject(bg, &kSeenKey) isEqual:seen]) {   // a state change, not every frame of a resize
        objc_setAssociatedObject(bg, &kSeenKey, seen, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ql_log([NSString stringWithFormat:@"style: %@ %@", seen, NSStringFromRect(content.frame)]);
    }
    BOOL movie = audio && av.movie;                             // a movie: SL's progress row between the picture and the band (the panel's, not the preview's: Quick Look fits its own view to the picture)
    ql_constraints(box, bar, content, sl, kQLBand + (movie ? 16 : 0), doc || framed ? 1 : 0);   // every preview ends at the band's top
    TPSQLTimeSlider *row = objc_getAssociatedObject(bg, &kRowKey), *mine = movie ? objc_getAssociatedObject(av, &kRowKey) : nil;
    if (row != mine) { [row removeFromSuperview]; objc_setAssociatedObject(bg, &kRowKey, mine, OBJC_ASSOCIATION_RETAIN_NONATOMIC); row = mine; }
    if (row) {
        if (row.superview != box) [box addSubview:row];
        NSRect rf = NSMakeRect(1, box.isFlipped ? NSHeight(box.bounds) - kQLBand - 16 : kQLBand, NSWidth(box.bounds) - 2, 16);
        if (!NSEqualRects(row.frame, rf)) row.frame = rf;
        row.autoresizingMask = NSViewWidthSizable | (box.isFlipped ? NSViewMinYMargin : NSViewMaxYMargin);
    }
    NSButton *close = ql_button(bar, @selector(close)), *full = ql_button(bar, @selector(enterFullscreen:));
    ql_bar(bar, sl);
    NSButton *hit = objc_getAssociatedObject(bg, &kCloseKey);
    if (!hit && close) {
        hit = [[TPSHUDButton alloc] initWithFrame:NSZeroRect];
        static NSImage *light, *dark;                                            // SL's ×: under the pointer the same disc, alpha × 1.22 (VM fit); darker while held
        NSImage *x = [TPSCarousel pixelArt:@"qlclose"];
        if (!light && x) {
            NSImage *(^shade)(CGFloat, CGFloat) = ^NSImage *(CGFloat k, CGFloat ink) {   // alpha scaled, not blended: the rim keeps its coverage; ink darkens light pixels
                NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:[x CGImageForProposedRect:NULL context:nil hints:nil]];
                for (NSInteger py = 0; py < rep.pixelsHigh; py++) for (NSInteger px = 0; px < rep.pixelsWide; px++) {
                    NSColor *c = [rep colorAtX:px y:py];                         // raw values, labelled calibrated: setColor takes only that back
                    CGFloat r = c.redComponent, g = c.greenComponent, b = c.blueComponent, f = (r + g + b) / 3 > 0.5 ? ink : 1;
                    [rep setColor:[NSColor colorWithCalibratedRed:r * f green:g * f blue:b * f alpha:MIN(1, c.alphaComponent * k)] atX:px y:py];
                }
                NSImage *i = [[NSImage alloc] initWithSize:x.size]; [i addRepresentation:rep]; return i;
            };
            light = shade(1.22, 1); dark = shade(1.18, 0.65);                    // dark keeps the held fill as it was (35 % darker, alpha .78)
        }
        hit.bordered = NO; hit.title = @""; hit.imagePosition = NSImageOnly; hit.imageScaling = NSImageScaleNone;
        hit.image = x; hit.alternateImage = dark;
        ((TPSHUDButton *)hit).restImage = x; ((TPSHUDButton *)hit).hoverImage = light;
        [hit setButtonType:NSButtonTypeMomentaryChange];
        hit.target = close; hit.action = @selector(performClick:);
        objc_setAssociatedObject(hit, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [bar addSubview:hit];
        objc_setAssociatedObject(bg, &kCloseKey, hit, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    hit.hidden = !sl;
    hit.frame = bar.isFlipped ? NSMakeRect(5, 3, 13, 13) : NSMakeRect(5, NSHeight(bar.bounds) - 16, 13, 13);
    [TPSCarousel letClicksThrough:hit];                                           // Quick Look adds its recognizers after the button exists
    NSButton *fs = objc_getAssociatedObject(bg, &kFullKey);
    if (!fs && full) {
        fs = [[TPSHUDButton alloc] initWithFrame:NSMakeRect(0, 0, 29, 27)];
        fs.bordered = NO; fs.title = @""; fs.imagePosition = NSImageOnly; fs.imageScaling = NSImageScaleNone;
        fs.image = [TPSCarousel pixelArt:@"qlfullscreen"];
        [fs setButtonType:NSButtonTypeMomentaryChange];
        fs.target = full; fs.action = @selector(performClick:);
        fs.autoresizingMask = NSViewMinXMargin | NSViewMaxXMargin | (box.isFlipped ? NSViewMinYMargin : NSViewMaxYMargin);
        [box addSubview:fs positioned:NSWindowAbove relativeTo:nil];
        objc_setAssociatedObject(bg, &kFullKey, fs, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    fs.hidden = !sl;
    NSRect want = NSMakeRect(audio ? floor(NSWidth(box.bounds) / 2) + 15 : floor((NSWidth(box.bounds) - 29) / 2) + 1, box.isFlipped ? NSHeight(box.bounds) - 9 - 27 : 9, 29, 27);
    if (!NSEqualRects(fs.frame, want)) fs.frame = want;
    [TPSCarousel letClicksThrough:fs];
    if (box.subviews.lastObject != fs) [box addSubview:fs positioned:NSWindowAbove relativeTo:nil];
    NSButton *pl = objc_getAssociatedObject(bg, &kPlayKey);       // SL's band for audio: play | full screen
    if (!pl && audio) {
        pl = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 30, 30)];
        pl.bordered = NO; pl.title = @""; pl.imagePosition = NSImageOnly; pl.imageScaling = NSImageScaleNone;
        [pl setButtonType:NSButtonTypeMomentaryChange]; pl.image = [TPSCarousel pixelArt:@"ql-play"];
        pl.target = TPSQLAudioView.class; pl.action = @selector(bandPlay:);
        [box addSubview:pl positioned:NSWindowAbove relativeTo:nil];
        objc_setAssociatedObject(bg, &kPlayKey, pl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    pl.hidden = !audio;
    if (pl) { want = NSMakeRect(floor(NSWidth(box.bounds) / 2) - 45, box.isFlipped ? NSHeight(box.bounds) - 8 - 30 : 8, 30, 30); if (!NSEqualRects(pl.frame, want)) pl.frame = want; }
    TPSQLGrip *grip = objc_getAssociatedObject(bg, &kGripKey);
    if (!grip) {
        grip = [[TPSQLGrip alloc] initWithFrame:NSZeroRect];
        grip.autoresizingMask = NSViewMinXMargin | (box.isFlipped ? NSViewMinYMargin : NSViewMaxYMargin);
        [box addSubview:grip positioned:NSWindowBelow relativeTo:fs];
        objc_setAssociatedObject(bg, &kGripKey, grip, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    grip.hidden = !sl;
    want = NSMakeRect(NSWidth(box.bounds) - 15, box.isFlipped ? NSHeight(box.bounds) - 15 : 5, 10, 10);   // 5 in from the corner
    if (!NSEqualRects(grip.frame, want)) grip.frame = want;
    TPSQLFooterLabel *tip = objc_getAssociatedObject(bg, &kTipKey);
    if (!tip && fs) {
        tip = [[TPSQLFooterLabel alloc] initWithFrame:box.bounds];
        tip.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [box addSubview:tip positioned:NSWindowBelow relativeTo:fs];
        objc_setAssociatedObject(bg, &kTipKey, tip, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    tip.button = fs; tip.play = audio ? pl : nil; tip.bundle = av.bundle; tip.hidden = !sl;
    if (tip && !NSEqualRects(tip.frame, box.bounds)) tip.frame = box.bounds;
    if (row && [box.subviews indexOfObject:tip] < [box.subviews indexOfObject:row]) [box addSubview:tip positioned:NSWindowAbove relativeTo:row];   // SL's label is a window over the panel
    if (sl && tip) ql_hover_watch(tip);
    content.wantsLayer = YES;                                   // nothing in a preview reaches the band: past its frame it's cut
    content.layer.cornerRadius = 0;
    content.clipsToBounds = sl;                                 // AppKit derives layer.masksToBounds from this (and !shadow)
    [w invalidateShadow];
}

static BOOL ql_av_local(void) {                                // off: defaults write com.apple.finder TPSQuickLookRemoteAV -bool YES (Sequoia's sandboxed player, stock look)
    return ![NSUserDefaults.standardUserDefaults boolForKey:@"TPSQuickLookRemoteAV"] && [TPSCarousel pixelArt:@"ql-play"] != nil;
}
// Movie.qldisplay calls AVKit API that raises outside Quick Look's own processes (AVKitGlobalSettings isQuickLook, by bundle
// id): this process says yes too. NO = the hook isn't in, and the movie bundle stays remote.
static BOOL ql_av_prepare(void) {
    static BOOL ok; static dispatch_once_t once;
    dispatch_once(&once, ^{
        dlopen("/System/Library/Frameworks/AVKit.framework/AVKit", RTLD_LAZY);
        Class gs = objc_getClass("AVKitGlobalSettings");
        Method m = gs ? class_getInstanceMethod(gs, NSSelectorFromString(@"isQuickLook")) : NULL;
        if (m && !strcmp(method_getTypeEncoding(m), "B16@0:8")) { method_setImplementation(m, imp_implementationWithBlock(^BOOL(id me) { return YES; })); ok = YES; }
        ql_log([NSString stringWithFormat:@"movies in-process: AVKit isQuickLook %@", ok ? @"answered here" : @"NOT hooked (movies stay remote)"]);
    });
    return ok;
}
// the picture's pixel size for the panel's shape: read off the main thread when the item (and its neighbours) arrive, kept 10 s
static NSCache *ql_px_cache(void) { static NSCache *c; static dispatch_once_t once; dispatch_once(&once, ^{ c = [NSCache new]; c.countLimit = 256; }); return c; }
static NSURL *ql_px_url(id item) {                              // a file that can be a picture (by its extension; none or unknown: maybe)
    SEL us = NSSelectorFromString(@"previewItemURL");
    NSURL *u = [item respondsToSelector:us] ? ((id (*)(id, SEL))objc_msgSend)(item, us) : nil;
    if (![u isKindOfClass:NSURL.class] || !u.isFileURL) return nil;
    UTType *t = u.pathExtension.length ? [UTType typeWithFilenameExtension:u.pathExtension] : nil;
    return !t || t.dynamic || [t conformsToType:UTTypeImage] ? u : nil;
}
static NSArray *ql_px_fresh(NSURL *u) { NSArray *e = [ql_px_cache() objectForKey:u.absoluteString]; return e && CFAbsoluteTimeGetCurrent() - [e[2] doubleValue] < 10 ? e : nil; }
static CGSize ql_px_read(NSURL *u) {                            // EXIF-turned; zero for anything ImageIO can't size
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
    NSDictionary *pr = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : nil;
    if (src) CFRelease(src);
    CGFloat iw = [pr[(id)kCGImagePropertyPixelWidth] doubleValue], ih = [pr[(id)kCGImagePropertyPixelHeight] doubleValue];
    if ([pr[(id)kCGImagePropertyOrientation] intValue] >= 5) { CGFloat t = iw; iw = ih; ih = t; }
    [ql_px_cache() setObject:@[@(iw), @(ih), @(CFAbsoluteTimeGetCurrent())] forKey:u.absoluteString];
    return CGSizeMake(iw, ih);
}
static void ql_px_fetch(NSURL *u);
static CGSize ql_px(NSURL *u) {                                     // a stale entry is served and refreshed off the main thread; only a miss reads here
    if (!u) return CGSizeZero;
    NSArray *e = [ql_px_cache() objectForKey:u.absoluteString];
    if (!e) return ql_px_read(u);
    if (!ql_px_fresh(u)) ql_px_fetch(u);
    return CGSizeMake([e[0] doubleValue], [e[1] doubleValue]);
}
static void ql_px_fetch(NSURL *u) {
    static NSMutableSet *busy;
    if (!u || ql_px_fresh(u) || [busy containsObject:u.absoluteString]) return;
    if (!busy) busy = [NSMutableSet set];
    [busy addObject:u.absoluteString];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        ql_px_read(u);
        dispatch_async(dispatch_get_main_queue(), ^{ [busy removeObject:u.absoluteString]; });
    });
}
static void ql_px_ahead(NSWindow *panel, id item) {
    ql_px_fetch(ql_px_url(item));
    id ds = [panel respondsToSelector:@selector(dataSource)] ? ((id (*)(id, SEL))objc_msgSend)(panel, @selector(dataSource)) : nil;
    SEL ns = NSSelectorFromString(@"numberOfPreviewItemsInPreviewPanel:"), is = NSSelectorFromString(@"previewPanel:previewItemAtIndex:"), ci = NSSelectorFromString(@"currentPreviewItemIndex");
    if (![ds respondsToSelector:ns] || ![ds respondsToSelector:is] || ![panel respondsToSelector:ci]) return;
    NSInteger i = ((NSInteger (*)(id, SEL))objc_msgSend)(panel, ci), n = ((NSInteger (*)(id, SEL, id))objc_msgSend)(ds, ns, panel);
    for (NSInteger j = MAX(0, i - 2); j <= MIN(n - 1, i + 2); j++)
        if (j != i) ql_px_fetch(ql_px_url(((id (*)(id, SEL, id, NSInteger))objc_msgSend)(ds, is, panel, j)));
}
// the panel takes that band (and the borders) on top of the picture, which keeps its own shape and Quick Look's size
@interface TPS_QLPreviewView : NSView @end
@implementation TPS_QLPreviewView
- (void)layout {                                               // its preview (a remote view) can come after the panel's last layout
    ZKOrig(void);
    NSView *mc = ql_av_container(self);                        // audio, movies: SL's view in before the first draw (panel and full screen)
    if (mc) ql_audio(mc);
    if (ql_fullscreen(self.window)) {                          // SL's white page edge to edge (Option-Space never shows the panel)
        NSScrollView *t = (NSScrollView *)ql_find(self, "QLTextScrollView");
        if (t) { ql_text_hook(); ql_text(t); }
        return;
    }
    if (!ql_panel(self.window)) return;
    NSView *bg = self.window.contentView.superview.subviews.firstObject;
    if (ql_is(bg, "QLPreviewBackgroundView")) dispatch_async(dispatch_get_main_queue(), ^{ ql_style(bg); });
}
- (CGSize)optimalSizeFromCurrentSize:(CGSize)cur minSize:(CGSize)mn maxSize:(CGSize)mx defaultSize:(CGSize)df maxArea:(CGFloat)area screen:(NSScreen *)scr {
    CGSize s = ZKOrig(CGSize, cur, mn, mx, df, area, scr);
    SEL sb = NSSelectorFromString(@"sizingDisplayBundle");
    id sbun = [self respondsToSelector:sb] ? ((id (*)(id, SEL))objc_msgSend)(self, sb) : nil;
    if (ql_panel(self.window) && ql_is(sbun, "QLMusicDisplayBundle") && [TPSCarousel pixelArt:@"ql-play"])     // before the picture test: AVKit's view reads as remote
        return CGSizeMake(MIN(642 - 10, mx.width > 0 ? mx.width : 1e4), MIN(404 - 43, mx.height > 0 ? mx.height : 1e4));   // SL's audio panel less Sequoia's chrome
    if (!ql_panel(self.window) || !ql_framed(self) || s.width <= 0 || s.height <= 0) return s;
    if (ql_is(sbun, "QLMovieDisplayBundle") && ql_av_local()) {  // a movie: its own shape (Quick Look's size), SL's 16-pt progress row under it
        const CGFloat dw = 2 - 10, dh = kTitle + kQLBand + 16 - 43;
        CGFloat k = MIN(1, MIN(mx.width > 0 ? (mx.width - dw) / s.width : 1, mx.height > 0 ? (mx.height - dh) / s.height : 1));
        return CGSizeMake(round(s.width * k) + dw, round(s.height * k) + dh);
    }
    SEL cs = NSSelectorFromString(@"currentPreviewItem");
    CGSize px = ql_px(ql_px_url([self.window respondsToSelector:cs] ? ((id (*)(id, SEL))objc_msgSend)(self.window, cs) : nil));
    CGFloat iw = px.width, ih = px.height;
    if (iw > 0 && ih > 0) s = iw / ih > s.width / s.height ? CGSizeMake(s.width, s.width * ih / iw) : CGSizeMake(s.height * iw / ih, s.height);   // a picture: its own shape (SL)
    const CGFloat dw = 2 - 10, dh = kTitle + kQLBand - 43;      // Sequoia adds its chrome (10 x 43) to this; SL's is borders + title + band
    CGFloat k = MIN(1, MIN(mx.width > 0 ? (mx.width - dw) / s.width : 1, mx.height > 0 ? (mx.height - dh) / s.height : 1));
    return CGSizeMake(round(s.width * k) + dw, round(s.height * k) + dh);
}
// Sequoia shows audio and movies from QuickLookUIService (a remote view Finder can't reach into). SL's player is ours, so in
// the panel those two bundles load here, as QuickLookUI still can (-enableRemotePreviews NO does the same for every bundle).
- (BOOL)shouldRemoteDisplayBundleID:(id)bid {
    if (ql_is(self, "QLPanelPreviewView") && [bid isKindOfClass:NSString.class] && ql_av_local()) {
        if ([bid isEqualToString:@"com.apple.qldisplay.Music"]) return NO;
        if ([bid isEqualToString:@"com.apple.qldisplay.Movie"] && ql_av_prepare()) return NO;
    }
    return ZKOrig(BOOL, bid);
}
- (void)_setPreviewItem:(id)item {                             // every item the panel shows passes here first
    if (NSThread.isMainThread && ql_panel(self.window)) ql_px_ahead(self.window, item);
    ZKOrig(void, item);
}
@end

@interface TPS_QLPreviewBackgroundView : NSVisualEffectView @end
@implementation TPS_QLPreviewBackgroundView
- (void)layout { ZKOrig(void); ql_style(self); }
@end

@implementation TPS_QLTextScrollView
- (void)layout { ZKOrig(void); if (ql_panel(self.window) || ql_fullscreen(self.window)) ql_text(self); }
- (void)tile {
    ZKOrig(void);
    if (!ql_panel(self.window) && !ql_fullscreen(self.window)) return;
    ql_text(self);
    NSView *bg = self.window.contentView.superview.subviews.firstObject;
    if (ql_is(bg, "QLPreviewBackgroundView")) dispatch_async(dispatch_get_main_queue(), ^{ ql_style(bg); });   // the strip
}
@end

// ---- full screen: SL's controls, a black round box with its exit and close (QuickLookUI 10.6's big-*-fullscreen art) and the
// hovered one's name over it; Sequoia's share / exit / close panel works underneath (until the art's in, Sequoia's stays)
@interface TPSQLFullscreenControls : NSView <TPSQLHover>
@property (weak) NSButton *exit, *close;                            // Sequoia's (alpha 0), clicked through
@property (weak) NSButton *exitArt, *closeArt, *playArt; @property (weak) TPSQLTimeSlider *slider;
@property (weak) NSView *hover; @property (copy) NSString *hoverLabel;
- (void)fit; - (void)audioTick;
@end
@implementation TPSQLFullscreenControls
- (BOOL)isFlipped { return YES; }
- (NSRect)box { BOOL a = gAudioFS != nil; CGFloat bw = a ? 360 : 153, bh = a ? 89 : 73;    // SL: x = mid - w/2, its top 146 up (audio grows down)
    return NSMakeRect(round((NSWidth(self.bounds) - bw) / 2), NSHeight(self.bounds) - bh, bw, bh); }
- (NSArray<NSView *> *)hoverTargets {
    NSMutableArray *a = [NSMutableArray array];
    if (self.playArt && !self.playArt.hidden) [a addObject:self.playArt];
    if (self.exitArt) [a addObject:self.exitArt];
    if (self.closeArt) [a addObject:self.closeArt];
    return a;
}
- (NSString *)labelFor:(NSView *)b {                                // Sequoia's own (localized) names for the buttons ours click
    if (b == self.playArt) return ql_bool(gAudioFS.bundle, @"playing") ? @"Pause" : @"Play";
    id q = b == self.exitArt ? self.exit : self.close;
    NSString *t = [q respondsToSelector:@selector(title)] ? [q title] : nil;
    if (!t.length && [q respondsToSelector:@selector(toolTip)]) t = [q toolTip];
    return t.length ? t : b == self.exitArt ? @"Exit Full Screen" : @"Close";
}
- (void)place {                                                     // SL (1x), 37 down the box: exit 41.5, close 111 in; audio: play 103, exit 188, close 257
    TPSQLAudioView *a = gAudioFS; NSRect box = [self box];
    NSButton *bs[3] = {self.playArt, self.exitArt, self.closeArt}; CGFloat cx[3] = {103, a ? 188 : 41.5, a ? 257 : 111};
    for (int i = 0; i < 3; i++) { NSButton *b = bs[i]; if (!b) continue; NSSize z = b.image.size;
        NSRect f = NSMakeRect(round(NSMinX(box) + cx[i] - z.width / 2), round(NSMinY(box) + 37 - z.height / 2), z.width, z.height);
        if (!NSEqualRects(b.frame, f)) b.frame = f; }
    self.playArt.hidden = self.slider.hidden = !a;
    self.slider.bundle = a.bundle;
    NSRect sf = NSMakeRect(NSMinX(box) + 1, NSMinY(box) + 72, 358, 16);
    if (self.slider && !NSEqualRects(self.slider.frame, sf)) self.slider.frame = sf;
    self.slider.clip = [NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(NSInsetRect(box, 0.5, 0.5), -NSMinX(sf), -NSMinY(sf)) xRadius:10 yRadius:10];
}
- (void)fit { if (!NSEqualRects(self.frame, self.superview.bounds)) self.frame = self.superview.bounds; [self place]; self.needsDisplay = YES; ql_hover_watch(self); }
- (void)audioTick {
    NSImage *i = [TPSCarousel pixelArt:ql_bool(gAudioFS.bundle, @"playing") ? @"qlfs-pause" : @"qlfs-play"];
    if (i && self.playArt.image != i) self.playArt.image = i;
    [self.slider tick];
}
- (void)viewDidMoveToWindow {                                       // the theme frame doesn't resize views it doesn't own; Sequoia fades the panel out and back
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (!self.window) return;
    self.superview.postsFrameChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fit) name:NSViewFrameDidChangeNotification object:self.superview];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(fit) name:NSWindowDidChangeOcclusionStateNotification object:self.window];
}
- (void)drawRect:(NSRect)r {                                        // SL's QLFullscreenView: radius 10, black 59 %, a 1-px grey 0.3 edge at 70 %
    NSRect box = [self box];
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 0.5, 0.5) xRadius:10 yRadius:10];
    [[NSColor colorWithWhite:0 alpha:0.59] setFill]; [p fill];
    [[NSColor colorWithWhite:0.3 alpha:0.7] setStroke]; [p stroke];
    if (gAudioFS) {                                                 // play | exit, a white 90 % separator between
        [[NSColor colorWithWhite:1 alpha:0.9] setFill];
        NSRectFillUsingOperation(NSMakeRect(NSMinX(box) + 145, NSMinY(box) + 9, 1, 55), NSCompositingOperationSourceOver);
    }
    if (self.hover && self.hoverLabel.length) ql_label(self, self.hoverLabel, NSMidX(self.hover.frame), NSMinY(box) - 13, NO);
}
@end
static TPSQLFullscreenControls *ql_fs_ours(NSWindow *w) {
    if (!ql_is(w, "QLFullscreenControlsPanel")) return nil;
    for (NSView *v in w.contentView.superview.subviews) if ([v isKindOfClass:TPSQLFullscreenControls.class]) return (TPSQLFullscreenControls *)v;
    return nil;
}
@interface TPS_QLControlCommon : NSObject @end
@implementation TPS_QLControlCommon
- (void)_showTooltipWithText:(id)t {                               // Sequoia's label for the invisible twin of ours: ours draws it
    SEL qs = NSSelectorFromString(@"qlcontrol"), cs = NSSelectorFromString(@"control");
    id q = [self respondsToSelector:qs] ? ((id (*)(id, SEL))objc_msgSend)(self, qs) : nil;
    id v = [q respondsToSelector:cs] ? ((id (*)(id, SEL))objc_msgSend)(q, cs) : nil;
    if ([v isKindOfClass:NSView.class] && ql_fs_ours(((NSView *)v).window)) return;
    ZKOrig(void, t);
}
@end
static void ql_fs_controls(NSView *container) {
    NSImage *ex = [TPSCarousel pixelArt:@"qlfs-exit"], *cl = [TPSCarousel pixelArt:@"qlfs-close"];
    NSView *content = container.window.contentView, *host = content.superview;   // the content (its HUD) is pinned to Sequoia's width and faded out
    if (!ex || !cl || !host) return;
    NSMutableArray<NSButton *> *bs = [NSMutableArray array];
    NSMutableArray *q = [NSMutableArray arrayWithObject:container];
    while (q.count) { NSView *v = q.firstObject; [q removeObjectAtIndex:0]; if (ql_is(v, "QLControlButton")) [bs addObject:(NSButton *)v]; [q addObjectsFromArray:v.subviews]; }
    [bs sortUsingComparator:^NSComparisonResult(NSView *a, NSView *b) { return [@(NSMinX([a convertRect:a.bounds toView:nil])) compare:@(NSMinX([b convertRect:b.bounds toView:nil]))]; }];
    if (bs.count < 2) return;
    TPSQLFullscreenControls *c = nil;
    for (NSView *v in host.subviews) if ([v isKindOfClass:TPSQLFullscreenControls.class]) c = (TPSQLFullscreenControls *)v;
    if (!c) {
        c = [[TPSQLFullscreenControls alloc] initWithFrame:NSZeroRect];
        NSButton *(^mk)(NSImage *) = ^NSButton *(NSImage *img) {
            NSButton *b = [NSButton buttonWithImage:img target:nil action:@selector(performClick:)];
            b.bordered = NO; b.imageScaling = NSImageScaleNone; [b setButtonType:NSButtonTypeMomentaryChange];
            [c addSubview:b]; return b;
        };
        c.exitArt = mk(ex); c.closeArt = mk(cl);
        NSImage *pi = [TPSCarousel pixelArt:@"qlfs-play"];
        if (pi) { NSButton *pb = mk(pi); pb.target = TPSQLAudioView.class; pb.action = @selector(fsPlay:); pb.hidden = YES; c.playArt = pb; }
        TPSQLTimeSlider *ts = [[TPSQLTimeSlider alloc] initWithFrame:NSZeroRect];
        ts.hidden = YES; [c addSubview:ts]; c.slider = ts;
        [host addSubview:c positioned:NSWindowAbove relativeTo:nil];
    }
    gFSControls = c;
    c.exit = bs[bs.count - 2]; c.close = bs.lastObject;
    c.exitArt.target = c.exit; c.closeArt.target = c.close;
    for (NSButton *b in bs) {                                       // Sequoia's exit / close stay (unseen) to be clicked through; its share goes
        if (b == c.exit || b == c.close) { if (b.alphaValue > 0) b.alphaValue = 0; } else if (!b.hidden) b.hidden = YES;
    }
    q = [NSMutableArray arrayWithObject:content];
    while (q.count) { NSView *v = q.firstObject; [q removeObjectAtIndex:0]; [q addObjectsFromArray:v.subviews];
        if (ql_is(v, "QLPreviewControlSeparator") && !v.hidden) v.hidden = YES;
        if (ql_is(v, "QLTimeSlider") && !v.hidden) v.hidden = YES;       // Sequoia's own (needsPlayControl): ours is in the box
        if (ql_is(v, "QLModernAquaHUDBackgroudView") && v.alphaValue > 0) v.alphaValue = 0; }
    [c fit];
}
@interface TPS_QLControlsContainerView : NSView @end
@implementation TPS_QLControlsContainerView
- (void)layout { ZKOrig(void); if (ql_is(self.window, "QLFullscreenControlsPanel")) ql_fs_controls(self); }
@end
static NSRect ql_fs_panel_frame(NSWindow *w, NSRect f) {                 // SL's box: 73 up from the screen's bottom, its label above
    if (![TPSCarousel pixelArt:@"qlfs-exit"] || ![TPSCarousel pixelArt:@"qlfs-close"]) return f;
    NSScreen *s = w.screen ?: NSScreen.mainScreen;
    if (gAudioFS) return NSMakeRect(round(NSMidX(s.frame) - 180), NSMinY(s.frame) + 57, 360, 89 + 34);   // audio's 360 x 89 box, its top where the document box's is
    return NSMakeRect(round(NSMidX(s.frame) - 160), NSMinY(s.frame) + 73, 320, 73 + 34);   // wide enough for "Exit Full Screen" over its button
}
@interface TPS_QLFullscreenControlsPanel : NSWindow @end
@implementation TPS_QLFullscreenControlsPanel
- (void)setFrame:(NSRect)f display:(BOOL)d { ZKOrig(void, ql_fs_panel_frame(self, f), d); }
- (void)setFrame:(NSRect)f display:(BOOL)d animate:(BOOL)a { ZKOrig(void, ql_fs_panel_frame(self, f), d, a); }
@end

@interface TPS_QLPreviewTitleBarView : NSStackView @end
@implementation TPS_QLPreviewTitleBarView
- (void)layout { ZKOrig(void); if (objc_getAssociatedObject(self, &kHiddenKey)) ql_bar(self, ql_panel(self.window)); }
@end

@interface TPS_QLPreviewPanel : NSPanel @end
@implementation TPS_QLPreviewPanel
- (void)setStyleMask:(NSWindowStyleMask)m {                 // in and out of full screen
    ZKOrig(void, m);
    NSView *bg = self.contentView.superview.subviews.firstObject;
    if (ql_is(bg, "QLPreviewBackgroundView")) ql_style(bg);
}
@end

// ---- Cover Flow: the panel zooms out of (and back into) the selected cover, as SL's did; anything else keeps Finder's answer ----
static NSView *ql_cover_pane(id ctl, NSWindow *panel, id item, NSURL **url) {
    SEL a = NSSelectorFromString(@"activeViewController"), us = NSSelectorFromString(@"previewItemURL");
    if (!ql_panel(panel) || ql_bool(panel, @"isInFullScreenMode") || ![ctl respondsToSelector:a] || ![item respondsToSelector:us]) return nil;
    id vc = ((id (*)(id, SEL))objc_msgSend)(ctl, a);
    NSView *host = [vc isKindOfClass:NSViewController.class] ? ((NSViewController *)vc).viewIfLoaded : nil;   // the gallery's hidden filmstrip
    *url = ((id (*)(id, SEL))objc_msgSend)(item, us);
    return host.superview && [*url isKindOfClass:NSURL.class] ? tps_find_carousel(host.superview) : nil;
}
static BOOL ql_column_zoom_ok;
static __weak id ql_zoom_item;
static NSView *ql_visible(NSView *icon) {
    NSRect vis = [icon isKindOfClass:NSView.class] && !icon.isHiddenOrHasHiddenAncestor && icon.window.isVisible && !icon.window.isMiniaturized ? NSIntersectionRect(icon.visibleRect, icon.bounds) : NSZeroRect;
    return NSWidth(icon.bounds) * NSHeight(icon.bounds) > 0 && NSWidth(vis) * NSHeight(vis) >= 0.5 * NSWidth(icon.bounds) * NSHeight(icon.bounds) ? icon : nil;
}
static NSView *ql_list_icon(NSViewController *vc, NSURL *u) {
    NSOutlineView *ov = nil;
    NSMutableArray<NSView *> *q = vc.viewIfLoaded ? [NSMutableArray arrayWithObject:vc.viewIfLoaded] : nil;
    while (q.count && !ov) { NSView *v = q.firstObject; [q removeObjectAtIndex:0]; if (lv_is(v, "TListView")) ov = (NSOutlineView *)v; else [q addObjectsFromArray:v.subviews]; }
    if (!ov) return nil;
    NSInteger col = ov.outlineTableColumn ? (NSInteger)[ov.tableColumns indexOfObject:ov.outlineTableColumn] : 0;
    NSString *name = [NSFileManager.defaultManager displayNameAtPath:u.path];
    NSIndexSet *sel = ov.selectedRowIndexes;
    __block NSView *icon = nil;
    [sel enumerateIndexesUsingBlock:^(NSUInteger r, BOOL *stop) {
        NSTableCellView *cell = col >= 0 && col < ov.numberOfColumns ? [ov viewAtColumn:col row:(NSInteger)r makeIfNecessary:NO] : nil;
        if (sel.count > 1 && !([cell respondsToSelector:@selector(textField)] && [cell.textField.stringValue isEqualToString:name])) return;
        icon = lv_icon_view(cell); *stop = YES;
    }];
    NSView *ok = ql_visible(icon);
    static int n;
    if (n++ < 40) ql_log([NSString stringWithFormat:@"zoom: list %@ (%lu selected) -> %@", u.lastPathComponent, (unsigned long)sel.count, ok ? @"ours" : icon ? @"Finder's (icon hidden)" : @"Finder's (no row)"]);
    return ok;
}
static NSView *ql_row_icon(id ctl, NSWindow *panel, id item) {
    SEL a = NSSelectorFromString(@"activeViewController"), us = NSSelectorFromString(@"previewItemURL"), ix = NSSelectorFromString(@"indexForNode:getColumn:"),
        cs = NSSelectorFromString(@"columnView"), bt = NSSelectorFromString(@"browserTableViewAtIndex:"), fs = NSSelectorFromString(@"iconFrameForNode:");
    if (!ql_panel(panel) || ql_bool(panel, @"isInFullScreenMode") || ![ctl respondsToSelector:a] || ![item respondsToSelector:us]) return nil;
    id vc = ((id (*)(id, SEL))objc_msgSend)(ctl, a);
    NSURL *u = ((id (*)(id, SEL))objc_msgSend)(item, us);
    if (ql_is(vc, "TListViewController") && [vc isKindOfClass:NSViewController.class] && [u isKindOfClass:NSURL.class] && u.isFileURL) return ql_list_icon(vc, u);
    if (!ql_column_zoom_ok || !ql_is(vc, "TColumnViewController") || ![u isKindOfClass:NSURL.class] || !u.isFileURL || !tps_nodes_ok()) return nil;
    struct TFENode node = {tps_node_for_url(u)};
    if (!node.ref) return nil;
    long long col = -1; NSUInteger row = NSNotFound; NSRect ff = NSZeroRect;
    @try {
        row = ((NSUInteger (*)(id, SEL, const struct TFENode *, long long *))objc_msgSend)(vc, ix, &node, &col);
        ff = ((NSRect (*)(id, SEL, const struct TFENode *))objc_msgSend)(vc, fs, &node);
    } @catch (__unused NSException *e) { row = NSNotFound; }
    tps_node_release(node.ref);
    NSView *cv = ((id (*)(id, SEL))objc_msgSend)(vc, cs);
    NSTableView *tv = row != NSNotFound && col >= 0 && [cv respondsToSelector:bt] ? ((id (*)(id, SEL, long long))objc_msgSend)(cv, bt, col) : nil;
    NSView *icon = [tv isKindOfClass:NSTableView.class] && (NSInteger)row < tv.numberOfRows ? lv_icon_view([tv viewAtColumn:0 row:(NSInteger)row makeIfNecessary:NO]) : nil;
    NSRect vis = [icon isKindOfClass:NSView.class] && !icon.isHiddenOrHasHiddenAncestor && icon.window.isVisible && !icon.window.isMiniaturized ? NSIntersectionRect(icon.visibleRect, icon.bounds) : NSZeroRect;
    BOOL ok = NSWidth(icon.bounds) * NSHeight(icon.bounds) > 0 && NSWidth(vis) * NSHeight(vis) >= 0.5 * NSWidth(icon.bounds) * NSHeight(icon.bounds);
    static int n; static NSURL *seen;                           // why Finder declined: its iconFrameForNode: and that frame's share of its visibleRect
    NSRect fv = NSIntersectionRect(ff, cv.visibleRect);
    if (![seen isEqual:u] && n++ < 12) { seen = u; ql_log([NSString stringWithFormat:@"zoom: column %@ row %ld col %lld visible %.2f -> %@ (Finder's icon frame %@, %.2f in view)", u.lastPathComponent, (long)row, col,
                          NSWidth(icon.bounds) * NSHeight(icon.bounds) > 0 ? NSWidth(vis) * NSHeight(vis) / (NSWidth(icon.bounds) * NSHeight(icon.bounds)) : 0, ok ? @"ours" : @"Finder's",
                          NSStringFromRect(ff), NSWidth(ff) * NSHeight(ff) > 0 ? NSWidth(fv) * NSHeight(fv) / (NSWidth(ff) * NSHeight(ff)) : 0]); }
    return ok ? icon : nil;
}
@interface TPS_TQLPreviewWindowController : NSObject @end
@implementation TPS_TQLPreviewWindowController
- (NSRect)previewPanel:(NSWindow *)p sourceFrameOnScreenForPreviewItem:(id)item {
    NSURL *u = nil; NSView *car = ql_cover_pane(self, p, item, &u);
    NSRect r = car ? [TPSCarousel coverZoomRect:car url:u] : NSZeroRect;
    static int n;
    if (car && n++ < 8) ql_log([NSString stringWithFormat:@"zoom: cover %@ for %@", NSStringFromRect(r), u.lastPathComponent]);
    ql_zoom_item = nil;
    if (!NSIsEmptyRect(r)) return r;
    r = ZKOrig(NSRect, p, item);
    NSView *icon = !car ? ql_row_icon(self, p, item) : nil;     // column view: ours whenever the row shows (Finder's is zero, or off the swapped open-folder icon)
    static int m;
    if (icon && !NSIsEmptyRect(r) && m++ < 8) ql_log([NSString stringWithFormat:@"zoom: column overrides Finder's %@", NSStringFromRect(r)]);
    if (icon) ql_zoom_item = item;                              // our rect: our image with it, whatever Finder's
    return icon ? [icon.window convertRectToScreen:[icon convertRect:icon.bounds toView:nil]] : r;
}
- (id)previewPanel:(NSWindow *)p transitionImageForPreviewItem:(id)item contentRect:(NSRect *)cr {
    NSURL *u = nil; NSView *car = ql_cover_pane(self, p, item, &u);
    NSImage *i = car ? [TPSCarousel coverZoomImage:car url:u] : nil;
    if (!i) {
        id f = item && item == ql_zoom_item ? nil : ZKOrig(id, p, item, cr);
        NSView *icon = f || car ? nil : ql_row_icon(self, p, item);
        if (!icon) return f;
        i = [icon respondsToSelector:@selector(image)] ? [((id (*)(id, SEL))objc_msgSend)(icon, @selector(image)) copy] : nil;
        if (![i isKindOfClass:NSImage.class]) i = [NSWorkspace.sharedWorkspace iconForFile:u.path];
        i.size = icon.bounds.size;                              // the row's 16 pt (the open-folder art is a 512-pt icns)
    }
    if (cr) *cr = (NSRect){NSZeroPoint, i.size};
    return i;
}
@end
static void ql_cover_zoom_install(void) {                       // Finder's encodings exactly, or Finder's zoom stays
    Class c = objc_getClass("TQLPreviewWindowController");
    Method f = c ? class_getInstanceMethod(c, NSSelectorFromString(@"previewPanel:sourceFrameOnScreenForPreviewItem:")) : NULL;
    Method t = c ? class_getInstanceMethod(c, NSSelectorFromString(@"previewPanel:transitionImageForPreviewItem:contentRect:")) : NULL;
    BOOL ok = f && t && !strcmp(method_getTypeEncoding(f), "{CGRect={CGPoint=dd}{CGSize=dd}}32@0:8@16@24")
                     && !strcmp(method_getTypeEncoding(t), "@40@0:8@16@24^{CGRect={CGPoint=dd}{CGSize=dd}}32") && ZKSwizzle(TPS_TQLPreviewWindowController, TQLPreviewWindowController);
    ql_log([NSString stringWithFormat:@"install: Cover Flow zoom %@ (%s / %s)", ok ? @"OK" : @"FAILED", f ? method_getTypeEncoding(f) : "missing", t ? method_getTypeEncoding(t) : "missing"]);
    Class vc = objc_getClass("TColumnViewController"), cv = objc_getClass("TColumnView");
    Method ix = vc ? class_getInstanceMethod(vc, NSSelectorFromString(@"indexForNode:getColumn:")) : NULL, fr = vc ? class_getInstanceMethod(vc, NSSelectorFromString(@"iconFrameForNode:")) : NULL;
    Method bt = cv ? class_getInstanceMethod(cv, NSSelectorFromString(@"browserTableViewAtIndex:")) : NULL;
    ql_column_zoom_ok = ok && ix && fr && bt && !strcmp(method_getTypeEncoding(ix), "Q32@0:8r^{TFENode=^{OpaqueNodeRef}}16^q24")
                     && !strcmp(method_getTypeEncoding(fr), "{CGRect={CGPoint=dd}{CGSize=dd}}24@0:8r^{TFENode=^{OpaqueNodeRef}}16") && !strcmp(method_getTypeEncoding(bt), "@24@0:8q16");
    ql_log([NSString stringWithFormat:@"install: column zoom %@ (%s / %s / %s)", ql_column_zoom_ok ? @"OK" : @"FAILED", ix ? method_getTypeEncoding(ix) : "missing",
            fr ? method_getTypeEncoding(fr) : "missing", bt ? method_getTypeEncoding(bt) : "missing"]);
}

// ---- the generic preview: SL's icon at 256 (36, 23 into the content), its text 20 after in Lucida (bold 20 / 14) ----
// QL lays the layer out before it's in a window, so its display bundle (its document's preview view is the panel's) says
static char kSLKey;
static NSWindow *ql_layer_window(CALayer *l) {
    for (CALayer *s = l; s; s = s.superlayer) if ([s.delegate isKindOfClass:NSView.class]) return ((NSView *)s.delegate).window;
    return nil;
}
static CALayer *ql_ivar(id o, const char *name) { Ivar iv = class_getInstanceVariable(object_getClass(o), name); return iv ? object_getIvar(o, iv) : nil; }
static BOOL ql_layer_sl(CALayer *l) {
    NSWindow *w = ql_layer_window(l);
    return [objc_getAssociatedObject(l, &kSLKey) boolValue] && (!w || ql_panel(w) || ql_fullscreen(w));
}
static BOOL ql_bundle_sl(id bundle) {
    id owner = [bundle respondsToSelector:@selector(owner)] ? ((id (*)(id, SEL))objc_msgSend)(bundle, @selector(owner)) : nil;   // a QLPreviewDocument
    NSView *view = [owner respondsToSelector:@selector(previewView)] ? ((id (*)(id, SEL))objc_msgSend)(owner, @selector(previewView)) : nil;
    BOOL sl = !ql_is(bundle, "QLMusicDisplayBundle") && ql_is(view, "QLPanelPreviewView") && (!view.window || ql_panel(view.window) || ql_fullscreen(view.window));   // audio: TPSQLAudioView's
    CALayer *l = ql_ivar(bundle, "_imageAndTextLayer");
    if (l) objc_setAssociatedObject(l, &kSLKey, @(sl), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return sl;
}
static void ql_generic_layout(CALayer *l) {
    CALayer *box = ql_ivar(l, "_imageLayerContainer"), *text = ql_ivar(l, "_textLayer");
    CGFloat W = NSWidth(l.bounds), H = NSHeight(l.bounds);
    CGFloat s = MIN(256, MAX(32, H - 23 - 20));                 // the panel: 256 at SL's 364 (21 over the band), smaller when shorter
    CGRect b = ql_fullscreen(ql_layer_window(l)) ? CGRectMake(round(W / 4 - 128), round(H / 2 - 128), 256, 256)   // full screen: centred on (W/4, H/2)
                                                 : CGRectMake(36, H - 23 - s, s, s);                                // the panel: 36, 23 in
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    box.frame = b;
    for (CALayer *s in box.sublayers) if (!CGRectEqualToRect(s.frame, box.bounds)) s.frame = box.bounds;   // full screen sizes its thumbnail 494
    if (text) {
        CGFloat tx = CGRectGetMaxX(b) + 19, tw = MAX(0, W - tx - 15), th = NSHeight(text.frame);
        SEL fit = NSSelectorFromString(@"sizeToFitInSize:");
        if ([text respondsToSelector:fit]) th = ceil(((CGSize (*)(id, SEL, CGSize))objc_msgSend)(text, fit, CGSizeMake(tw, 1e4)).height);
        text.frame = CGRectMake(tx, CGRectGetMaxY(b) + 0.84 - th, tw, th);   // its top just over the icon's; SL's baselines: name +18, then 42 / 33 / 33
    }
    [CATransaction commit];
    NSView *bg = ql_layer_window(l).contentView.superview.subviews.firstObject;
    for (NSView *v in bg.subviews) if ([v isKindOfClass:TPSQLHUD.class]) v.needsDisplay = YES;    // the title follows the item
}
static NSDictionary *ql_attrs(NSDictionary *a, BOOL title) {
    NSMutableDictionary *m = a.mutableCopy ?: [NSMutableDictionary dictionary];
    NSFont *f = [NSFont fontWithName:title ? @"LucidaGrande-Bold" : @"LucidaGrande" size:title ? 20 : 14];
    if (f) m[NSFontAttributeName] = f;
    return m;
}
static void ql_sl_ampm(NSMutableAttributedString *m) {               // SL's "Dec 8, 2026 8:41:25 AM": " AM"/" PM", no "at"
    static NSRegularExpression *t, *at;
    if (!t) {
        t = [NSRegularExpression regularExpressionWithPattern:@"(\\d{1,2}:\\d{2}(?::\\d{2})?)\\s?([aApP])\\.?[mM]\\.?(?![A-Za-z])" options:0 error:NULL];
        at = [NSRegularExpression regularExpressionWithPattern:@"(\\d{4}) at (?=\\d{1,2}:)" options:0 error:NULL];
    }
    for (NSTextCheckingResult *r in [[t matchesInString:m.string options:0 range:NSMakeRange(0, m.length)] reverseObjectEnumerator])
        [m replaceCharactersInRange:r.range withString:[NSString stringWithFormat:@"%@ %@M", [m.string substringWithRange:[r rangeAtIndex:1]], [m.string substringWithRange:[r rangeAtIndex:2]].uppercaseString]];
    for (NSTextCheckingResult *r in [[at matchesInString:m.string options:0 range:NSMakeRange(0, m.length)] reverseObjectEnumerator])
        [m replaceCharactersInRange:r.range withString:[[m.string substringWithRange:[r rangeAtIndex:1]] stringByAppendingString:@" "]];
}
// QL builds the paragraphs itself: with SL's fonts in (the panel's text only), SL's spacing and white
static NSAttributedString *ql_sl_spacing(NSAttributedString *a) {
    NSMutableAttributedString *m = a.mutableCopy;
    ql_sl_ampm(m);
    NSRange all = NSMakeRange(0, m.length);
    [m addAttribute:NSForegroundColorAttributeName value:[NSColor colorWithSRGBRed:236 / 255.0 green:236 / 255.0 blue:236 / 255.0 alpha:1] range:all];
    __block int i = 0;
    [m.string enumerateSubstringsInRange:all options:NSStringEnumerationByParagraphs | NSStringEnumerationSubstringNotRequired
                              usingBlock:^(NSString *s, NSRange r, NSRange er, BOOL *stop) {
        NSMutableParagraphStyle *ps = [([m attribute:NSParagraphStyleAttributeName atIndex:er.location effectiveRange:NULL] ?: NSParagraphStyle.defaultParagraphStyle) mutableCopy];
        ps.paragraphSpacing = i++ ? 16 : 23.75;
        [m addAttribute:NSParagraphStyleAttributeName value:ps range:er];
    }];
    return m;
}

@interface TPS_QLCustomTextLayer : CALayer @end
@implementation TPS_QLCustomTextLayer
- (void)setAttributedText:(NSAttributedString *)a {
    NSFont *f = a.length ? [a attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
    ZKOrig(void, [f.fontName isEqualToString:@"LucidaGrande-Bold"] && f.pointSize == 20 ? ql_sl_spacing(a) : a);
}
@end

@interface TPS_QLImageAndTextDisplayBundle : NSObject @end
@implementation TPS_QLImageAndTextDisplayBundle
- (NSDictionary *)titleAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, YES) : a; }
- (NSDictionary *)subTitleAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, NO) : a; }
- (NSDictionary *)labelAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, NO) : a; }
- (NSDictionary *)valueAttributes { NSDictionary *a = ZKOrig(NSDictionary *); return ql_bundle_sl(self) ? ql_attrs(a, NO) : a; }
- (id)sizingConstraints { ql_bundle_sl(self); return ZKOrig(id); }
- (void)updateText {
    if (ql_bundle_sl(self)) {                                  // SL's white on the HUD: the generic preview in dark (other previews keep their page)
        NSView *v = (NSView *)ql_ivar(self, "_imageAndTextView");
        NSAppearance *dark = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        if ([v isKindOfClass:NSView.class] && v.appearance != dark) v.appearance = dark;
    }
    ZKOrig(void);
    if (ql_bundle_sl(self)) ql_generic_layout(ql_ivar(self, "_imageAndTextLayer"));
}
- (void)set_QLBundleAppearance:(NSAppearance *)a { ZKOrig(void, ql_bundle_sl(self) ? [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua] : a); }
- (void)imageAndTextViewFrameChanged:(id)n { ZKOrig(void, n); if (ql_bundle_sl(self)) ql_generic_layout(ql_ivar(self, "_imageAndTextLayer")); }
@end

@interface TPS_QLRemoteDisplayBundle : NSObject @end
@implementation TPS_QLRemoteDisplayBundle
- (void)set_QLBundleAppearance:(NSAppearance *)a { ZKOrig(void, [NSAppearance appearanceNamed:NSAppearanceNameAqua]); }
@end

@interface TPS_QLImageAndTextLayer : CALayer @end
@implementation TPS_QLImageAndTextLayer
- (void)layoutSublayers { ZKOrig(void); if (ql_layer_sl(self)) ql_generic_layout(self); }
- (CGSize)optimalSize { return ql_layer_sl(self) && !ql_fullscreen(ql_layer_window(self)) ? CGSizeMake(627 - 10, 364 - 43) : ZKOrig(CGSize); }  // SL's 627 x 364 less Sequoia's chrome (it adds 10 x 43)
@end

// ---- audio (Music.qldisplay, in Finder): SL's preview over Sequoia's. Ours sits in QLMusicContainerView (the bundle's
// quickLookContentView) with Sequoia's AVKit view (its controls, tile, "Time:") hidden, and drives the bundle's own player API
static NSString *ql_time(double t, BOOL lng) {                   // SL +timeStringFromTimeInterval:longForm: (truncates)
    if (!(t >= 0)) return lng ? @"00:00:00" : @"0:00";
    int h = (int)(t / 3600), m = (int)((t - h * 3600) / 60), sec = (int)(t - h * 3600 - m * 60);
    return lng ? [NSString stringWithFormat:@"%02d:%02d:%02d", h, m, sec] : h ? [NSString stringWithFormat:@"%d:%02d:%02d", h, m, sec] : [NSString stringWithFormat:@"%d:%02d", m, sec];
}
static id ql_get(id o, NSString *s) { SEL c = NSSelectorFromString(s); return [o respondsToSelector:c] ? ((id (*)(id, SEL))objc_msgSend)(o, c) : nil; }
static BOOL ql_audio_own_art(id b, TPSQLAudioView *v) {          // Sequoia's light stand-in tile arrives as a CGImage too: the asset's metadata says whose it is
    static char kOwnKey;
    NSNumber *n = objc_getAssociatedObject(b, &kOwnKey);
    if (n) return n.boolValue;
    id asset = ql_get(ql_get(ql_get(b, @"player"), @"currentItem"), @"asset");
    if (!asset) return NO;                                       // not loaded yet: SL's tile meanwhile
    SEL st = NSSelectorFromString(@"statusOfValueForKey:error:"), ld = NSSelectorFromString(@"loadValuesAsynchronouslyForKeys:completionHandler:");
    NSInteger status = [asset respondsToSelector:st] && [asset respondsToSelector:ld] ? ((NSInteger (*)(id, SEL, id, NSError **))objc_msgSend)(asset, st, @"commonMetadata", NULL) : 2;
    if (status == 0) {                                           // AVKeyValueStatusUnknown: read off the main thread (a round trip on a share), SL's tile meanwhile
        __weak TPSQLAudioView *w = v;
        ((void (*)(id, SEL, id, void (^)(void)))objc_msgSend)(asset, ld, @[@"commonMetadata"], ^{ dispatch_async(dispatch_get_main_queue(), ^{ [w tick]; }); });
    }
    if (status < 2) return NO;                                   // …and while it loads
    BOOL own = NO;
    if (status == 2) @try { for (id it in ql_get(asset, @"commonMetadata")) if ([ql_get(it, @"commonKey") isEqual:@"artwork"]) own = YES; } @catch (__unused NSException *e) {}
    objc_setAssociatedObject(b, &kOwnKey, @(own), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return own;
}
static id ql_audio_art(id b, TPSQLAudioView *v) {                // the file's own artwork (a CGImage on the bundle's layer), else nil: SL's Generic Artwork
    if (!ql_audio_own_art(b, v)) return nil;
    CALayer *l = ql_ivar(b, "_imageAndTextLayer"); SEL sel = NSSelectorFromString(@"image");
    id i = [l respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(l, sel) : nil;
    return i && CFGetTypeID((__bridge CFTypeRef)i) == CGImageGetTypeID() ? i : nil;
}
static NSAttributedString *ql_audio_text(id b) {                 // SL Music -_updateText: title (Lucida Bold 24), Artist: / Album: / Time: (Lucida 20), white 90 %
    id md = (id)ql_ivar(b, "_metaData");
    NSString *(^get)(NSString *) = ^NSString *(NSString *k) { SEL sel = NSSelectorFromString(k);
        id v = [md respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(md, sel) : nil; return [v isKindOfClass:NSString.class] && [v length] ? v : nil; };
    double d = ql_dbl(md, @"duration"); if (d <= 0) d = ql_dbl(b, @"duration");
    NSColor *ink = [NSColor colorWithWhite:1 alpha:0.9];
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:20], *bf = [NSFont fontWithName:@"LucidaGrande-Bold" size:24];
    NSMutableAttributedString *m = [NSMutableAttributedString new];
    if (get(@"displayName") && bf) [m appendAttributedString:[[NSAttributedString alloc] initWithString:[get(@"displayName") stringByAppendingString:@"\n\n"] attributes:@{NSFontAttributeName: bf, NSForegroundColorAttributeName: ink}]];
    for (NSArray *r in @[@[@"Artist:", get(@"artist") ?: @""], @[@"Album:", get(@"album") ?: @""], @[@"Time:", d > 0 ? ql_time(d, NO) : @""]])
        if ([r[1] length] && f) [m appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@ %@\n\n", r[0], r[1]] attributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: ink}]];
    return m;
}

@implementation TPSQLTimeSlider { NSString *_drawn; }
- (BOOL)isFlipped { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)tick {
    id b = self.bundle;
    NSString *k = [NSString stringWithFormat:@"%.2f %.2f %d %d", ql_dbl(b, @"currentTime"), ql_dbl(b, @"duration"), ql_bool(b, @"muted"), self.remaining];
    if (![k isEqualToString:_drawn]) { _drawn = k; self.needsDisplay = YES; }
}
- (void)drawRect:(NSRect)r {                                     // SL QLTimeSlider -drawRect: (QuickLookUI 327 @0x4daa0)
    id b = self.bundle; CGFloat W = NSWidth(self.bounds);
    double d = ql_dbl(b, @"duration"), t = ql_dbl(b, @"currentTime");
    [NSGraphicsContext saveGraphicsState];
    [self.clip addClip];                                         // full screen: the box's rounded corners
    NSRect track = NSMakeRect(30, 2, W - 94, 12), inner = NSInsetRect(track, 6, 0);
    NSBezierPath *p = [NSBezierPath bezierPathWithRect:NSMakeRect(0, 0, W, 16)];
    [p appendBezierPath:[NSBezierPath bezierPathWithRoundedRect:track xRadius:6 yRadius:6]];
    p.windingRule = NSWindingRuleEvenOdd;
    [[NSColor colorWithWhite:1 alpha:0.75] setFill]; [p fill];   // white 75 %, the track a hole in it
    [NSColor.whiteColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(inner) - 5 + (d > 0 ? MIN(1, MAX(0, t / d)) : 0) * NSWidth(inner), 3, 10, 10)] fill];
    [[TPSCarousel pixelArt:ql_bool(b, @"muted") ? @"ql-soundoff" : @"ql-soundon"] drawInRect:NSMakeRect(8, 1, 14, 14) fromRect:NSZeroRect
        operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
    NSString *str = self.remaining ? [@"-" stringByAppendingString:ql_time(d - t, YES)] : ql_time(t, YES);
    NSDictionary *a = @{NSFontAttributeName: [NSFont fontWithName:@"Verdana" size:10] ?: [NSFont systemFontOfSize:10], NSForegroundColorAttributeName: [NSColor colorWithWhite:0 alpha:0.9]};
    CGFloat w = ceil([str sizeWithAttributes:a].width);
    [str drawWithRect:NSMakeRect(W - 8 - w, 12, w, 12) options:0 attributes:a];   // right 8 in, baseline 12 down
    [NSGraphicsContext restoreGraphicsState];
}
- (void)mouseDown:(NSEvent *)e {                                 // SL @0x4c695: the speaker mutes, the time flips to remaining, the track scrubs
    id b = self.bundle; CGFloat W = NSWidth(self.bounds), x = [self convertPoint:e.locationInWindow fromView:nil].x;
    if (x < 30) { ql_send(b, @"setMuted:", !ql_bool(b, @"muted")); self.needsDisplay = YES; return; }
    if (x >= W - 64) { self.remaining = !self.remaining; self.needsDisplay = YES; return; }
    double d = ql_dbl(b, @"duration"); if (d <= 0) return;
    BOOL was = ql_bool(b, @"playing"); if (was) ql_send(b, @"setPlaying:", NO);
    NSRect inner = NSMakeRect(36, 2, W - 106, 12);
    CGFloat knob = NSMinX(inner) + MIN(1, ql_dbl(b, @"currentTime") / d) * NSWidth(inner), grab = fabs(x - knob) <= 5 ? x - knob : 0;
    for (NSEvent *ev = e; ev && ev.type != NSEventTypeLeftMouseUp; ev = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp]) {
        CGFloat px = [self convertPoint:ev.locationInWindow fromView:nil].x - grab;
        ql_send(b, @"setCurrentTime:", MIN(1, MAX(0, (px - NSMinX(inner)) / NSWidth(inner))) * d);
        [self display];
    }
    if (was) ql_send(b, @"setPlaying:", YES);
}
@end

static void ql_fs_audio_changed(void) {                          // the full-screen box grows for audio (and back)
    for (NSWindow *w in NSApp.windows) if (ql_is(w, "QLFullscreenControlsPanel")) [w setFrame:w.frame display:YES];
    [gFSControls fit];
}
static void ql_audio_toggle(TPSQLAudioView *v) {                 // at the end it plays from the top
    id b = v.bundle; BOOL p = ql_bool(b, @"playing"); double d = ql_dbl(b, @"duration");
    if (!p && d > 0 && ql_dbl(b, @"currentTime") >= d - 0.05) ql_send(b, @"setCurrentTime:", 0);
    ql_send(b, @"setPlaying:", !p);
    [v tick];
}
@implementation TPSQLAudioView { NSTimer *_clock; id _art, _meta; BOOL _dur, _started; NSHashTable *_hid; }
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { NSView *v = [super hitTest:p]; return v == self ? nil : v; }
- (void)viewDidMoveToWindow {
    [_clock invalidate]; _clock = nil;
    if (ql_fullscreen(self.window)) gAudioFS = self; else if (gAudioFS == self) gAudioFS = nil;
    ql_fs_audio_changed();
    if (!self.movie) self.slider.hidden = !ql_panel(self.window);   // a movie's row is the panel's (ql_style)
    if (!self.window) return;
    __weak TPSQLAudioView *w = self;
    _clock = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) { [w tick]; }];   // no KVO on QL's objects
    [NSRunLoop.mainRunLoop addTimer:_clock forMode:NSRunLoopCommonModes];
    [self tick];
}
- (void)tick {
    BOOL on = ql_panel(self.window) || ql_fullscreen(self.window);
    if (!_hid) _hid = [NSHashTable weakObjectsHashTable];
    if (on && self.movie) {                                      // the picture is AVKit's: its controls off, SL's progress row under it in the panel
        NSView *pv = ql_get(self.superview, @"playerView");
        SEL cs = NSSelectorFromString(@"controlsStyle"), scs = NSSelectorFromString(@"setControlsStyle:");
        if ([pv respondsToSelector:cs] && [pv respondsToSelector:scs] && ((NSInteger (*)(id, SEL))objc_msgSend)(pv, cs) != 0) ((void (*)(id, SEL, NSInteger))objc_msgSend)(pv, scs, 0);
        if (self.superview.layer.cornerRadius != 0) self.superview.layer.cornerRadius = 0;   // SL's picture is square (Sequoia rounds the container and outlines the picture)
        for (NSView *bv = ql_find(self.superview, "QLOverlayBorderView"); bv && bv.alphaValue > 0; bv = nil) bv.alphaValue = 0;
    } else if (on) { for (NSView *v in self.superview.subviews) if (v != self && !v.hidden) { v.hidden = YES; [_hid addObject:v]; } }   // QL re-adds AVKit's on mode changes
    else { for (NSView *v in _hid) v.hidden = NO; [_hid removeAllObjects]; }
    self.hidden = !on;
    if (!on) return;
    if (!_started && ql_panel(self.window) && ql_dbl(self.bundle, @"duration") > 0 && !self.hiddenOrHasHiddenAncestor) {   // SL plays as the preview opens
        _started = YES;
        [self performSelector:@selector(autoplay) withObject:nil afterDelay:0.05 inModes:@[NSDefaultRunLoopMode]];
    }
    id art = ql_audio_art(self.bundle, self), meta = (id)ql_ivar(self.bundle, "_metaData"); BOOL dur = ql_dbl(self.bundle, @"duration") > 0;
    if (art != _art || meta != _meta || dur != _dur) { _art = art; _meta = meta; _dur = dur; self.needsDisplay = YES; }
    [self.slider tick];
    if (gAudioFS == self) { [gFSControls audioTick]; return; }
    NSButton *pl = objc_getAssociatedObject(self.window.contentView.superview.subviews.firstObject, &kPlayKey);
    NSImage *i = [TPSCarousel pixelArt:ql_bool(self.bundle, @"playing") ? @"ql-pause" : @"ql-play"];
    if (i && pl.image != i) pl.image = i;
}
// Once per preview, and only from the run loop's top level (default mode): started from our timer while Quick Look ran one of
// its transitions (a nested loop inside its own KVO callback, entering full screen), Foundation's KVO bookkeeping asserted.
- (void)autoplay {
    static char kPlayedKey;
    id b = self.bundle;
    if (!b || objc_getAssociatedObject(b, &kPlayedKey) || !ql_panel(self.window)) return;
    if (ql_av_container(self.window.contentView.superview) != self.superview) { _started = NO; return; }   // not the item on show (loaded ahead): later, when it is
    objc_setAssociatedObject(b, &kPlayedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!ql_bool(b, @"playing")) ql_send(b, @"setPlaying:", YES);
}
- (void)drawRect:(NSRect)r {                                     // SL: the tile left of the middle, the text from the middle
    if (self.movie) return;
    CGFloat W = NSWidth(self.bounds), H = NSHeight(self.bounds) - (self.slider.hidden ? 0 : 16), half = floor(W / 2);
    CGFloat s = MAX(0, MIN(half - 41, H - 44));                  // 280 in SL's 642 x 404 panel, 471 on 1024 x 768
    NSRect art = NSMakeRect(half - 20 - s, floor((H - s) / 2), s, s);
    NSImage *i = _art ? [[NSImage alloc] initWithCGImage:(__bridge CGImageRef)_art size:NSZeroSize] : [TPSCarousel art:@"ql-generic-artwork-512"];
    NSSize z = i.size; CGFloat k = z.width > 0 && z.height > 0 ? MIN(s / z.width, s / z.height) : 0;   // own artwork keeps its shape
    [i drawInRect:NSMakeRect(NSMidX(art) - round(z.width * k / 2), NSMidY(art) - round(z.height * k / 2), round(z.width * k), round(z.height * k))
         fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh)}];
    [ql_audio_text(self.bundle) drawWithRect:NSMakeRect(half, NSMinY(art), MAX(0, W - half - 20), MAX(0, H - NSMinY(art))) options:NSStringDrawingUsesLineFragmentOrigin];
}
+ (void)bandPlay:(NSButton *)b { ql_audio_toggle(objc_getAssociatedObject(ql_av_container(b.window.contentView.superview), &kAudioKey)); }
+ (void)fsPlay:(NSButton *)b { ql_audio_toggle(gAudioFS); }
@end

static void ql_av_collect(NSView *v, NSMutableArray *into) {
    if (ql_is(v, "QLMusicContainerView") || ql_is(v, "QLMovieContainerView")) { [into addObject:v]; return; }
    for (NSView *s in v.subviews) ql_av_collect(s, into);
}
static NSView *ql_av_container(NSView *root) {                   // the shown item's: Quick Look keeps others in the panel (the last item's for a while, ones loaded ahead)
    NSMutableArray<NSView *> *all = [NSMutableArray array];
    if (root) ql_av_collect(root, all);
    if (all.count < 2) return all.firstObject;
    id cur = ql_get(ql_is(root, "QLPreviewView") ? root : ql_find(root, "QLPreviewView"), @"sizingDisplayBundle");
    for (NSView *c in all) if (cur && ql_get(c, @"displayBundle") == cur) return c;
    for (NSView *c in all) if (!c.hiddenOrHasHiddenAncestor) return c;
    return all.firstObject;
}
static TPSQLAudioView *ql_audio(NSView *mc) {                    // install once per container (Music's or Movie's); nil = Sequoia's stays
    TPSQLAudioView *v = objc_getAssociatedObject(mc, &kAudioKey);
    if (v && v.superview != mc) { v.frame = mc.bounds; [mc addSubview:v positioned:NSWindowAbove relativeTo:nil]; }
    if (v || !(ql_panel(mc.window) || ql_fullscreen(mc.window))) return v;
    BOOL movie = ql_is(mc, "QLMovieContainerView");
    id b = ql_get(mc, @"displayBundle");
    NSDictionary *api = @{@"currentTime": @"d16@0:8", @"duration": @"d16@0:8", @"setCurrentTime:": @"v24@0:8d16", @"playing": @"B16@0:8", @"setPlaying:": @"v20@0:8B16",
                          @"muted": @"B16@0:8", @"setMuted:": @"v20@0:8B16"};   // the bundles' own player API, called through casts: the types must be these
    for (NSString *n in api) {
        Method m = b ? class_getInstanceMethod(object_getClass(b), NSSelectorFromString(n)) : NULL;
        if (!m || strcmp(method_getTypeEncoding(m), [api[n] UTF8String])) { ql_log([NSString stringWithFormat:@"%@: bundle's %@ is %s", movie ? @"movie" : @"audio", n, m ? method_getTypeEncoding(m) : "missing"]); return nil; }
    }
    if (movie && ![ql_get(mc, @"playerView") isKindOfClass:NSView.class]) return nil;
    for (NSString *n in @[@"ql-play", @"ql-pause", @"qlfs-play", @"qlfs-pause", @"ql-soundon", @"ql-soundoff"])
        if (![TPSCarousel pixelArt:n]) { ql_log([@"audio: no art " stringByAppendingString:n]); return nil; }
    v = [[TPSQLAudioView alloc] initWithFrame:mc.bounds];
    v.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; v.bundle = b; v.movie = movie;
    TPSQLTimeSlider *ts = [[TPSQLTimeSlider alloc] initWithFrame:NSMakeRect(1, NSHeight(v.bounds) - 16, NSWidth(v.bounds) - 2, 16)];
    ts.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin; ts.bundle = b;   // on the band, inside the borders
    if (movie) objc_setAssociatedObject(v, &kRowKey, ts, OBJC_ASSOCIATION_RETAIN_NONATOMIC); else [v addSubview:ts];
    v.slider = ts;
    objc_setAssociatedObject(mc, &kAudioKey, v, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [mc addSubview:v positioned:NSWindowAbove relativeTo:nil];
    ql_log([NSString stringWithFormat:@"%@: installed in %s %@", movie ? @"movie" : @"audio", object_getClassName(mc.window), NSStringFromRect(mc.frame)]);
    return v;
}

// Music.qldisplay / Movie.qldisplay load on first use, and Quick Look can put a container into the panel after the panel's
// last layout pass (a file previewed again, arrowing fast): nothing then called ql_audio and Sequoia's player showed under
// SL's band. So the containers report in themselves: -viewDidMoveToWindow on both classes, hooked once their image is in.
static void ql_av_seen(NSView *mc) {
    __weak NSView *w = mc;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSView *c = w;
        if (!c.window) return;
        ql_audio(c);
        NSView *bg = c.window.contentView.superview.subviews.firstObject;
        if (ql_is(bg, "QLPreviewBackgroundView")) ql_style(bg);
    });
}
static void ql_av_hook_classes(void) {
    static NSMutableSet *done;
    if (!done) done = [NSMutableSet set];
    for (NSString *n in @[@"QLMusicContainerView", @"QLMovieContainerView"]) {
        Class c = objc_getClass(n.UTF8String);
        SEL sel = @selector(viewDidMoveToWindow);
        Method m = c && ![done containsObject:n] ? class_getInstanceMethod(c, sel) : NULL;      // its own or NSView's
        if (!m || strcmp(method_getTypeEncoding(m), "v16@0:8")) continue;
        [done addObject:n];
        IMP orig = method_getImplementation(m);
        IMP mine = imp_implementationWithBlock(^(NSView *me) { ((void (*)(id, SEL))orig)(me, sel); if (me.window) ql_av_seen(me); });
        if (!class_addMethod(c, sel, mine, "v16@0:8")) method_setImplementation(m, mine);
        ql_log([NSString stringWithFormat:@"%@ reports in", n]);
    }
}
static void ql_av_image_added(const struct mach_header *mh, intptr_t slide) {            // on the loading thread, the image's classes not registered yet
    Dl_info info;
    if (!dladdr(mh, &info) || !info.dli_fname || !strstr(info.dli_fname, ".qldisplay/")) return;
    dispatch_async(dispatch_get_main_queue(), ^{ ql_av_hook_classes(); });
}

// page buttons on a PDF's icon: SL's white block arrows (QuickLookUI overlay-*-page, 29 px) on a mid-grey disc with a thin light
// rim; the dim one is Sequoia's own 50% fade of a disabled button
@interface TPS_QLOverlayButtonLayer : CALayer @end
@implementation TPS_QLOverlayButtonLayer
- (void)setImage:(NSImage *)img {
    NSString *d = img.description;
    NSString *art = [d containsString:@"symbol = arrow.forward"] ? @"ql-overlay-next-page" : [d containsString:@"symbol = arrow.backward"] ? @"ql-overlay-previous-page" : nil;
    NSImage *sl = art ? [TPSCarousel icon:art] : nil;
    ZKOrig(void, sl ?: img);
}
@end
@interface TPS_QLOverlayButtonBackgroundLayer : CALayer @end
@implementation TPS_QLOverlayButtonBackgroundLayer
- (void)drawInContext:(CGContextRef)c {}                                    // Sequoia's blurred shadow: SL had none
@end
@interface TPS_QLOverlayButtonContentLayer : CALayer @end
@implementation TPS_QLOverlayButtonContentLayer
- (void)drawInContext:(CGContextRef)c {
    CGRect b = CGRectInset(self.bounds, 0.5, 0.5);
    CGContextSetRGBFillColor(c, 0.31, 0.31, 0.31, 1);
    CGContextFillEllipseInRect(c, b);
    CGContextSetRGBStrokeColor(c, 0.88, 0.88, 0.88, 0.9);
    CGContextSetLineWidth(c, 1.5);
    CGContextStrokeEllipseInRect(c, CGRectInset(b, 0.75, 0.75));
}
@end
// Finder's own overlay shows the buttons on page 0 (the thumbnail); once a page is turned the remote preview is on top and
// QuickLookUIService draws its own overlay into it (showOverlayControls: over XPC): the same layers, hooked in both
void qlbuttons_install(void) {
    BOOL btn = objc_getClass("QLOverlayButtonLayer") && ZKSwizzle(TPS_QLOverlayButtonLayer, QLOverlayButtonLayer)
            && objc_getClass("QLOverlayButtonBackgroundLayer") && ZKSwizzle(TPS_QLOverlayButtonBackgroundLayer, QLOverlayButtonBackgroundLayer)
            && objc_getClass("QLOverlayButtonContentLayer") && ZKSwizzle(TPS_QLOverlayButtonContentLayer, QLOverlayButtonContentLayer);
    ql_log([NSString stringWithFormat:@"install: icon page buttons %@", btn ? @"OK" : @"FAILED"]);
    NSLog(@"tpsqlpdf: icon page buttons %@", btn ? @"OK" : @"FAILED");                   // the sandboxed service: no /tmp log
}

// Quick Look's PDF preview (PDF.qldisplay, in QuickLookUIService, panel + full screen) pages without a scroll view: SL's
// scroller on its right edge - knob = page / pages, arrows and track step a page, a knob drag picks one
@interface TPSQPBox : NSObject { @public __weak id bundle; } @end
@implementation TPSQPBox @end
static char kQPScroller, kQPBox;
static void qp_sync(id b);
@interface TPSQPTarget : NSObject @end
@implementation TPSQPTarget
- (void)qpScroll:(NSScroller *)s {
    TPSQPBox *box = objc_getAssociatedObject(s, &kQPBox);
    id b = box ? box->bundle : nil;
    if (!b) return;
    NSInteger n = (NSInteger)((NSUInteger (*)(id, SEL))objc_msgSend)(b, sel_registerName("numberOfPages")), cur = (NSInteger)((NSUInteger (*)(id, SEL))objc_msgSend)(b, sel_registerName("currentPage")), page = cur;
    NSInteger step = [[s valueForKey:@"step"] integerValue];
    if (step) page = cur + step;
    else if ([[s valueForKey:@"dragged"] boolValue]) page = lround(s.doubleValue * (n - 1));
    else if (s.hitPart == NSScrollerDecrementPage) page = cur - 1;
    else if (s.hitPart == NSScrollerIncrementPage) page = cur + 1;
    page = MAX(0, MIN(n - 1, page));
    if (page != cur) ((void (*)(id, SEL, NSUInteger))objc_msgSend)(b, sel_registerName("setCurrentPage:"), (NSUInteger)page);
    qp_sync(b);
}
@end
// full screen: SL fits the page to the screen's width (its 8/7-px margins and the scroller's 15 kept clear) and starts at the
// top; Sequoia fits the whole page. Zoom once on entering, undo on leaving; the wheel then pans the page and flips at its ends.
static char kQPZoomed;
static void qp_fit(CALayer *layer) {                                        // from the page layer's own layout: its bounds are final there
    id b = [layer respondsToSelector:sel_registerName("displayBundle")] ? ((id (*)(id, SEL))objc_msgSend)(layer, sel_registerName("displayBundle")) : nil;
    NSView *cv = [b respondsToSelector:sel_registerName("containerView")] ? ((id (*)(id, SEL))objc_msgSend)(b, sel_registerName("containerView")) : nil;
    if (!cv || ![layer respondsToSelector:sel_registerName("setZoomFactor:focusPoint:")]) return;
    BOOL full = cv.window && cv.window.screen && NSEqualRects(cv.window.frame, cv.window.screen.frame), was = [objc_getAssociatedObject(b, &kQPZoomed) boolValue];
    double z = ((double (*)(id, SEL))objc_msgSend)(layer, sel_registerName("zoomFactor"));
    CGPoint focus = ((CGPoint (*)(id, SEL))objc_msgSend)(layer, sel_registerName("focusPoint"));
    if (!full) {
        if (was) { ((void (*)(id, SEL, double, CGPoint))objc_msgSend)(layer, sel_registerName("setZoomFactor:focusPoint:"), 1, focus); objc_setAssociatedObject(b, &kQPZoomed, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
        return;
    }
    if (fabs(z - 1) > 0.001) return;                                        // the user's own zoom, or already ours; Sequoia's resets to 1 come back here
    CGRect page = ((CGRect (*)(id, SEL))objc_msgSend)(layer, sel_registerName("pageRect")), lb = layer.bounds;
    double want = page.size.width > 0 ? (lb.size.width - 30) / page.size.width : 0;
    if (want <= 1.001) return;
    CGPoint top = ((CGPoint (*)(id, SEL, CGPoint))objc_msgSend)(layer, sel_registerName("convertLayerPointToPagePoint:"), CGPointMake(CGRectGetMidX(lb), layer.geometryFlipped ? CGRectGetMinY(lb) : CGRectGetMaxY(lb)));
    ((void (*)(id, SEL, double, CGPoint))objc_msgSend)(layer, sel_registerName("setZoomFactor:focusPoint:"), want, top);
    objc_setAssociatedObject(b, &kQPZoomed, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSLog(@"tpsqlpdf: full screen fit to width (zoom %.3f, page %.0f in %.0f)", want, page.size.width, lb.size.width);
}
static void qp_inline(id b, BOOL on);
@interface TPS_QLPDFLayer : CALayer @end
@implementation TPS_QLPDFLayer
- (void)layoutSublayers {
    ZKOrig(void);
    qp_fit(self);
    id b = [self respondsToSelector:sel_registerName("displayBundle")] ? ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("displayBundle")) : nil;   // the icon's size settles after the first page: redraw at it
    if (b) qp_inline(b, [b respondsToSelector:sel_registerName("mode")] && ((int (*)(id, SEL))objc_msgSend)(b, sel_registerName("mode")) == 2);
}
@end
// an icon's inline preview (mode 2): the page turned to shows as SL's decorated thumbnail of that page (binder, curl, the
// next page under it), not Sequoia's bare rectangle - our rendering over the PDF layer, its own page layers hidden
CGImageRef tps_pdf_icon(CGPDFDocumentRef doc, size_t first, size_t w, size_t h, BOOL *pages);   // docicons.m
static CGPDFDocumentRef qp_docref(id b) {                                  // either renderer's (or the preview document's) PDFDocument → CGPDFDocumentRef
    id pdf = [b respondsToSelector:sel_registerName("pdfDocument")] ? ((id (*)(id, SEL))objc_msgSend)(b, sel_registerName("pdfDocument")) : nil;
    if (!pdf) { @try { pdf = [b valueForKey:@"pdfDocument"]; } @catch (NSException *e) { pdf = nil; } }
    if (!pdf) {
        id qdoc = [b respondsToSelector:sel_registerName("document")] ? ((id (*)(id, SEL))objc_msgSend)(b, sel_registerName("document")) : nil;
        pdf = [qdoc respondsToSelector:sel_registerName("pdfDocument")] ? ((id (*)(id, SEL))objc_msgSend)(qdoc, sel_registerName("pdfDocument")) : nil;
    }
    return [pdf respondsToSelector:sel_registerName("documentRef")] ? ((CGPDFDocumentRef (*)(id, SEL))objc_msgSend)(pdf, sel_registerName("documentRef")) : NULL;
}
static const char *qp_block_sig(id blk) {                                   // a block's own type string (BLOCK_HAS_SIGNATURE), to call it back right
    struct lit { void *isa; int flags; int reserved; void *invoke; struct { unsigned long reserved, size; void *rest[3]; } *d; } *b = (__bridge void *)blk;
    if (!b || !(b->flags & (1 << 30))) return NULL;
    return (const char *)b->d->rest[(b->flags & (1 << 25)) ? 2 : 0];
}
static int qp_mode(id b) { return [b respondsToSelector:sel_registerName("mode")] ? ((int (*)(id, SEL))objc_msgSend)(b, sel_registerName("mode")) : -1; }
// a host drawing an icon's page itself (QLRemoteDisplayBundle forwards drawPage:inRect:context:): SL's decorated page in the rect
static BOOL qp_draw(id b, NSUInteger p, CGRect r, CGContextRef c) {
    CGPDFDocumentRef ref = c && r.size.width > 1 && r.size.height > 1 && qp_mode(b) == 2 ? qp_docref(b) : NULL;
    CGAffineTransform t = c ? CGContextGetCTM(c) : CGAffineTransformIdentity;
    CGFloat k = MAX(1, hypot(t.a, t.b));
    CGImageRef img = ref ? tps_pdf_icon(ref, p, (size_t)ceil(r.size.width * k), (size_t)ceil(r.size.height * k), NULL) : NULL;
    NSLog(@"tpsqlpdf: drawPage %lu in %@ (scale %.1f) mode %d → %@", (unsigned long)p, NSStringFromRect(r), k, qp_mode(b), img ? @"SL's" : @"Quick Look's");
    if (!img) return NO;
    CGContextDrawImage(c, r, img);
    CGImageRelease(img);
    return YES;
}
// an icon's inline preview fetches the page turned to as a thumbnail (QLRemoteDisplayBundle forwards this call): SL's decorated page
static BOOL qp_thumb(id b, NSUInteger p, CGSize s, id blk) {
    BOOL inline2 = [b respondsToSelector:sel_registerName("mode")] && ((int (*)(id, SEL))objc_msgSend)(b, sel_registerName("mode")) == 2;
    const char *sig = qp_block_sig(blk);
    NSMethodSignature *ms = nil;
    @try { ms = sig ? [NSMethodSignature signatureWithObjCTypes:sig] : nil; } @catch (NSException *e) { ms = nil; }
    BOOL image1 = ms.numberOfArguments >= 2 && !strncmp([ms getArgumentTypeAtIndex:1], "^{CGImage", 9);
    CGPDFDocumentRef ref = inline2 && blk && image1 && s.width > 1 && s.height > 1 ? qp_docref(b) : NULL;
    CGImageRef img = ref ? tps_pdf_icon(ref, p, (size_t)ceil(s.width), (size_t)ceil(s.height), NULL) : NULL;
    NSLog(@"tpsqlpdf: thumbnail page %lu max %@ mode %d sig %s → %@", (unsigned long)p, NSStringFromSize(s), inline2 ? 2 : 0, sig ?: "?", img ? @"SL's" : @"Quick Look's");
    if (!img) return NO;
    if (ms.numberOfArguments == 2) ((void (^)(CGImageRef))blk)(img);
    else if (ms.numberOfArguments == 3) ((void (^)(CGImageRef, id))blk)(img, nil);
    else { CGImageRelease(img); return NO; }
    CGImageRelease(img);
    return YES;
}
static char kQPInline, kQPWantPage;
static void qp_inline(id b, BOOL on) {
    CALayer *layer = nil, *pages = nil;
    @try { layer = [b valueForKey:@"_pdfLayer"]; pages = [layer valueForKey:@"_pagesLayer"]; } @catch (NSException *e) { return; }
    if (!layer) return;
    NSString *was = objc_getAssociatedObject(b, &kQPInline);                 // "page/w/h" last drawn
    if (!on) { if (was) { layer.contents = nil; pages.hidden = NO; objc_setAssociatedObject(b, &kQPInline, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); } return; }
    CGPDFDocumentRef ref = qp_docref(b);
    CGFloat k = layer.contentsScale ?: 1;
    size_t w = (size_t)ceil(layer.bounds.size.width * k), h = (size_t)ceil(layer.bounds.size.height * k);
    if (!ref || !w || !h) return;
    NSNumber *want = objc_getAssociatedObject(b, &kQPWantPage);              // the page just asked for: currentPage lags the slide
    NSUInteger cur = want ? want.unsignedIntegerValue : ((NSUInteger (*)(id, SEL))objc_msgSend)(b, sel_registerName("currentPage"));
    NSString *key = [NSString stringWithFormat:@"%lu/%zu/%zu", (unsigned long)cur, w, h];
    if ([key isEqualToString:was]) { if (!pages.hidden) pages.hidden = YES; return; }
    CGImageRef img = tps_pdf_icon(ref, cur, w, h, NULL);
    if (!img) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    layer.contentsGravity = kCAGravityResizeAspect;
    layer.contents = (__bridge id)img;
    pages.hidden = YES;
    [CATransaction commit];
    CGImageRelease(img);
    NSLog(@"tpsqlpdf: inline page %lu as SL's thumbnail (%zux%zu)", (unsigned long)cur, w, h);
    objc_setAssociatedObject(b, &kQPInline, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void qp_sync(id b) {
    static TPSQPTarget *target;
    static Class sl;
    if (!target) { target = [TPSQPTarget new]; sl = NSClassFromString(@"_TtC11TenPointSix17TPSLegacyScroller"); }
    NSView *cv = [b respondsToSelector:sel_registerName("containerView")] ? ((id (*)(id, SEL))objc_msgSend)(b, sel_registerName("containerView")) : nil;
    if (!cv || !sl) return;
    NSScroller *s = objc_getAssociatedObject(b, &kQPScroller);
    BOOL inline2 = [b respondsToSelector:sel_registerName("mode")] && ((int (*)(id, SEL))objc_msgSend)(b, sel_registerName("mode")) == 2;   // 2 = an icon's inline preview
    qp_inline(b, inline2);
    if (inline2) { s.hidden = YES; return; }
    @try { CALayer *l = [b valueForKey:@"_pdfLayer"]; if (l) qp_fit(l); } @catch (NSException *e) {}   // leaving full screen: back to zoom 1
    NSUInteger n = ((NSUInteger (*)(id, SEL))objc_msgSend)(b, sel_registerName("numberOfPages")), cur = ((NSUInteger (*)(id, SEL))objc_msgSend)(b, sel_registerName("currentPage"));
    if (!s) {
        s = [[sl alloc] initWithFrame:NSZeroRect];
        s.target = target; s.action = @selector(qpScroll:);
        TPSQPBox *box = [TPSQPBox new]; box->bundle = b;
        objc_setAssociatedObject(s, &kQPBox, box, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(b, &kQPScroller, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSLog(@"tpsqlpdf: scroller on %@ (%lu pages)", cv.className, (unsigned long)n);
    }
    if (s.superview != cv) [cv addSubview:s];
    CGFloat w = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
    s.frame = NSMakeRect(NSWidth(cv.bounds) - w, 0, w, NSHeight(cv.bounds));
    s.autoresizingMask = NSViewMinXMargin | NSViewHeightSizable;
    s.hidden = n < 2;
    s.enabled = n > 1;
    s.knobProportion = n ? 1.0 / n : 1;
    s.doubleValue = n > 1 ? (double)cur / (n - 1) : 0;
}
@interface TPS_QLPDFDisplayBundle : NSObject @end
@implementation TPS_QLPDFDisplayBundle
- (void)didShow { ZKOrig(void); qp_sync(self); }
- (void)modeDidChange { ZKOrig(void); qp_sync(self); }
- (void)_didLoadDocument:(id)doc { ZKOrig(void, doc); qp_sync(self); }
- (void)_setCurrentPage:(NSUInteger)p scrollingInDirection:(int)d { objc_setAssociatedObject(self, &kQPWantPage, @(p), OBJC_ASSOCIATION_RETAIN_NONATOMIC); ZKOrig(void, p, d); qp_sync(self); }
- (BOOL)generateThumbnailForPage:(NSUInteger)p maxSize:(CGSize)s completionBlock:(void (^)(void))blk { return qp_thumb(self, p, s, blk) || ZKOrig(BOOL, p, s, blk); }
- (double)defaultPageThumbnailRatio { double r = ZKOrig(double); NSLog(@"tpsqlpdf: defaultPageThumbnailRatio %.3f mode %d", r, qp_mode(self)); return qp_mode(self) == 2 ? 1.0 : r; }
- (BOOL)drawPage:(NSUInteger)p inRect:(CGRect)r context:(CGContextRef)c { return qp_draw(self, p, r, c) || ZKOrig(BOOL, p, r, c); }
@end
// Quick Look's OTHER PDF renderer (PDFKit.qldisplay - a PDFView, the one full screen gets): SL fits the page to the width
// there too. Its own scroll view's scroller is already SL's (growbox adopts it); zoomFactorToFitWidth already leaves room for it.
static char kQKZoomed;
static void qk_fit(id b) {
    NSView *pv = [b respondsToSelector:sel_registerName("pdfView")] ? ((id (*)(id, SEL))objc_msgSend)(b, sel_registerName("pdfView")) : nil;
    if (!pv || ![b respondsToSelector:sel_registerName("zoomFactorToFitWidth")] || ![b respondsToSelector:sel_registerName("setAutoZooms:")]) return;
    BOOL full = pv.window && pv.window.screen && NSEqualRects(pv.window.frame, pv.window.screen.frame), was = [objc_getAssociatedObject(b, &kQKZoomed) boolValue];
    if (!full) { if (was) { ((void (*)(id, SEL, BOOL))objc_msgSend)(b, sel_registerName("setAutoZooms:"), YES); objc_setAssociatedObject(b, &kQKZoomed, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); } return; }
    double want = ((double (*)(id, SEL))objc_msgSend)(b, sel_registerName("zoomFactorToFitWidth"));
    if (want <= 0) return;
    [CATransaction begin]; [CATransaction setDisableActions:YES];           // preloaded, not zoomed into
    [NSAnimationContext beginGrouping]; NSAnimationContext.currentContext.duration = 0;
    if ([pv respondsToSelector:sel_registerName("setDisplayMode:")]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(pv, sel_registerName("setDisplayMode:"), 1);   // continuous, as SL: Sequoia's full screen (mode 3) is page-at-a-time
    ((void (*)(id, SEL, BOOL))objc_msgSend)(b, sel_registerName("setAutoZooms:"), NO);
    ((void (*)(id, SEL, double))objc_msgSend)(b, sel_registerName("setZoomFactor:"), want);
    [NSAnimationContext endGrouping]; [CATransaction commit];
    if (!was) NSLog(@"tpsqlpdf: PDFKit full screen fit to width (zoom %.3f)", want);
    objc_setAssociatedObject(b, &kQKZoomed, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// an icon's inline preview (mode 2) shows this renderer's LIVE PDFView (scroller and all): SL's decorated page covers it
// instead, the PDFView hidden under it, redrawn on each page turn
@interface TPSQKCover : NSImageView @end
@implementation TPSQKCover
- (NSView *)hitTest:(NSPoint)p { return nil; }                            // the PDFView under it keeps the rollover tracking that shows the page buttons
@end
static char kQKPage, kQKPageKey;
static void qk_inline(id b) {
    NSView *pv = [b respondsToSelector:sel_registerName("pdfView")] ? ((id (*)(id, SEL))objc_msgSend)(b, sel_registerName("pdfView")) : nil, *host = pv.superview;
    if (!pv || !host) return;
    BOOL on = [b respondsToSelector:sel_registerName("mode")] && ((int (*)(id, SEL))objc_msgSend)(b, sel_registerName("mode")) == 2;
    NSImageView *ov = objc_getAssociatedObject(b, &kQKPage);
    if (!on) { if (ov) { [ov removeFromSuperview]; objc_setAssociatedObject(b, &kQKPage, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); pv.alphaValue = 1; } return; }
    if (!ov) {
        ov = [[TPSQKCover alloc] initWithFrame:host.bounds];               // an ordinary view: drawn the way the PDFView is (a layer-hosting view's contents never reached the host)
        ov.imageScaling = NSImageScaleProportionallyUpOrDown; ov.imageAlignment = NSImageAlignCenter; ov.editable = NO;
        ov.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [host addSubview:ov positioned:NSWindowAbove relativeTo:pv];
        objc_setAssociatedObject(b, &kQKPage, ov, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSMutableString *chain = [NSMutableString new];
        for (NSView *v = host; v; v = v.superview) [chain appendFormat:@" < %@%@", v.className, v.wantsLayer ? @"(L)" : @""];
        NSLog(@"tpsqlpdf: PDFKit inline host %@ %@ in %@%@ pdfView %@ hidden %d", host.className, NSStringFromRect(host.frame), host.window.className, chain, NSStringFromRect(pv.frame), pv.hidden);
    }
    if (ov.superview != host) [host addSubview:ov positioned:NSWindowAbove relativeTo:pv];    // the container rebuilds its subviews
    for (NSView *v in host.subviews.copy)                                                   // Quick Look's overlay (the page buttons) is added "just above the content" - under us: lift it
        if (v != ov && v != pv && [host.subviews indexOfObject:v] < [host.subviews indexOfObject:ov]) [host addSubview:v positioned:NSWindowAbove relativeTo:ov];
    if (!NSEqualRects(ov.frame, host.bounds)) ov.frame = host.bounds;
    if (pv.alphaValue != 0) pv.alphaValue = 0;                              // invisible, not hidden: a hidden view loses the mouse tracking behind the buttons
    CGFloat k = host.window.backingScaleFactor ?: 2;
    size_t w = (size_t)ceil(host.bounds.size.width * k), h = (size_t)ceil(host.bounds.size.height * k);
    NSUInteger cur = ((NSUInteger (*)(id, SEL))objc_msgSend)(b, sel_registerName("currentPage"));
    NSString *key = [NSString stringWithFormat:@"%lu/%zu/%zu", (unsigned long)cur, w, h];
    NSMutableString *subs = [NSMutableString new];
    for (NSView *v in host.subviews) [subs appendFormat:@" %@%@%@", v.className, v.hidden ? @"(hidden)" : @"", v == ov ? @"=cover" : @""];
    NSLog(@"tpsqlpdf: PDFKit inline state page %lu host %@ subviews:%@ cover %@ image %@ window %@ visible %d", (unsigned long)cur, NSStringFromRect(host.frame), subs,
          NSStringFromRect(ov.frame), ov.image ? @"set" : @"nil", NSStringFromRect(host.window.frame), host.window.isVisible);
    if (![key isEqualToString:objc_getAssociatedObject(b, &kQKPageKey)]) {               // once per page, a beat later: where the service's overlay (its page buttons) sits against the cover
        NSWindow *win = host.window;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSMutableString *tree = [NSMutableString new];
            __block void (^walk)(NSView *, int) = nil;
            void (^w0)(NSView *, int) = ^(NSView *v, int d) {
                if (d > 8) return;
                if ([v.className containsString:@"Overlay"] || v == ov || v == pv || v == host)
                    [tree appendFormat:@" | %d %@ %@%@ in %@ layers:%lu", d, v.className, NSStringFromRect(v.frame), v.hidden ? @" hidden" : v.alphaValue < 1 ? [NSString stringWithFormat:@" a=%.1f", v.alphaValue] : @"", v.superview.className, (unsigned long)v.layer.sublayers.count];
                for (NSView *s in v.subviews) walk(s, d + 1);
            };
            walk = w0;
            walk(win.contentView.superview ?: win.contentView, 0);
            NSMutableString *layers = [NSMutableString new];
            for (CALayer *l in host.layer.sublayers) [layers appendFormat:@" %@%@%@", l.className, l.name ? [NSString stringWithFormat:@"(%@)", l.name] : @"", l == ov.layer ? @"=cover" : l == pv.layer ? @"=pdf" : @""];
            NSLog(@"tpsqlpdf: PDFKit inline tree%@ || host layers:%@", tree, layers);
        });
    }
    if (!w || !h || [key isEqualToString:objc_getAssociatedObject(b, &kQKPageKey)]) return;
    CGImageRef img = tps_pdf_icon(qp_docref(b), cur, w, h, NULL);
    if (!img) return;
    ov.image = [[NSImage alloc] initWithCGImage:img size:host.bounds.size];
    [ov setNeedsDisplay:YES];
    CGImageRelease(img);
    objc_setAssociatedObject(b, &kQKPageKey, key, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSLog(@"tpsqlpdf: PDFKit inline page %lu as SL's (%zux%zu)", (unsigned long)cur, w, h);
}
@interface TPS_QLPDFKitDisplayBundle : NSObject @end
@implementation TPS_QLPDFKitDisplayBundle
- (void)_setupPDFView { ZKOrig(void); qk_fit(self); }                     // before anything is on screen
- (void)_didLoadDocument:(id)d { ZKOrig(void, d); qk_fit(self); qk_inline(self); }
- (void)_layoutViews { ZKOrig(void); qk_fit(self); qk_inline(self); }     // Sequoia's layout turns autoScales back on
- (void)pdfviewFrameChanged:(id)n { ZKOrig(void, n); qk_fit(self); qk_inline(self); }
- (void)pageDidChange:(id)n { ZKOrig(void, n); qk_inline(self); }
- (void)didShow { ZKOrig(void); qk_fit(self); qk_inline(self); }
- (BOOL)generateThumbnailForPage:(NSUInteger)p maxSize:(CGSize)s completionBlock:(void (^)(void))blk { return qp_thumb(self, p, s, blk) || ZKOrig(BOOL, p, s, blk); }
- (double)thumbnailAspectRatioForPage:(NSUInteger)p { double r = ZKOrig(double, p); NSLog(@"tpsqlpdf: PDFKit thumbnailAspectRatio %lu %.3f mode %d", (unsigned long)p, r, qp_mode(self)); return qp_mode(self) == 2 ? 1.0 : r; }
- (BOOL)drawPage:(NSUInteger)p inRect:(CGRect)r context:(CGContextRef)c { return qp_draw(self, p, r, c) || ZKOrig(BOOL, p, r, c); }
@end
// one PDF renderer, PDFKit's (a PDFView: continuous scrolling under its own scroller, as SL), for the panel too - Quick Look
// otherwise pages the panel with PDF.qldisplay and only hands full screen to PDFKit
@interface TPS_QLDisplayBundleLoader : NSObject @end
@implementation TPS_QLDisplayBundleLoader
- (Class)displayBundleClassForDisplayBundleID:(NSString *)bid {
    if ([bid isEqualToString:@"com.apple.qldisplay.PDF"]) { Class k = ZKOrig(Class, @"com.apple.qldisplay.PDFKit"); if (k) return k; }
    return ZKOrig(Class, bid);
}
@end
static BOOL qp_one_renderer(void) {
    static BOOL done;
    if (!done && objc_getClass("QLDisplayBundleLoader")) done = ZKSwizzle(TPS_QLDisplayBundleLoader, QLDisplayBundleLoader);
    return done;
}
// the "preview document" face of PDF.qldisplay (QLPDFPreviewDocument): a host that draws pages itself asks it for page sizes
// and drawings - answered as SL's square decorated page (the host allots the square it is told)
@interface TPS_QLPDFPreviewDocument : NSObject @end
@implementation TPS_QLPDFPreviewDocument
- (CGSize)pageSizeForPage:(NSInteger)p {
    CGSize s = ZKOrig(CGSize, p);
    CGFloat m = MAX(s.width, s.height);
    NSLog(@"tpsqlpdf: previewDocument pageSize %ld %@ → %.0f square", (long)p, NSStringFromSize(s), m);
    return m > 0 ? CGSizeMake(m, m) : s;
}
- (void)drawPage:(NSInteger)p inRect:(CGRect)r context:(CGContextRef)c {
    CGPDFDocumentRef ref = c && p >= 0 ? qp_docref(self) : NULL;
    CGAffineTransform t = CGContextGetCTM(c);
    CGFloat k = MAX(1, hypot(t.a, t.b));
    CGImageRef img = ref && r.size.width > 1 && r.size.height > 1 ? tps_pdf_icon(ref, (size_t)p, (size_t)ceil(r.size.width * k), (size_t)ceil(r.size.height * k), NULL) : NULL;
    NSLog(@"tpsqlpdf: previewDocument drawPage %ld in %@ (scale %.1f) → %@", (long)p, NSStringFromRect(r), k, img ? @"SL's" : @"Quick Look's");
    if (img) { CGContextDrawImage(c, r, img); CGImageRelease(img); return; }
    ZKOrig(void, p, r, c);
}
@end
@interface TPS_QLPreviewDocumentDisplayBundle : NSObject @end
@implementation TPS_QLPreviewDocumentDisplayBundle
- (CFDataRef)copyPageAsImageType:(CFStringRef)type maximumSize:(CGSize)s pageNumber:(NSInteger)p {
    NSLog(@"tpsqlpdf: copyPageAsImage %@ max %@ page %ld (%@)", (__bridge NSString *)type, NSStringFromSize(s), (long)p, self.className);
    return ZKOrig(CFDataRef, type, s, p);
}
@end
@interface TPS_QLPreviewNavigationController : NSObject @end
@implementation TPS_QLPreviewNavigationController
- (BOOL)allowsPagesNavigation { return NO; }                             // SL's Quick Look had no page-thumbnail column
- (void)setAllowsPagesNavigation:(BOOL)a { ZKOrig(void, NO); }
@end
static BOOL qp_no_page_column(void) {
    static BOOL done;
    if (!done && objc_getClass("QLPreviewNavigationController")) done = ZKSwizzle(TPS_QLPreviewNavigationController, QLPreviewNavigationController);
    return done;
}
static void qp_image_added(const struct mach_header *mh, intptr_t slide) {
    Dl_info info;
    if (!dladdr(mh, &info) || !info.dli_fname) return;
    if (strstr(info.dli_fname, "/PDFKit.qldisplay/")) {
        dispatch_async(dispatch_get_main_queue(), ^{
            static BOOL done;
            if (done || !objc_getClass("QLPDFKitDisplayBundle")) return;
            done = ZKSwizzle(TPS_QLPDFKitDisplayBundle, QLPDFKitDisplayBundle);
            NSLog(@"tpsqlpdf: PDFKit fit %@, page column %@", done ? @"hooked" : @"FAILED", qp_no_page_column() ? @"off" : @"STAYS");
        });
        return;
    }
    if (!strstr(info.dli_fname, "/PDF.qldisplay/")) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        static BOOL done;
        if (done || !objc_getClass("QLPDFDisplayBundle")) return;
        done = ZKSwizzle(TPS_QLPDFDisplayBundle, QLPDFDisplayBundle) && (!objc_getClass("QLPDFLayer") || ZKSwizzle(TPS_QLPDFLayer, QLPDFLayer));
        BOOL pd = objc_getClass("QLPDFPreviewDocument") && ZKSwizzle(TPS_QLPDFPreviewDocument, QLPDFPreviewDocument);
        NSLog(@"tpsqlpdf: SL scroller %@, preview document %@, page column %@", done ? @"hooked" : @"FAILED", pd ? @"hooked" : @"FAILED", qp_no_page_column() ? @"off" : @"STAYS");
    });
}
void qlpdf_install(void) {
    BOOL cp = objc_getClass("QLPreviewDocumentDisplayBundle") && ZKSwizzle(TPS_QLPreviewDocumentDisplayBundle, QLPreviewDocumentDisplayBundle);
    NSLog(@"tpsqlpdf: page column %@, PDFs via PDFKit %@, page images logged %@", qp_no_page_column() ? @"off" : @"STAYS", qp_one_renderer() ? @"yes" : @"NO", cp ? @"yes" : @"NO");
    _dyld_register_func_for_add_image(qp_image_added);
}

// SL's plain-text preview was 1x with no glyph smoothing; ours is Monaco 10 on a 2x panel, so the family
// and pitch already match and only the smoothing differs. Gated by window, not by class, because the text
// view's class loads on demand with the display bundle. Disable with /tmp/tenpointsix.skip: "com.apple.finder qlalias".
// NOTE this does NOT reproduce SL at 2x - aliased glyphs at double resolution read as hard, not as chunky.
@interface TPS_NSTextView_ql : NSTextView @end
@implementation TPS_NSTextView_ql
- (void)drawRect:(NSRect)r {
    if (tps_skip("qlalias") || !(ql_panel(self.window) || ql_fullscreen(self.window))) { ZKOrig(void, r); return; }
    static int n;
    if (n++ < 3) ql_log([NSString stringWithFormat:@"alias: drawRect on %@ layer %@ wantsUpdate %d", NSStringFromClass(self.class),
                         self.layer ? NSStringFromClass(self.layer.class) : @"(none)", self.wantsUpdateLayer]);
    [NSGraphicsContext saveGraphicsState];
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;                         // shouldAntialias alone left 150 grey levels in the glyph edges
    CGContextSetShouldAntialias(c, false);
    CGContextSetShouldSmoothFonts(c, false);
    CGContextSetAllowsAntialiasing(c, false);
    CGContextSetAllowsFontSmoothing(c, false);
    CGContextSetAllowsFontSubpixelPositioning(c, false);
    CGContextSetShouldSubpixelPositionFonts(c, false);
    ZKOrig(void, r);
    [NSGraphicsContext restoreGraphicsState];
}
@end

void quicklook_install(void) {
    void *h = dlopen("/System/Library/Frameworks/Quartz.framework/Frameworks/QuickLookUI.framework/QuickLookUI", RTLD_LAZY);
    _dyld_register_func_for_add_image(ql_av_image_added);
    BOOL bg = objc_getClass("QLPreviewBackgroundView") && ZKSwizzle(TPS_QLPreviewBackgroundView, QLPreviewBackgroundView);
    BOOL panel = objc_getClass("QLPreviewPanel") && ZKSwizzle(TPS_QLPreviewPanel, QLPreviewPanel);
    BOOL layer = objc_getClass("QLImageAndTextLayer") && ZKSwizzle(TPS_QLImageAndTextLayer, QLImageAndTextLayer);
    BOOL bar = objc_getClass("QLPreviewTitleBarView") && ZKSwizzle(TPS_QLPreviewTitleBarView, QLPreviewTitleBarView)
            && objc_getClass("QLControlsContainerView") && ZKSwizzle(TPS_QLControlsContainerView, QLControlsContainerView)
            && objc_getClass("QLFullscreenControlsPanel") && ZKSwizzle(TPS_QLFullscreenControlsPanel, QLFullscreenControlsPanel);
    BOOL sizing = objc_getClass("QLPreviewView") && ZKSwizzle(TPS_QLPreviewView, QLPreviewView);
    BOOL pages = !objc_getClass("QLRemoteDisplayBundle") || ZKSwizzle(TPS_QLRemoteDisplayBundle, QLRemoteDisplayBundle);
    Class cc = objc_getClass("QLControlCommon");
    BOOL tips = cc && class_getInstanceMethod(cc, NSSelectorFromString(@"_showTooltipWithText:")) && ZKSwizzle(TPS_QLControlCommon, QLControlCommon);
    ql_log([NSString stringWithFormat:@"install: Sequoia's control labels %@", tips ? @"off where ours draw" : @"STAY (hook missing)"]);
    BOOL alias = ZKSwizzle(TPS_NSTextView_ql, NSTextView);
    ql_log([NSString stringWithFormat:@"install: text antialiasing off in QL %@", alias ? @"OK" : @"FAILED"]);
    qlbuttons_install();
    ql_cover_zoom_install();
    ql_log([NSString stringWithFormat:@"install: page column %@, PDFs via PDFKit %@", qp_no_page_column() ? @"off" : @"STAYS", qp_one_renderer() ? @"yes" : @"NO"]);
    BOOL bundle = objc_getClass("QLImageAndTextDisplayBundle") && ZKSwizzle(TPS_QLImageAndTextDisplayBundle, QLImageAndTextDisplayBundle)
               && objc_getClass("QLCustomTextLayer") && ZKSwizzle(TPS_QLCustomTextLayer, QLCustomTextLayer);
    ql_log([NSString stringWithFormat:@"install: QuickLookUI %s, background %@ panel %@ titlebar %@ generic %@ bundle %@ sizing %@ pages %@", h ? "loaded" : dlerror(), bg ? @"OK" : @"FAILED",
            panel ? @"OK" : @"FAILED", bar ? @"OK" : @"FAILED", layer ? @"OK" : @"FAILED", bundle ? @"OK" : @"FAILED", sizing ? @"OK" : @"FAILED", pages ? @"OK" : @"FAILED"]);
}

#pragma mark - scopebar

static void sc_log(NSString *s) {
    FILE *f = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (!f) return;
    fprintf(f, "%ld scopebar: %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL sc_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static BOOL sc_in_service;                                        // the panel service (savepanel section): FinderKit's FI_ twins, Finder's Save Search panel only
static NSView *sc_slice(NSView *v) {
    for (NSView *s = v; s; s = s.superview) if (sc_in_service ? sc_is(s, "FI_TSearchScopeSlice") : sc_is(s, "TSearchScopeSlice")) return !sc_in_service || sp_fwin(s) ? s : nil;
    return nil;
}
// the criteria NSRuleEditor holding v: its delegate is Finder's TSearchCriteriaViewController, in the service FinderKit's twin in Finder's panel
static NSRuleEditor *sc_crit_editor(NSView *v) {
    static Class vck;
    if (!vck) vck = objc_getClass(sc_in_service ? "FI_TSearchCriteriaViewController" : "TSearchCriteriaViewController");
    NSView *ed = v;
    while (ed && ![ed isKindOfClass:NSRuleEditor.class]) ed = ed.superview;
    return vck && [((NSRuleEditor *)ed).delegate isKindOfClass:vck] && (!sc_in_service || sp_fwin(ed)) ? (NSRuleEditor *)ed : nil;
}
static id sc_ivar(id o, const char *name) { Ivar iv = class_getInstanceVariable(object_getClass(o), name); return iv ? object_getIvar(o, iv) : nil; }
static char kOursKey;
static BOOL sc_scope_button(NSButtonCell *c, NSView *v) {
    NSButton *b = [v isKindOfClass:NSButton.class] ? (NSButton *)v : nil;
    return b && c.bezelStyle == NSBezelStyleRecessed && ![c isKindOfClass:NSPopUpButtonCell.class]   // a narrow bar's _scopeDropdown is recessed too: Sequoia's, it titles itself
        && (objc_getAssociatedObject(c, &kOursKey) || sc_slice(b));                                    // ours: before they're in the slice too
}
static BOOL sc_round_button(NSButtonCell *c, NSView *v) {         // Save and + (Sequoia's round-rect buttons)
    return [v isKindOfClass:NSButton.class] && c.bezelStyle == NSBezelStyleRoundRect && sc_slice(v);
}
static void sc_three(NSImage *img, NSRect r) {
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [img drawInRect:NSMakeRect(NSMinX(r), NSMinY(r), 8, 17) fromRect:NSMakeRect(0, 0, 8, 17) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMinX(r) + 8, NSMinY(r), NSWidth(r) - 16, 17) fromRect:NSMakeRect(8, 0, 1, 17) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [img drawInRect:NSMakeRect(NSMaxX(r) - 8, NSMinY(r), 8, 17) fromRect:NSMakeRect(9, 0, 8, 17) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
}
static NSFont *sc_font(void) { return [NSFont fontWithName:@"LucidaGrande-Bold" size:12]; }
static NSColor *sc_grey(int g) { return [NSColor colorWithSRGBRed:g / 255.0 green:g / 255.0 blue:g / 255.0 alpha:1]; }
static NSShadow *sc_shadow(BOOL white, CGFloat a) {
    NSShadow *s = [NSShadow new];
    s.shadowOffset = NSMakeSize(0, -1); s.shadowBlurRadius = 0;
    s.shadowColor = [NSColor colorWithWhite:white ? 1 : 0 alpha:a];
    return s;
}

// SL's scope button: the pill (17 rows: 16 + its emboss) across the frame when chosen, the title centred, baseline 12 under the pill's top
// Finder's criteria row is a plain AppKit NSRuleEditor (the probe logged rows 1, rowHeight 32, in
// TBrowserWindow) and a standalone harness gives its exact tree without a deploy:
// each NSRuleEditorViewSliceRow carries two NSButtons with NSRuleEditorButtonCell (bezel 12, 18x18 - the
// + and -) and the selectors as NSRuleEditorPopupButton with NSRuleEditorPopupButtonCell (bezel 12,
// 149x17 - SL's own popup measures 149x16). Neither reaches sc_scope_button/sc_round_button: both of
// those end in sc_slice(), and these live in the rule editor, not a search scope slice.
static BOOL sc_rule_popup(NSButtonCell *c, NSView *v) {   // the service has every app's rule editors: there only Finder's panel's criteria rows
    static Class k;
    if (!k) k = objc_getClass("NSRuleEditorPopupButtonCell");
    return k && [c isKindOfClass:k] && [v isKindOfClass:NSButton.class] && (!sc_in_service || sc_crit_editor(v));
}
static BOOL sc_rule_round(NSButtonCell *c, NSView *v) {
    static Class k;
    if (!k) k = objc_getClass("NSRuleEditorButtonCell");
    return k && [c isKindOfClass:k] && [v isKindOfClass:NSButton.class] && (!sc_in_service || sc_crit_editor(v));
}
// SL's criteria popup, measured: 149x16 full capsule, #a8a8a8 top / #a5a5a5 bottom border, fill #f6f6f6 →
// #dedede, Lucida Grande 11 inset 8 from the left border, and a 5x3 double chevron whose centre sits 8 in
// from the right border - rows 4..6 and 9..11 of the capsule, i.e. a 2-row gap across its middle.
// apexUp means "points up on screen", resolved against the view's flippedness by the caller via yTop
static void sc_tri(NSRect r, BOOL apexUp, BOOL flip) {
    BOOL apexAtMinY = flip ? apexUp : !apexUp;
    NSBezierPath *p = [NSBezierPath bezierPath];
    if (apexAtMinY) { [p moveToPoint:NSMakePoint(NSMinX(r), NSMaxY(r))]; [p lineToPoint:NSMakePoint(NSMaxX(r), NSMaxY(r))]; [p lineToPoint:NSMakePoint(NSMidX(r), NSMinY(r))]; }
    else            { [p moveToPoint:NSMakePoint(NSMinX(r), NSMinY(r))]; [p lineToPoint:NSMakePoint(NSMaxX(r), NSMinY(r))]; [p lineToPoint:NSMakePoint(NSMidX(r), NSMaxY(r))]; }
    [p closePath]; [p fill];
}
static CGFloat sc_from_top(NSRect r, CGFloat off, CGFloat h, BOOL flip) { return flip ? NSMinY(r) + off : NSMaxY(r) - off - h; }
// The folder scope is held to 60...220 pt (SL and Sequoia alike); SL's TScopeBarRadioButton truncates its tail (setLineBreakMode:4)
// inside the cell's 7 pt a side. AppKit's own cut, trailing space dropped before the ellipsis.
static NSString *sc_fit(NSString *t, NSDictionary *a, CGFloat w) {
    if ([t sizeWithAttributes:a].width <= w) return t;
    NSMutableArray<NSNumber *> *at = [NSMutableArray array];                       // where each composed character starts
    [t enumerateSubstringsInRange:NSMakeRange(0, t.length) options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired
                       usingBlock:^(NSString *x, NSRange r, NSRange e, BOOL *stop) { [at addObject:@(r.location)]; }];
    NSString *(^cut)(NSUInteger) = ^(NSUInteger i) {                                 // the first i characters, trailing space dropped, then the ellipsis
        NSUInteger n = at[i].unsignedIntegerValue;
        while (n && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:[t characterAtIndex:n - 1]]) n--;
        return [[t substringToIndex:n] stringByAppendingString:@"\u2026"];
    };
    NSUInteger lo = 0, hi = at.count;                                                // halve to the longest cut that fits; hi = the whole title
    while (hi - lo > 1) { NSUInteger m = (lo + hi) / 2; if ([cut(m) sizeWithAttributes:a].width <= w) lo = m; else hi = m; }
    return cut(lo);
}
// AppKit had already built this button's separated bezel/title subviews before our
// _wantsSeparatedContentSubviewsInView: could answer NO, so its own title drew on top of ours. Same shape as
// the identity picker's Cancel and the help button: put the survivors away. Once per view, no relayout here.
static void sc_hide_content(NSView *v) {                                                 // every draw, not once: AppKit rebuilds these when the title changes
    for (NSView *k in v.subviews) {
        NSString *n = NSStringFromClass(k.class);
        if (!k.hidden && ([n containsString:@"ButtonBezelView"] || [n containsString:@"ButtonTextField"] || [n containsString:@"ButtonImageView"])) k.hidden = YES;
    }
}
static void sc_rule_popup_draw(NSButtonCell *c, NSRect f, NSView *v) {
    sc_hide_content(v);
    BOOL flip = v.isFlipped;
    CGFloat h = MIN(16, NSHeight(f));
    NSRect r = NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - h) / 2), NSWidth(f), h);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:h / 2 yRadius:h / 2];
    [[[NSGradient alloc] initWithStartingColor:sc_grey(246) endingColor:sc_grey(222)] drawInBezierPath:p angle:flip ? 90 : -90];
    [sc_grey(167) setStroke];
    [p stroke];
    if (c.isHighlighted) tps_press(r);
    NSFont *font = [NSFont fontWithName:@"LucidaGrande" size:11] ?: [NSFont systemFontOfSize:11];
    NSString *t = c.title ?: @"";
    NSDictionary *a = @{NSFontAttributeName: font, NSForegroundColorAttributeName: c.isEnabled ? sc_grey(4) : sc_grey(129)};
    NSSize ts = [t sizeWithAttributes:a];                                                     // drawAtPoint takes the line box's origin in the view's own sense, so centring off MinY works either way
    [t drawAtPoint:NSMakePoint(NSMinX(r) + 8, NSMinY(r) + floor((NSHeight(r) - ts.height) / 2)) withAttributes:a];
    [sc_grey(86) setFill];
    CGFloat cx = NSMaxX(r) - 10.5;                                                            // the chevron's centre sits 8 in from the right border
    sc_tri(NSMakeRect(cx - 2.5, sc_from_top(r, 4, 3, flip), 5, 3), YES, flip);
    sc_tri(NSMakeRect(cx - 2.5, sc_from_top(r, 9, 3, flip), 5, 3), NO, flip);
}
static BOOL sc_draw(NSButtonCell *c, NSRect f, NSView *v) {
    if (sc_rule_popup(c, v)) { sc_rule_popup_draw(c, f, v); return YES; }
    if (sc_rule_round(c, v)) {                                // the criteria row's own + / -, same art as the scope bar's
        sc_hide_content(v);
        BOOL flip = v.isFlipped, minus = [c.image.name isEqualToString:NSImageNameRemoveTemplate] || c.image.size.height <= 6;
        CGFloat top = floor((NSHeight(f) - 17) / 2);
        NSRect r = NSMakeRect(round(NSMidX(f) - 8), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, 16, 17);
        if (!minus) [[TPSCarousel pixelArt:@"scope-plus"] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:c.isEnabled ? 1 : 0.5
                                                               respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
        else { sc_three([TPSCarousel pixelArt:@"scope-save"], r); [sc_grey(134) setFill]; NSRectFill(NSMakeRect(NSMinX(r) + 4, NSMinY(r) + 7, 8, 2)); }
        if (c.isHighlighted) tps_press(r);
        return YES;
    }
    if (sc_round_button(c, v)) {                              // SL's white pill: Save in Lucida 12, or its ⊕ / ⊖
        BOOL flip = v.isFlipped;
        CGFloat top = floor((NSHeight(f) - 17) / 2);
        NSString *t = c.title;                                   // Finder's round button: symbol "plus" / "minus", state = minus (-[TSearchScopeSlice setPlusMinusButtonTitle:])
        BOOL minus = [t isEqualToString:@"-"] || [t isEqualToString:@"\u2212"] || [c.image.name isEqualToString:NSImageNameRemoveTemplate] || (!t.length && c.state == NSControlStateValueOn);
        if (t.length && !minus) {
            NSRect pr = NSMakeRect(NSMinX(f), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, NSWidth(f), 17);
            sc_three([TPSCarousel pixelArt:@"scope-save"], pr);
            if (c.isHighlighted) tps_press(pr);                                          // SL darkens the pill, not the ink, so this goes before the title
            NSFont *font = [NSFont fontWithName:@"LucidaGrande" size:12];
            NSDictionary *a = @{NSFontAttributeName: font, NSForegroundColorAttributeName: c.isEnabled ? NSColor.blackColor : sc_grey(129)};
            CGFloat w = ceil([t sizeWithAttributes:a].width), base = top + 12;
            [t drawWithRect:NSMakeRect(round(NSMinX(f) + (NSWidth(f) - w) / 2), flip ? NSMinY(f) + base : NSMaxY(f) - base, w, 0) options:0 attributes:a];
            return YES;
        }
        NSRect r = NSMakeRect(round(NSMidX(f) - 8), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, 16, 17);
        if (!minus) {
            [[TPSCarousel pixelArt:@"scope-plus"] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:c.isEnabled ? 1 : 0.5 respectFlipped:YES
                                                       hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
            if (c.isHighlighted) tps_press(r);
            return YES;
        }
        sc_three([TPSCarousel pixelArt:@"scope-save"], r);
        if (c.isHighlighted) tps_press(r);                                               // bezel only: the bar is drawn after, at its rest grey
        [sc_grey(134) setFill];
        NSRectFill(NSMakeRect(NSMinX(r) + 4, NSMinY(r) + 7, 8, 2));      // SL's − : the + art's bar
        return YES;
    }
    if (!sc_scope_button(c, v)) return NO;
    BOOL on = c.state == NSControlStateValueOn, flip = v.isFlipped;
    CGFloat top = floor((NSHeight(f) - 17) / 2);                  // the pill's top from the frame's top
    NSRect pill = NSMakeRect(NSMinX(f), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, NSWidth(f), 17);
    if (on) sc_three([TPSCarousel pixelArt:@"scope-selected"], pill);
    NSFont *font = sc_font();
    NSString *t = c.title;
    if (!font || !t.length) return YES;
    NSDictionary *a = @{NSFontAttributeName: font, NSForegroundColorAttributeName: on ? NSColor.whiteColor : sc_grey(45), NSShadowAttributeName: sc_shadow(!on, on ? 0.4 : 0.5)};
    t = sc_fit(t, a, NSWidth(f) - 14);
    CGFloat w = ceil([t sizeWithAttributes:a].width), base = top + 12;
    [t drawWithRect:NSMakeRect(round(NSMinX(f) + (NSWidth(f) - w) / 2), flip ? NSMinY(f) + base : NSMaxY(f) - base, w, 0) options:0 attributes:a];   // the rect's origin IS the baseline: drawAtPoint's line box put it 0.5 pt low at 2x
    return YES;
}

@interface TPS_NSButtonCell_scope : NSButtonCell @end
@implementation TPS_NSButtonCell_scope
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return sc_scope_button(self, v) || sc_round_button(self, v) || sc_rule_popup(self, v) || sc_rule_round(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return sc_scope_button(self, v) || sc_round_button(self, v) || sc_rule_popup(self, v) || sc_rule_round(self, v) ? NO : ZKOrig(BOOL, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { if (!sc_draw(self, f, v)) ZKOrig(void, f, v); }
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v {          // bordered buttons draw bezel + interior separately: all of it here
    if (sc_round_button(self, v) || sc_scope_button(self, v) || sc_rule_popup(self, v) || sc_rule_round(self, v)) { sc_draw(self, v.bounds, v); return; }
    ZKOrig(void, f, v);
}
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { if (!sc_round_button(self, v) && !sc_scope_button(self, v) && !sc_rule_popup(self, v) && !sc_rule_round(self, v)) ZKOrig(void, f, v); }
// NSPopUpButtonCell draws its title from here, not from the interior, so hiding the subviews was never going
// to stop the second copy - ours at x+8 against AppKit's centred one, which is what read as overlapping text.
- (NSRect)drawTitle:(NSAttributedString *)t withFrame:(NSRect)f inView:(NSView *)v {
    return sc_rule_round(self, v) ? NSZeroRect : ZKOrig(NSRect, t, f, v);
}
@end

// NSRuleEditorPopupButtonCell could never be reached from the NSButtonCell swizzle: a probe
// shows every draw entry point on it is implemented by NSPopUpButtonCell, so our
// NSButtonCell IMP is shadowed. That is also exactly why the title doubled - NSPopUpButtonCell's own
// drawWithFrame: called super (giving us the capsule) and then drew its title itself. Its sibling
// NSRuleEditorButtonCell inherits its draws straight from NSButtonCell, so the +/- were fine all along.
// SL's criteria value field, measured off sl-vm-searchbar-boxes_2026-12-02_10-52.png (col x=570): top border
// #848484, inner top shadow #d4d4d4, then #f8f8f8 into a white interior, bottom border #e0e0e0, sides #c1c1c1
// with #f7f7f7 just inside - 19 px tall, square corners. The control is Finder's own TEditTextField
// (cell TTextCell), NOT NSRuleEditorTextField - that one is the static "is" label, 13x14, which is how the
// first attempt boxed the wrong thing. Its frame is already 60x19, so only the drawing was Sequoia's.
// Sequoia also gives it a rounded blue focus ring, which cannot sit on a square field, so that goes too.
static const CGFloat kRuleRow = 25;                                                      // SL's criteria row height; Sequoia's is 32
static BOOL sc_in_browser(NSView *v) {
    if (sc_in_service) return sp_fwin(v);
    static Class bw;
    if (!bw) bw = objc_getClass("TBrowserWindow");
    return bw && [v.window isKindOfClass:bw];
}
static const CGFloat kRuleTextDrop = 2;                                                  // see the baseline note in -drawRect: below
static BOOL sc_in_rule_editor(NSView *v) {
    if (sc_in_service) return sc_crit_editor(v.superview) != nil;
    static Class re;
    if (!re) re = objc_getClass("NSRuleEditor");
    for (NSView *k = v.superview; re && k; k = k.superview) if ([k isKindOfClass:re]) return YES;
    return NO;
}
@interface TPS_TEditTextField : NSTextField @end
@implementation TPS_TEditTextField
- (void)drawRect:(NSRect)r {
    if (!sc_in_rule_editor(self)) { ZKOrig(void, r); return; }                           // Finder reuses this field elsewhere; only the criteria row is ours
    NSTextField *f = (NSTextField *)self;
    if (f.isBezeled) {
        f.bezeled = NO; f.drawsBackground = NO; f.focusRingType = NSFocusRingTypeNone;
        NSTextFieldCell *tc = (NSTextFieldCell *)f.cell;                                 // a bezeled field single-lines and clips; dropping the bezel let the text wrap and spill over the rows above and below
        tc.wraps = NO; tc.scrollable = YES; tc.usesSingleLineMode = YES; tc.lineBreakMode = NSLineBreakByClipping;
    }
    CGFloat h = MIN(19, NSHeight(self.bounds));
    NSRect b = NSMakeRect(0, floor((NSHeight(self.bounds) - h) / 2), NSWidth(self.bounds), h);
    BOOL flip = self.isFlipped;
    [NSColor.whiteColor setFill];
    NSRectFill(b);
    [sc_grey(193) setFill];
    NSRectFill(NSMakeRect(NSMinX(b), NSMinY(b), 1, NSHeight(b)));
    NSRectFill(NSMakeRect(NSMaxX(b) - 1, NSMinY(b), 1, NSHeight(b)));
    [sc_grey(132) setFill];  NSRectFill(NSMakeRect(NSMinX(b), sc_from_top(b, 0, 1, flip), NSWidth(b), 1));
    [sc_grey(212) setFill];  NSRectFill(NSMakeRect(NSMinX(b) + 1, sc_from_top(b, 1, 1, flip), NSWidth(b) - 2, 1));
    [sc_grey(224) setFill];  NSRectFill(NSMakeRect(NSMinX(b), sc_from_top(b, NSHeight(b) - 1, 1, flip), NSWidth(b), 1));
    ZKOrig(void, r);
}
- (NSEdgeInsets)languageAwareOutsets { return sc_in_rule_editor(self) ? NSEdgeInsetsMake(0, -1, 0, -1) : ZKOrig(NSEdgeInsets); }   // un-bezeled, the editor's clip reached 2.5 pt past the box; -1: inside the side borders
@end

// The baseline drop has to happen on the CELL, not here: a CTM translate in the field's -drawRect: moves
// only the cell's own text, and an EDITED field's text is drawn by the field editor, a separate subview -
// which is why the 2 pt never appeared on screen. -drawingRectForBounds: places both, but AppKit only frames the
// field editor with it (-_editingBoundsForBounds:) for a bezeled cell or one answering -_hasInsetEditingBounds YES.
// The second blue was never a focus ring either: it is the field editor's caret, SL's black one now everywhere (tpsmenubar.m caret_install).
@interface TPS_TTextCell : NSTextFieldCell @end
@implementation TPS_TTextCell
- (NSRect)drawingRectForBounds:(NSRect)b {
    NSRect r = ZKOrig(NSRect, b);
    NSView *v = self.controlView;
    if (!v || !sc_in_rule_editor(v)) return r;
    r.origin.y += v.isFlipped ? kRuleTextDrop : -kRuleTextDrop;                          // measured: x-height glyphs land 4 device px (2 pt) above the row's "is"
    return r;
}
- (BOOL)_hasInsetEditingBounds { return sc_in_rule_editor(self.controlView) || ZKOrig(BOOL); }   // un-bezeled, the editor got the bare cell frame: typed text 2 pt high
@end

@interface TPS_NSPopUpButtonCell_scope : NSPopUpButtonCell @end
@implementation TPS_NSPopUpButtonCell_scope
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return sc_rule_popup(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return sc_rule_popup(self, v) ? NO : ZKOrig(BOOL, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { if (sc_rule_popup(self, v)) sc_rule_popup_draw(self, f, v); else ZKOrig(void, f, v); }
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v { if (sc_rule_popup(self, v)) sc_rule_popup_draw(self, v.bounds, v); else ZKOrig(void, f, v); }
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { if (!sc_rule_popup(self, v)) ZKOrig(void, f, v); }
- (NSRect)drawTitle:(NSAttributedString *)t withFrame:(NSRect)f inView:(NSView *)v { return sc_rule_popup(self, v) ? NSZeroRect : ZKOrig(NSRect, t, f, v); }
- (void)drawImage:(NSImage *)i withFrame:(NSRect)f inView:(NSView *)v { if (!sc_rule_popup(self, v)) ZKOrig(void, i, f, v); }
@end

@interface TPSScopeSeparator : NSView @end                     // SL's | between the places and Contents / File Name
@implementation TPSScopeSeparator
- (NSSize)intrinsicContentSize { return NSMakeSize(1, 16); }    // SL: 1x16, the pill's rows above its emboss
- (void)drawRect:(NSRect)r { [sc_grey(146) setFill]; NSRectFill(self.bounds); }
@end

// Contents / File Name: the choice lives on the search controller; File Name re-queries with a names-only search
static char kNameOnlyKey, kFieldsKey;
static id sc_controller(NSView *slice) {
    id d = [slice respondsToSelector:@selector(delegate)] ? ((id (*)(id, SEL))objc_msgSend)(slice, @selector(delegate)) : nil;
    SEL up = NSSelectorFromString(@"updateQueryFromUIAndClearContent:"), sd = NSSelectorFromString(@"scopeSliceDelegate");
    for (int i = 0; i < 3 && d; i++) {
        if ([d respondsToSelector:up]) return d;
        d = [d respondsToSelector:sd] ? ((id (*)(id, SEL))objc_msgSend)(d, sd) : nil;
    }
    return nil;
}
@interface TPSScopeFieldTarget : NSObject @property (weak) NSView *slice; @property (weak) NSButton *contents, *name; @end
@implementation TPSScopeFieldTarget
- (void)pick:(NSButton *)b {
    BOOL nameOnly = b == self.name;
    self.contents.state = nameOnly ? NSControlStateValueOff : NSControlStateValueOn;
    self.name.state = nameOnly ? NSControlStateValueOn : NSControlStateValueOff;
    id c = sc_controller(self.slice);
    if (!c) { sc_log(@"no search controller for the slice"); return; }
    objc_setAssociatedObject(c, &kNameOnlyKey, @(nameOnly), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL, BOOL))objc_msgSend)(c, NSSelectorFromString(@"updateQueryFromUIAndClearContent:"), YES);
}
@end
@interface TPSScopeFieldButton : NSButton @end               // AppKit doesn't route a programmatic recessed button's drawing through its cell
@implementation TPSScopeFieldButton
- (BOOL)wantsUpdateLayer { return NO; }
- (void)drawRect:(NSRect)r { [self.cell drawWithFrame:self.bounds inView:self]; }
@end
static Class sc_sub(Class base, NSString *prefix, NSDictionary<NSString *, Class> *imps) {   // base + donors' IMPs (selector -> class), encodings checked, once per base
    NSString *name = [prefix stringByAppendingString:NSStringFromClass(base)];
    Class c = NSClassFromString(name);
    if (c) return c;
    c = objc_allocateClassPair(base, name.UTF8String, 0);
    if (!c) return nil;
    for (NSString *sel in imps) {
        Method m = class_getInstanceMethod(imps[sel], NSSelectorFromString(sel)), o = class_getInstanceMethod(base, NSSelectorFromString(sel));
        if (!m || (o && strcmp(method_getTypeEncoding(o), method_getTypeEncoding(m)))) { sc_log([NSString stringWithFormat:@"install: %@ FAILED (%@ encoding)", name, sel]); objc_disposeClassPair(c); return nil; }
        class_addMethod(c, method_getName(m), method_getImplementation(m), method_getTypeEncoding(m));
    }
    objc_registerClassPair(c);
    sc_log([NSString stringWithFormat:@"install: %@ (%@)", name, [imps.allKeys componentsJoinedByString:@" "]]);
    return c;
}
static Class sc_drawing_class(Class base) { return sc_sub(base, @"TPSScope_", @{@"drawRect:": TPSScopeFieldButton.class, @"wantsUpdateLayer": TPSScopeFieldButton.class}); }
static NSButton *sc_field_button(NSString *title, CGFloat width, TPSScopeFieldTarget *t) {
    NSButton *b = [[TPSScopeFieldButton alloc] initWithFrame:NSMakeRect(0, 0, width, 17)];
    objc_setAssociatedObject(b.cell, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);    // drawn by the cell from the start (no AppKit subviews)
    b.title = title; b.target = t; b.action = @selector(pick:);
    b.bezelStyle = NSBezelStyleRecessed;
    [b setButtonType:NSButtonTypePushOnPushOff];
    b.font = sc_font();
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.widthAnchor constraintEqualToConstant:width].active = YES;     // SL's nib: 70 / 75
    [b.heightAnchor constraintEqualToConstant:16].active = YES;      // the alignment rect: the recessed bezel adds 1 below, a 17 frame on the scope pills' rows
    return b;
}
@interface TPSScopeLabel : NSTextField @end                   // "Search:" centred like the rest put its baseline 1.5 under SL's (the pills' top + 12)
@implementation TPSScopeLabel
- (NSEdgeInsets)alignmentRectInsets { NSEdgeInsets e = [super alignmentRectInsets]; e.top += 1.5; e.bottom -= 1.5; return e; }   // the frame 1.5 up, same size
@end
static void sc_style(NSView *slice) {
    NSTextField *label = sc_ivar(slice, "_searchTextField");
    NSFont *bold = sc_font();
    if ([label isKindOfClass:NSTextField.class] && bold && ![label.font isEqual:bold]) {     // "Search:": SL's grey Lucida Bold, embossed
        label.font = bold; label.textColor = sc_grey(111); label.shadow = sc_shadow(YES, 0.5);
    }
    if (object_getClass(label) == NSTextField.class) { object_setClass(label, TPSScopeLabel.class); label.superview.needsLayout = YES; }
    NSStackView *stack = sc_ivar(slice, "_stackView");
    for (NSString *n in @[@"_saveButton", @"_plusMinusButton"]) {     // Save / +: drawn by their cells (a subclass of their own class)
        NSButton *b = sc_ivar(slice, n.UTF8String);
        if (![b isKindOfClass:NSButton.class] || [NSStringFromClass(object_getClass(b)) hasPrefix:@"TPSScope_"]) continue;
        SEL up = NSSelectorFromString(@"_updateSubviewsInView:includeTitleTextField:");
        if (b.subviews.count && [b.cell respondsToSelector:up]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(b.cell, up, b, YES);
        Class c = sc_drawing_class(object_getClass(b));
        if (c) { object_setClass(b, c); b.needsDisplay = YES; }
        if (c && [n isEqualToString:@"_saveButton"]) {                // SL's Save: 47 wide (Sequoia's 40), its border 4 px before the circle (the art sits 1 into the round button's 18)
            if (sc_in_service) b.hidden = NO;                          // SL's panel shows it (sl-vm-other-now): FinderKit hides it once (awakeFromNib) and keeps its slot; inert, -saveQuery is empty
            [b.widthAnchor constraintGreaterThanOrEqualToConstant:sc_in_service ? 44 : 47].active = YES;   // SL's panel: 44, 6 px before the circle
            if ([stack isKindOfClass:NSStackView.class]) [stack setCustomSpacing:sc_in_service ? 5 : 3 afterView:b];
        }
    }
    NSView *group = sc_ivar(slice, "_axScopeRadioGroupView");
    if (sc_in_service && bold) for (NSButton *b in group.subviews)   // FinderKit sizes the places off their font: SL's, or Lucida's wider titles truncate
        if ([b isKindOfClass:NSButton.class] && ![b.font isEqual:bold]) { b.font = bold; [b invalidateIntrinsicContentSize]; group.needsLayout = YES; }
    if (![stack isKindOfClass:NSStackView.class] || !group || ![stack.arrangedSubviews containsObject:group]) return;
    TPSScopeFieldTarget *t = objc_getAssociatedObject(slice, &kFieldsKey);
    if (!t) {
        t = [TPSScopeFieldTarget new];
        t.slice = slice;
        t.contents = sc_field_button(@"Contents", 70, t);
        t.name = sc_field_button(@"File Name", 75, t);
        id c = sc_controller(slice);
        BOOL nameOnly = c && [objc_getAssociatedObject(c, &kNameOnlyKey) boolValue];
        t.contents.state = nameOnly ? NSControlStateValueOff : NSControlStateValueOn;
        t.name.state = nameOnly ? NSControlStateValueOn : NSControlStateValueOff;
        objc_setAssociatedObject(slice, &kFieldsKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        static BOOL dumped;
        if (!dumped) { dumped = YES; NSWindow *w = slice.window; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (w) tps_dump_window(w); }); }
    }
    if ([stack.arrangedSubviews containsObject:t.contents]) return;
    TPSScopeSeparator *sep = [[TPSScopeSeparator alloc] initWithFrame:NSMakeRect(0, 0, 1, 16)];
    NSUInteger i = [stack.arrangedSubviews indexOfObject:group] + 1;
    [stack insertArrangedSubview:sep atIndex:i];
    [stack insertArrangedSubview:t.contents atIndex:i + 1];
    [stack insertArrangedSubview:t.name atIndex:i + 2];
    [stack setCustomSpacing:10 afterView:group];                    // SL: the places, 10, |, 10, Contents (maxX + 21), 8, File Name
    NSView *dd = sc_ivar(slice, "_scopeDropdown");                  // a narrow bar swaps this in for the places; SL's | is 10 after either
    if ([stack.arrangedSubviews containsObject:dd]) [stack setCustomSpacing:10 afterView:dd];
    [stack setCustomSpacing:10 afterView:sep];
    [stack setCustomSpacing:8 afterView:t.contents];
    if (sc_in_service) {                                            // FinderKit's bar detaches by priority (places 100, Save 150, "Search:" 200) and loops on a must-hold that never fits: ours go first, together
        for (NSView *v in @[sep, t.contents, t.name]) [stack setVisibilityPriority:90 forView:v];
        if (label) [stack setCustomSpacing:8 afterView:label];     // SL's panel (VM): "Search:", 8, the places; |, 8, Contents
        [stack setCustomSpacing:8 afterView:sep];
    }
}

// SL's scope row is 25 pt (24 of bar + its #bfbfbf line, sl-vm-searchbar x=700 rows 117..141), pills / | / Save / circle 4 under its top.
// Sequoia's SearchScopeSlice.nib pins the slice's own height == 32; the slice stack and the list follow it.
// The scope stack centres on alignment rects (pills and Save 16, the round button 18, |16): in the 24 above the line they land on 4.
static const CGFloat kScopeRow = 25;
@interface TPS_TSearchScopeSlice : NSView @end
@implementation TPS_TSearchScopeSlice
- (void)layout { ZKOrig(void); sc_style(self); }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-missing-super-calls"   // ZKOrig is the super call
- (void)updateConstraints {
    NSView *st = sc_in_browser(self) ? sc_ivar(self, "_stackView") : nil;
    for (NSLayoutConstraint *c in st ? self.constraints : @[]) {                        // the nib's own (not AppKit's content-size ones)
        if (![c isMemberOfClass:NSLayoutConstraint.class]) continue;
        CGFloat k = c.constant;
        if (c.firstItem == self && !c.secondItem && c.firstAttribute == NSLayoutAttributeHeight && c.relation == NSLayoutRelationEqual) k = kScopeRow;
        else if (c.firstAttribute == NSLayoutAttributeBottom && c.secondAttribute == NSLayoutAttributeBottom && ((c.firstItem == self && c.secondItem == st) || (c.firstItem == st && c.secondItem == self)))
            k = c.firstItem == self ? 1 : -1;                                            // the stack ends on the line: V:[stack]-(1)-|
        if (c.constant != k) c.constant = k;
    }
    ZKOrig(void);
}
#pragma clang diagnostic pop
- (void)viewDidMoveToWindow { ZKOrig(void); self.needsUpdateConstraints = YES; if (sc_in_service) sp_search_changed(self); }   // the browser-window test needs the window
- (void)viewWillMoveToWindow:(NSWindow *)w { if (sc_in_service && !w) sp_search_changed(self); ZKOrig(void, w); }   // the panel's nav row leaves search mode (still in its tree here)
@end

static NSString *sc_escape(NSString *s) {
    return [[[s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]
            stringByReplacingOccurrencesOfString:@"*" withString:@"\\*"];
}
@interface TPS_TSearchSliceController : NSViewController @end
@implementation TPS_TSearchSliceController
- (id)queryStringForSearchField {
    id q = ZKOrig(id);
    if (![objc_getAssociatedObject(self, &kNameOnlyKey) boolValue]) return q;
    NSSearchField *f = [self respondsToSelector:@selector(currentSearchField)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(currentSearchField)) : nil;
    SEL sg = NSSelectorFromString(@"suggestions");
    if ([f respondsToSelector:sg] && [((id (*)(id, SEL))objc_msgSend)(f, sg) count]) return q;      // tokens say what they match
    NSString *text = [f.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return text.length ? [NSString stringWithFormat:@"(kMDItemDisplayName == \"*%@*\"cd)", sc_escape(text)] : q;
}
@end

// SL had no suggestions menu (typing searched; the scope bar narrowed it): Finder's field fetches none in a browser window,
// and the query is the typed text (Contents / File Name do what the menu's two rows did)
@interface TPS_SGTSearchField : NSSearchField @end
@implementation TPS_SGTSearchField
- (void)_launchSuggestionsWithInput:(id)input readyBlock:(void (^)(void))block {
    if (!(sc_in_service ? sp_fwin(self) : tb_finder(self.window))) { ZKOrig(void, input, block); return; }
    if (block) dispatch_async(dispatch_get_main_queue(), block);   // the block reposts the text-did-change notification Finder's search starts from
}
- (BOOL)becomeFirstResponder { BOOL ok = ZKOrig(BOOL); if (tl_search_ours(self)) tl_search_soon(self); return ok; }   // SGTSearchField's own IMPs: the NSSearchField hooks may not run
- (void)textDidEndEditing:(NSNotification *)n { ZKOrig(void, n); if (tl_search_ours(self)) tl_search_soon(self); }
@end
@interface TPS_TBrowserContainerController_search : NSObject @end
@implementation TPS_TBrowserContainerController_search
- (BOOL)usesSuggestions { return NO; }
@end

// SL's criteria rows are exactly 25 pt and the file list starts on the very next row - measured on
// sl-vm-criteria-rows_2026-12-02_11-36.png at x=700: scope row 113..137, criteria row 1 138..162 (with a
// #c6c6c6 separator at 162), criteria row 2 163..187, white list from 188. Sequoia uses 32, and those extra
// 7 pt a row are the slack under the last row. Everything in the row is 17 pt or less, so
// 25 still fits. Setting rowHeight re-enters -layout, hence the guard.
static NSView *sc_rule_row(NSView *deco);
static void sc_repaint_decos(NSView *v) { for (NSView *s in v.subviews) { if (sc_rule_row(s)) s.needsDisplay = YES; sc_repaint_decos(s); } }
static char kRuleRowsKey;
@interface TPS_NSRuleEditor_scope : NSRuleEditor @end
@implementation TPS_NSRuleEditor_scope
- (void)layout {
    BOOL ours = sc_in_service ? sc_crit_editor(self) != nil : sc_in_browser(self);
    if (ours && fabs(self.rowHeight - kRuleRow) > 0.5) self.rowHeight = kRuleRow;
    ZKOrig(void);
    if (!ours || [objc_getAssociatedObject(self, &kRuleRowsKey) integerValue] == self.numberOfRows) return;
    objc_setAssociatedObject(self, &kRuleRowsKey, @(self.numberOfRows), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    sc_repaint_decos(self);                                                              // the darker last-row line moved: a row added under row 0 kept #9d9d9d
}
@end
// 11:49's regression was NOT a wrong-view gate: the criteria editor really is the only NSRuleEditor in
// Finder. It was a NAME test - the scope bar is a TSearchScopeSlice : NSNavBannerView, so hiding every
// subview whose class name contains "Banner" hid the scope row itself. Never match class names here.

// The criteria rows are the only NSRuleEditor in Finder and TSearchCriteriaViewController is its delegate by
// construction (-configureView does setDelegate:self on its own view), so two class identities and no string
// comparison pin a criteria row exactly (the service: FinderKit's twin, Finder's panel only). Elsewhere the VC class is nil and this fails CLOSED.
static NSView *sc_rule_row(NSView *deco) {                                               // deco -> NSBannerView -> slice row, or nil
    static Class rowk;
    if (!rowk) rowk = objc_getClass("NSRuleEditorViewSliceRow");
    NSView *row = deco.superview.superview;
    return rowk && [row isKindOfClass:rowk] && sc_crit_editor(row) && sc_in_browser(row) ? row : nil;
}

// SL: flat #ededed under a #f8f9f8 hairline, #c6c6c6 between rows, #9d9d9d closing the bar under the last
// (sl-vm-criteria-rows_2026-12-02_11-36.png, col x=700, read raw). Paint the decoration view rather than
// hiding the banner: the decoration IS the banner's child, so hiding the banner hides the painter.
// The scope row's own banner (deco -> NSBannerView -> TSearchScopeSlice): SL's bar, 237 -> 216 over 24 rows, then #bfbfbf
// (sl-vm-searchbar / sl-vm-criteria-rows x=700, same with criteria open). Sequoia's was its material (white inactive) under a #dddddd hairline.
static BOOL sc_scope_deco(NSView *deco) { NSView *s = deco.superview.superview; return s && sc_slice(s) == s && sc_in_browser(s); }
@interface TPS_NSBannerDecoration : NSView @end
@implementation TPS_NSBannerDecoration
- (BOOL)wantsUpdateLayer { return sc_rule_row(self) || sc_scope_deco(self) ? NO : ZKOrig(BOOL); }
// AppKit's: CoreUI's divider blend under the banner's VibrantLight = plusD on our layer, the bar plus-darkered onto the banner's material
- (int)_vibrancyBlendMode { return sc_rule_row(self) || sc_scope_deco(self) ? 0 : ZKOrig(int); }   // both painted SL-opaque
- (void)drawRect:(NSRect)r {
    NSRect b = self.bounds;
    BOOL flip = self.isFlipped;
    if (sc_scope_deco(self)) {
        [[[NSGradient alloc] initWithStartingColor:sc_grey(237) endingColor:sc_grey(216)] drawInRect:NSMakeRect(NSMinX(b), sc_from_top(b, 0, NSHeight(b) - 1, flip), NSWidth(b), NSHeight(b) - 1) angle:flip ? 90 : -90];
        [sc_grey(sc_in_service ? 183 : 191) setFill]; NSRectFill(NSMakeRect(NSMinX(b), sc_from_top(b, NSHeight(b) - 1, 1, flip), NSWidth(b), 1));   // the panel's line #b7b7b7 (VM)
        return;
    }
    NSView *row = sc_rule_row(self);
    if (!row) { ZKOrig(void, r); return; }
    [sc_grey(237) setFill]; NSRectFill(b);
    [sc_grey(248) setFill]; NSRectFill(NSMakeRect(NSMinX(b), sc_from_top(b, 0, 1, flip), NSWidth(b), 1));
    NSView *ed = row;
    while (ed && ![ed isKindOfClass:NSRuleEditor.class]) ed = ed.superview;
    SEL ri = NSSelectorFromString(@"rowIndex");
    NSInteger idx = [row respondsToSelector:ri] ? ((NSInteger (*)(id, SEL))objc_msgSend)(row, ri) : -1;
    BOOL last = ed && idx >= 0 && idx == ((NSRuleEditor *)ed).numberOfRows - 1;
    [sc_grey(last ? 157 : 198) setFill];
    NSRectFill(NSMakeRect(NSMinX(b), sc_from_top(b, NSHeight(b) - 1, 1, flip), NSWidth(b), 1));
}
@end

// FinderKit's FI_TEditTextField / FI_TTextCell own none of the field hooks: added class-wide they took every app's panel fields off AppKit's
// layer drawing (an Open panel's value field re-rendered). Finder's panel's criteria fields get them per instance; ZKOrig then reaches the FI_ class.
static void sc_crit_fields(NSView *row) {
    static Class fk, ck, fc, cc;
    if (!fk) { fk = objc_getClass("FI_TEditTextField"); ck = objc_getClass("FI_TTextCell"); }
    if (fk && ck && !fc) {
        fc = sc_sub(fk, @"TPSCrit_", @{@"drawRect:": TPS_TEditTextField.class, @"languageAwareOutsets": TPS_TEditTextField.class, @"wantsUpdateLayer": TPSScopeFieldButton.class});
        cc = sc_sub(ck, @"TPSCrit_", @{@"drawingRectForBounds:": TPS_TTextCell.class, @"_hasInsetEditingBounds": TPS_TTextCell.class});
    }
    for (NSTextField *f in row.subviews)                                                 // exact classes: a KVO subclass is left
        if (fc && cc && object_getClass(f) == fk && object_getClass(f.cell) == ck) { object_setClass(f.cell, cc); object_setClass(f, fc); f.needsDisplay = YES; }
}
// AppKit re-centres the popups and the "is" label when rowHeight changes but keeps the +/- buttons at the y
// it chose when the row was BUILT (7, centred for Sequoia's 32). The row is NOT flipped, so y=7 in a 25-pt
// row is flush to its TOP - the measured symptom. Only these two need moving.
@interface TPS_NSRuleEditorViewSliceRow : NSView @end
@implementation TPS_NSRuleEditorViewSliceRow
- (void)layout {
    ZKOrig(void);                                                                        // AppKit assigns the children's frames here
    if (!sc_crit_editor(self)) return;
    if (sc_in_service) sc_crit_fields(self);
    for (NSString *n in @[@"_addButton", @"_subtractButton"]) {
        NSView *b = sc_ivar(self, n.UTF8String);
        if (!b) continue;
        CGFloat y = round((NSHeight(self.bounds) - NSHeight(b.frame)) / 2);
        if (fabs(NSMinY(b.frame) - y) > 0.5)                                             // guard makes the steady state a fixed point: N writes, then N+1 matches
            b.frame = NSMakeRect(NSMinX(b.frame), y, NSWidth(b.frame), NSHeight(b.frame));
    }
}
@end

// SL's title icon for a search, any scope: TMDQueryAliasNode's (SL 0x1000d1d16), SmartFolder.icns = the sidebar's All Images art,
// while it has no saved file. Finder 15 keeps the class: searchTarget is the first TMDQueryAliasNode in the container's path, and
// an unsaved search's proxy node carries it (a saved one's proxy is its file: the file's icon, as SL)
static ptrdiff_t sc_proxy_off;                                                           // TScriptableWindowController's _proxyNode (TFENode)
static void *(*sc_custom_node)(void *);                                                  // DesktopServicesPriv's _NodeGetCustomNode
static NSImage *sc_title_icon(id wc) {
    id c = [wc respondsToSelector:@selector(activeContainer)] ? ((id (*)(id, SEL))objc_msgSend)(wc, @selector(activeContainer)) : nil;
    void *search = [c respondsToSelector:@selector(searchTarget)] ? ((void *(*)(id, SEL))objc_msgSend)(c, @selector(searchTarget)) : NULL;
    void *proxy = search ? *(void **)((char *)(__bridge void *)wc + sc_proxy_off) : NULL, *mine = proxy ? sc_custom_node(proxy) : NULL;
    static int n;
    if (search && n < 8) { n++; sc_log([NSString stringWithFormat:@"title icon: search %p, proxy's %p -> %s", search, mine, mine == search ? "SL smart folder" : "Finder's"]); }
    return mine && mine == search ? sb_icon(@"SmartFolderIcon") : nil;
}
@interface TPS_TScriptableWindowController : NSWindowController @end
@implementation TPS_TScriptableWindowController
- (id)windowIcon { return sc_title_icon(self) ?: ZKOrig(id); }
@end

void scopebar_install(void) {
    dlopen("/System/Library/PrivateFrameworks/Suggestions.framework/Suggestions", RTLD_LAZY);      // SGTSearchField's; not loaded yet at install
    BOOL field = objc_getClass("SGTSearchField") && ZKSwizzle(TPS_SGTSearchField, SGTSearchField);
    BOOL uses = objc_getClass("TBrowserContainerController") && ZKSwizzle(TPS_TBrowserContainerController_search, TBrowserContainerController);
    sc_log([NSString stringWithFormat:@"install: suggestions off: field %@ controller %@", field ? @"OK" : @"FAILED", uses ? @"OK" : @"FAILED"]);
    BOOL cell = ZKSwizzle(TPS_NSButtonCell_scope, NSButtonCell);
    BOOL pop = ZKSwizzle(TPS_NSPopUpButtonCell_scope, NSPopUpButtonCell);                // the criteria selectors: NSButtonCell's IMPs are shadowed here
    BOOL rtf = objc_getClass("TEditTextField") && ZKSwizzle(TPS_TEditTextField, TEditTextField);
    BOOL tcell = objc_getClass("TTextCell") && ZKSwizzle(TPS_TTextCell, TTextCell);
    BOOL slice = objc_getClass("TSearchScopeSlice") && ZKSwizzle(TPS_TSearchScopeSlice, TSearchScopeSlice);
    BOOL ctrl = objc_getClass("TSearchSliceController") && ZKSwizzle(TPS_TSearchSliceController, TSearchSliceController);
    sc_log([NSString stringWithFormat:@"install: cell %@ popup %@ rulefield %@ rulecell %@ slice %@ controller %@", cell ? @"OK" : @"FAILED", pop ? @"OK" : @"FAILED", rtf ? @"OK" : @"FAILED", tcell ? @"OK" : @"FAILED", slice ? @"OK" : @"FAILED", ctrl ? @"OK" : @"FAILED"]);
    BOOL rule = objc_getClass("NSRuleEditor") && ZKSwizzle(TPS_NSRuleEditor_scope, NSRuleEditor);
    BOOL deco = objc_getClass("_NSBannerDecorationView") && ZKSwizzle(TPS_NSBannerDecoration, _NSBannerDecorationView);
    BOOL srow = objc_getClass("NSRuleEditorViewSliceRow") && ZKSwizzle(TPS_NSRuleEditorViewSliceRow, NSRuleEditorViewSliceRow);
    sc_log([NSString stringWithFormat:@"install: rule editor row height %@ background %@ centring %@",
            rule ? @"OK" : @"FAILED", deco ? @"OK" : @"FAILED", srow ? @"OK" : @"FAILED"]);
    Class swc = objc_getClass("TScriptableWindowController"), bcc = objc_getClass("TBrowserContainerController");
    Ivar pn = swc ? class_getInstanceVariable(swc, "_proxyNode") : NULL;
    Method st = bcc ? class_getInstanceMethod(bcc, @selector(searchTarget)) : NULL;
    const char *pe = pn ? ivar_getTypeEncoding(pn) : NULL, *se = st ? method_getTypeEncoding(st) : NULL;
    sc_custom_node = (void *(*)(void *))dlsym(RTLD_DEFAULT, "_NodeGetCustomNode");
    if (pn) sc_proxy_off = ivar_getOffset(pn);
    BOOL icon = pe && !strncmp(pe, "{TFENode=", 9) && se && !strcmp(se, "^v16@0:8") && sc_custom_node
        && ZKSwizzle(TPS_TScriptableWindowController, TScriptableWindowController);
    sc_log([NSString stringWithFormat:@"install: search title icon %@ (_proxyNode %s, searchTarget %s, _NodeGetCustomNode %p)", icon ? @"OK" : @"FAILED", pe ?: "-", se ?: "-", (void *)sc_custom_node]);
}

#pragma mark - connecting

static const void *kCTSKey = &kCTSKey;
static int cts_kind(id wc) {
    Ivar iv = class_getInstanceVariable(object_getClass(wc), "_kind");
    return iv && !strcmp(ivar_getTypeEncoding(iv), "i") ? *(int *)((uint8_t *)(__bridge void *)wc + ivar_getOffset(iv)) : -1;
}
static id cts_ivar(id o, const char *n) { Ivar iv = class_getInstanceVariable(object_getClass(o), n); return iv ? object_getIvar(o, iv) : nil; }
static NSImage *cts_globe(void) { return [TPSCarousel icon:@"net-GenericNetworkIcon"]; }
static NSImage *cts_stop(BOOL pressed) {                                           // 14 pt, black at 25% (pressed 40%: a guess)
    static NSImage *img[2];
    if (!img[pressed]) {
        NSImage *pdf = [TPSCarousel vector:@"glyph-stopprogress"];
        CGFloat a = pressed ? 0.40 : 0.25;
        if (pdf) img[pressed] = [NSImage imageWithSize:NSMakeSize(14, 14) flipped:NO drawingHandler:^BOOL(NSRect r) {
            [pdf drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:a]; return YES; }];
    }
    return img[pressed];
}

@interface TPSBarberPole : NSView
@end
@implementation TPSBarberPole { NSTimer *_tick; NSTimeInterval _t0; NSInteger _phase; }
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {
    [_tick invalidate]; _tick = nil;
    if (!self.window) return;
    _t0 = NSProcessInfo.processInfo.systemUptime;
    __weak TPSBarberPole *w = self;
    _tick = [NSTimer timerWithTimeInterval:1.0 / 30 repeats:YES block:^(NSTimer *t) {
        TPSBarberPole *s = w;
        if (!s) { [t invalidate]; return; }
        NSInteger p = (NSInteger)((NSProcessInfo.processInfo.systemUptime - s->_t0) * 30) % 16;   // 30 px/s in 1-px steps (SL CoreUI)
        if (p != s->_phase) { s->_phase = p; s.needsDisplay = YES; }
    }];
    [NSRunLoop.mainRunLoop addTimer:_tick forMode:NSRunLoopCommonModes];
}
- (void)drawRect:(NSRect)r {
    static const uint8_t side[12] = {5, 16, 21, 21, 21, 21, 21, 21, 21, 21, 16, 5}, cap[2] = {47, 16}, fill[2] = {63, 21};
    CGFloat W = NSWidth(self.bounds);
    for (int y = 0; y < 12; y++) {                                                 // the track's shadow (pxm# 2329/2330)
        [[NSColor colorWithWhite:0 alpha:side[y] / 255.0] set];
        NSRectFillUsingOperation(NSMakeRect(0, y, 1, 1), NSCompositingOperationSourceOver);
        NSRectFillUsingOperation(NSMakeRect(W - 1, y, 1, 1), NSCompositingOperationSourceOver);
    }
    for (int k = 0; k < 2; k++) {
        [[NSColor colorWithWhite:0 alpha:cap[k] / 255.0] set];
        NSRectFillUsingOperation(NSMakeRect(1, 10 + k, 1, 1), NSCompositingOperationSourceOver);
        NSRectFillUsingOperation(NSMakeRect(W - 2, 10 + k, 1, 1), NSCompositingOperationSourceOver);
        [[NSColor colorWithWhite:0 alpha:fill[k] / 255.0] set];
        NSRectFillUsingOperation(NSMakeRect(2, 10 + k, W - 4, 1), NSCompositingOperationSourceOver);
    }
    NSImage *tile = [TPSCarousel pixelArt:@"barberpole-small"];                     // pxm# 2331, opaque, 1 px inside each end
    NSRect ind = NSMakeRect(1, 0, W - 2, 10);
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(ind);
    for (CGFloat x = NSMinX(ind) + _phase - 16; x < NSMaxX(ind); x += 16)
        [tile drawInRect:NSMakeRect(x, 0, 16, 10) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    [NSGraphicsContext restoreGraphicsState];
}
@end

static NSRect cts_r(NSView *root, CGFloat hide, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {   // SL's top-left coordinates, under Finder's hidden strip
    return root.isFlipped ? NSMakeRect(x, y + hide, w, h) : NSMakeRect(x, NSHeight(root.bounds) - y - hide - h, w, h);
}
static void cts_put(NSView *v, NSRect f) {                                          // pinned to the top, so they keep their place as the row grows
    v.translatesAutoresizingMaskIntoConstraints = YES;
    v.autoresizingMask = NSViewMaxXMargin | (v.superview.isFlipped ? NSViewMaxYMargin : NSViewMinYMargin);
    v.frame = f;
}
static const void *kCTSFontKey = &kCTSFontKey;
@interface TPS_TTextField_cts : NSTextField
@end
@implementation TPS_TTextField_cts
- (void)_setBestFitAttributedString:(NSAttributedString *)s {                      // Finder's best-fit label strings carry their own (system) font
    NSFont *f = objc_getAssociatedObject(self, kCTSFontKey);
    if (f && s.length) {
        NSMutableAttributedString *m = [s mutableCopy];
        [m addAttributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: NSColor.blackColor} range:NSMakeRange(0, m.length)];
        s = m;
    }
    ZKOrig(void, s);
}
@end
static void cts_skin(id vc) {                                                      // what Finder re-applies after us: fonts, ink, the stop glyph
    NSTextField *title = cts_ivar(vc, "_itemsProgressTextField"), *sub = cts_ivar(vc, "_sizeProgressTextField");
    NSButton *stop = cts_ivar(vc, "_cancelButton");
    if (!objc_getAssociatedObject(title, kCTSFontKey)) objc_setAssociatedObject(title, kCTSFontKey, iw_lucida(11, NO), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSAttributedString *a = title.attributedStringValue;                           // the label is a best-fit string: re-font it through Finder's own funnel, not setFont: (that drops the best fit)
    SEL bf = sel_registerName("_setBestFitAttributedString:");
    if (a.length && ![[a attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] isEqual:objc_getAssociatedObject(title, kCTSFontKey)] && [title respondsToSelector:bf])
        ((void (*)(id, SEL, id))objc_msgSend)(title, bf, a);
    if (![sub.font.fontName isEqualToString:@"LucidaGrande"] || sub.font.pointSize != 10) sub.font = iw_lucida(10, NO);
    sub.textColor = NSColor.blackColor;
    if (stop.image != cts_stop(NO)) {
        stop.bordered = NO; stop.imagePosition = NSImageOnly; stop.imageScaling = NSImageScaleNone;
        [stop setButtonType:NSButtonTypeMomentaryChange]; stop.image = cts_stop(NO); stop.alternateImage = cts_stop(YES);
    }
}
static void cts_style(id vc, CGFloat hide) {                                       // SL's row: 399x68 visible (VM pixels, top-left origin)
    if (objc_getAssociatedObject(vc, kCTSKey)) { cts_skin(vc); return; }
    NSView *root = [vc view], *bar = cts_ivar(vc, "_progress");
    NSImageView *icon = cts_ivar(vc, "_imageView");
    NSTextField *title = cts_ivar(vc, "_itemsProgressTextField"), *sub = cts_ivar(vc, "_sizeProgressTextField");
    NSButton *stop = cts_ivar(vc, "_cancelButton");
    NSImage *globe = cts_globe();
    if (!root || !icon || !title || !sub || !bar || !stop || !globe || !cts_stop(NO) || ![TPSCarousel pixelArt:@"barberpole-small"]) { tps_log("connecting: row left stock"); return; }
    objc_setAssociatedObject(vc, kCTSKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSArray *mine = @[icon, title, sub, bar, stop];
    NSMutableArray *off = [NSMutableArray array];
    for (NSLayoutConstraint *c in root.constraints) if ([mine containsObject:c.firstItem] || [mine containsObject:c.secondItem]) [off addObject:c];
    for (NSView *v in mine) [off addObjectsFromArray:v.constraints];
    [NSLayoutConstraint deactivateConstraints:off];
    [root.heightAnchor constraintEqualToConstant:68 + hide].active = YES;
    NSLayoutConstraint *w = [root.widthAnchor constraintEqualToConstant:399]; w.priority = 999; w.active = YES;
    cts_put(icon, cts_r(root, hide, 11, 14, 32, 32)); icon.imageScaling = NSImageScaleNone;
    cts_put(title, cts_r(root, hide, 60, 7, 305, 16));
    cts_put(sub, cts_r(root, hide, 61, 47, 304, 13));
    cts_put(stop, cts_r(root, hide, 373, 28, 14, 14));
    bar.hidden = YES;
    TPSBarberPole *pole = [[TPSBarberPole alloc] initWithFrame:cts_r(root, hide, 59, 30, 307, 12)];
    pole.autoresizingMask = NSViewMaxXMargin | (root.isFlipped ? NSViewMaxYMargin : NSViewMinYMargin);
    [root addSubview:pole];
    cts_skin(vc);
    ((void (*)(id, SEL, id))objc_msgSend)(vc, @selector(setImage:), globe);
    if ([vc respondsToSelector:@selector(updateTrackingAreas)]) ((void (*)(id, SEL))objc_msgSend)(vc, @selector(updateTrackingAreas));   // hover rect follows the button
}
static void cts_style_all(NSView *v, CGFloat hide) {                               // a row = a view whose next responder is its status controller
    static Class sc;
    if (!sc) sc = objc_getClass("TProgressStatusViewController");
    for (NSView *s in v.subviews) { id r = s.nextResponder; if (sc && [r isKindOfClass:sc] && [r view] == s) cts_style(r, hide); else cts_style_all(s, hide); }
}
static CGFloat cts_hide(id wc) {                                                   // Finder lifts its stack by calculateStackViewYOffset (-6): that strip of the row never shows
    SEL s = sel_registerName("calculateStackViewYOffset");
    double o = [wc respondsToSelector:s] ? ((double (*)(id, SEL))objc_msgSend)(wc, s) : -6;
    return o < 0 ? -o : 0;
}

static void cts_dump(NSWindow *w) {
    if (!w || objc_getAssociatedObject(w, kCTSKey)) return;
    objc_setAssociatedObject(w, kCTSKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableString *m = [NSMutableString stringWithFormat:@"connecting: window %@ content %@\n", NSStringFromRect(w.frame), NSStringFromRect(w.contentView.frame)];
    __block void (^find)(NSView *) = nil;
    void (^f)(NSView *) = ^(NSView *v) {
        if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).attributedStringValue.length)
            [m appendFormat:@"  field \"%@\" draws in %@\n", ((NSTextField *)v).stringValue, [((NSTextField *)v).attributedStringValue attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL]];
        if ([v.nextResponder isKindOfClass:objc_getClass("TProgressStatusViewController")]) {
            for (NSView *x = v; x && x != w.contentView; x = x.superview) {
                [m appendFormat:@"  %@ %@ ambiguous=%d\n", x.class, NSStringFromRect([x convertRect:x.bounds toView:nil]), x.hasAmbiguousLayout];
                for (NSLayoutConstraint *k in [x constraintsAffectingLayoutForOrientation:NSLayoutConstraintOrientationVertical]) [m appendFormat:@"    %@\n", k];
            }
        }
        for (NSView *s in v.subviews) find(s);
    };
    find = f;
    find(w.contentView);
    tps_logf(m);
    tps_dump_window(w);
}

@interface TPS_TProgressWindowController : NSWindowController
@end
@implementation TPS_TProgressWindowController
- (void)windowDidLoad {
    ZKOrig(void);
    if (cts_kind(self) != 1) return;
    NSWindow *w = self.window;
    w.titlebarAppearsTransparent = NO; w.titleVisibility = NSWindowTitleVisible;    // titlebar.m: SL's "app" bar with the title
    w.styleMask &= ~(NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView);
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    w.backgroundColor = NSColor.whiteColor;
}
- (void)addProgressView:(id)pv toEnd:(BOOL)end {
    ZKOrig(void, pv, end);
    if (cts_kind(self) != 1) return;
    NSView *c = self.window.contentView;
    CGFloat hide = cts_hide(self);
    cts_style_all(c, hide);
    __weak NSWindow *ww = self.window;
    dispatch_async(dispatch_get_main_queue(), ^{ cts_style_all(c, hide); });      // the status view can land a turn later
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ cts_style_all(c, hide); cts_dump(ww); });
}
@end

@interface TPS_TProgressStatusViewController : NSViewController
@end
@implementation TPS_TProgressStatusViewController
- (void)setImage:(NSImage *)i { ZKOrig(void, objc_getAssociatedObject(self, kCTSKey) ? cts_globe() : i); }   // Finder's async Network icon arrives late
- (void)configureView { ZKOrig(void); if (objc_getAssociatedObject(self, kCTSKey)) cts_skin(self); }
- (void)setTitleString:(NSString *)t { ZKOrig(void, t); if (objc_getAssociatedObject(self, kCTSKey)) cts_skin(self); }
@end

void connecting_install(void) {
    BOOL w = objc_getClass("TProgressWindowController") && ZKSwizzle(TPS_TProgressWindowController, TProgressWindowController);
    BOOL s = objc_getClass("TProgressStatusViewController") && ZKSwizzle(TPS_TProgressStatusViewController, TProgressStatusViewController);
    Method bf = objc_getClass("TTextField") ? class_getInstanceMethod(objc_getClass("TTextField"), sel_registerName("_setBestFitAttributedString:")) : NULL;
    BOOL t = bf && !strcmp(method_getTypeEncoding(bf), "v24@0:8@16") && ZKSwizzle(TPS_TTextField_cts, TTextField);
    tps_log(w && s && t ? "install: connecting OK" : "install: connecting FAILED");
}

#pragma mark - connectto

static const void *kCTOKey = &kCTOKey;
static BOOL cto_ready;
static NSString *cto_kind(NSCell *c) { return objc_getAssociatedObject(c, kCTOKey); }
static void cto_nine(NSString *name, NSRect r, NSView *v, CGFloat l, CGFloat rt, CGFloat t, CGFloat b) {   // caps l/rt/t/b round 1-px fills
    NSImage *img = [TPSCarousel pixelArt:name];
    CGFloat W = img.size.width, H = img.size.height;
    CGFloat sx[3] = {0, l, W - rt}, sw[3] = {l, 1, rt}, sy[3] = {H - t, H - t - 1, 0}, sh[3] = {t, 1, b};
    CGFloat dx[3] = {NSMinX(r), NSMinX(r) + l, NSMaxX(r) - rt}, dw[3] = {l, NSWidth(r) - l - rt, rt};
    CGFloat dy[3] = {NSMaxY(r) - t, NSMinY(r) + b, NSMinY(r)}, dh[3] = {t, NSHeight(r) - t - b, b};
    if (v.isFlipped) { dy[0] = NSMinY(r); dy[1] = NSMinY(r) + t; dy[2] = NSMaxY(r) - b; }
    for (int i = 0; i < 3; i++) for (int k = 0; k < 3; k++)
        [img drawInRect:NSMakeRect(dx[k], dy[i], dw[k], dh[i]) fromRect:NSMakeRect(sx[k], sy[i], sw[k], sh[i]) operation:NSCompositingOperationSourceOver
               fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}

// a marked button, all of it: SL's regular push button (title Lucida 13), the help button, the bevel + and clock pull-down
static BOOL cto_draw(NSButtonCell *c, NSView *v) {
    NSString *k = cto_kind(c);
    if (!k) return NO;
    BOOL en = c.isEnabled, hi = en && c.isHighlighted, key = iw_active(v.window);
    CGFloat W = NSWidth(v.bounds);
    if ([k isEqualToString:@"help"]) { iw_art(hi ? @"connect-help-pressed" : key ? @"connect-help" : @"connect-help-inactive", cts_r(v, 0, 0, 0, 25, 25), 1); return YES; }
    if ([k isEqualToString:@"push"]) {
        iw_three(iw_push_art(c, [c.keyEquivalent isEqualToString:@"\r"], key), cts_r(v, 0, 0, 0, W, 32), 20, 20);   // \r: Connect, once there's an address
        iw_push_title(c.title, v.bounds, v.isFlipped, en);
        return YES;
    }
    cto_nine(!en ? @"connect-bevel-disabled" : hi ? @"connect-bevel-pressed" : @"connect-bevel-active", cts_r(v, 0, 0, 1, W, 26), v, 9, 9, 8, 11);
    if ([k isEqualToString:@"plus"]) iw_art(@"connect-plus", cts_r(v, 0, 7, 5, 16, 16), en ? 1 : 0.5);
    else {
        iw_art(@"connect-clock", cts_r(v, 0, 12, 5, 15, 15), 1);
        iw_art(hi ? @"connect-arrow-pressed" : @"connect-arrow", cts_r(v, 0, 30, 10, 7, 4), 1);
    }
    return YES;
}

@interface TPS_NSButtonCell_cto : NSButtonCell @end
@implementation TPS_NSButtonCell_cto
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return cto_kind(self) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return cto_kind(self) ? YES : ZKOrig(BOOL); }    // Connect's blue, help's purple follow the key window
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { if (!cto_draw(self, v)) ZKOrig(void, f, v); }
@end
@interface TPS_NSButton_cto : NSButton @end
@implementation TPS_NSButton_cto
- (BOOL)wantsUpdateLayer { return cto_kind(self.cell) ? NO : ZKOrig(BOOL); }      // drawRect: -> the cell, i.e. us
@end

static void cto_focus(NSCell *c, NSView *v, NSText *t) {   // focus in (out: endEditing:): the ring is ours to redraw
    if (!cto_kind(c)) return;
    v.needsDisplay = YES;
}
// the address field: Finder's combo box (its field editor, autocomplete and data stay) as SL's square field. The control sits
// 3 px out on every side for SL's focus ring; no arrow, no drop-down (the recents live in the clock)
@interface TPS_NSComboBoxCell_cto : NSComboBoxCell @end
@implementation TPS_NSComboBoxCell_cto
- (NSRect)boundsForTextCell:(NSRect)b {                                           // resting text and field editor alike: SL's, 4 in, baseline 17
    return cto_kind(self) ? NSOffsetRect(NSInsetRect(b, 5, 3), 0, self.controlView.isFlipped ? 1 : -1) : ZKOrig(NSRect, b);
}
- (BOOL)_needRedrawOnWindowChangedKeyState { return cto_kind(self) ? YES : ZKOrig(BOOL); }
- (void)popUp:(id)s {                                                             // no drop-down; keyboard Down does what SL's plain field did: caret to the end
    if (!cto_kind(self)) return ZKOrig(void, s);
    NSText *ed = ((NSControl *)self.controlView).currentEditor;
    if ([ed isKindOfClass:NSTextView.class]) [(NSTextView *)ed moveToEndOfDocument:nil];
}
- (BOOL)shouldEdit:(NSEvent *)e inRect:(NSRect)r ofView:(NSView *)v { return cto_kind(self) ? YES : ZKOrig(BOOL, e, r, v); }   // no arrow zone: every click edits
- (id)_accessibilityButtonUIElement { return cto_kind(self) ? nil : ZKOrig(id); }  // nor an arrow button for VoiceOver
- (id)accessibilityHitTest:(NSPoint)p { id h = ZKOrig(id, p); return h ?: (cto_kind(self) ? self : nil); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!cto_kind(self)) return ZKOrig(void, f, v);
    NSText *ed = ((NSControl *)v).currentEditor;
    if (ed && iw_active(v.window) && v.window.firstResponder == ed) cto_nine(@"connect-field-focus", f, v, 6, 6, 6, 5);
    else cto_nine(@"infofield", NSInsetRect(f, 3, 3), v, 2, 2, 3, 2);
    [self drawInteriorWithFrame:[self boundsForTextCell:f] inView:v];
}
- (void)editWithFrame:(NSRect)f inView:(NSView *)v editor:(NSText *)t delegate:(id)d event:(NSEvent *)e { ZKOrig(void, f, v, t, d, e); cto_focus(self, v, t); }
- (void)selectWithFrame:(NSRect)f inView:(NSView *)v editor:(NSText *)t delegate:(id)d start:(NSInteger)s length:(NSInteger)l { ZKOrig(void, f, v, t, d, s, l); cto_focus(self, v, t); }
- (void)endEditing:(NSText *)t { ZKOrig(void, t); if (cto_kind(self)) self.controlView.needsDisplay = YES; }
@end

@interface TPSConnectTableBorder : NSView @end
@implementation TPSConnectTableBorder                  // SL's frame round the favourites: 190, the top row 142
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    [iw_gray(190) setFill]; NSFrameRect(self.bounds);
    [iw_gray(142) setFill]; NSRectFill(NSMakeRect(0, 0, NSWidth(self.bounds), 1));
}
@end

// SL's clock pull-down: "Recent Servers", Finder's recents (its combo data source), then its own "Clear Recent Servers…"
@interface TPSConnectRecents : NSButton
@property (weak) id ctl;
@end
@implementation TPSConnectRecents
- (void)mouseDown:(NSEvent *)e { if (self.isEnabled) [self pop:self]; }
- (void)pop:(id)sender {
    id c = self.ctl;
    NSComboBox *cb = cts_ivar(c, "_urlComboBox");
    if (!cb) return;
    NSMenu *m = [[NSMenu alloc] initWithTitle:@""];
    m.autoenablesItems = NO;
    [m addItemWithTitle:@"Recent Servers" action:NULL keyEquivalent:@""].enabled = NO;      // SL's header; Sequoia has no string for it
    NSInteger n = ((NSInteger (*)(id, SEL, id))objc_msgSend)(c, sel_registerName("numberOfItemsInComboBox:"), cb);
    for (NSInteger i = 0; i < n; i++) {
        id s = ((id (*)(id, SEL, id, NSInteger))objc_msgSend)(c, sel_registerName("comboBox:objectValueForItemAtIndex:"), cb, i);
        if ([s isKindOfClass:NSString.class]) [m addItemWithTitle:s action:@selector(pick:) keyEquivalent:@""].target = self;
    }
    [m addItem:NSMenuItem.separatorItem];
    SEL clear = sel_registerName("clearRecentServerWithAreYouSure:");
    NSMenu *am = cts_ivar(c, "_actionMenu");
    NSInteger k = am ? [am indexOfItemWithTarget:c andAction:clear] : -1;
    NSString *t = k >= 0 ? [am itemAtIndex:k].title : nil;
    NSMenuItem *it = [m addItemWithTitle:t.length ? t : @"Clear Recent Servers…" action:clear keyEquivalent:@""];
    it.target = c;
    it.enabled = ((BOOL (*)(id, SEL))objc_msgSend)(c, sel_registerName("enableClearRecentServersMenuItem"));
    [self highlight:YES]; [self display];
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(4, self.isFlipped ? 24 : NSHeight(self.bounds) - 24) inView:self];
    [self highlight:NO];
}
- (void)pick:(NSMenuItem *)it {                         // what Sequoia's drop-down did: the address, then the combo's action
    id c = self.ctl;
    NSComboBox *cb = cts_ivar(c, "_urlComboBox");
    cb.stringValue = it.title;
    [cb.window makeFirstResponder:cb];
    ((void (*)(id, SEL, id))objc_msgSend)(c, sel_registerName("updateSelectedURL:"), cb);
}
@end

static NSButton *cto_by_action(NSView *root, const char *a) {
    for (NSView *v in root.subviews) if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).action == sel_registerName(a)) return (NSButton *)v;
    return nil;
}
static void cto_put(NSView *v, NSRect r, NSAutoresizingMaskOptions m) { cts_put(v, r); v.autoresizingMask = m; }

static void cto_style(id wc) {
    NSWindow *w = [wc window];
    NSView *root = w.contentView;
    NSComboBox *cb = cts_ivar(wc, "_urlComboBox");
    NSSegmentedControl *seg = cts_ivar(wc, "_addRemoveActionButton");
    NSTableView *tv = cts_ivar(wc, "_favoritesTableView");
    NSButton *connect = cts_ivar(wc, "_connectToButton"), *help = cto_by_action(root, "helpButtonPressed:"), *browse = cto_by_action(root, "browseServers:");
    NSView *spin = cts_ivar(wc, "_progressIndicator"), *sv = tv.enclosingScrollView;
    NSTextField *fav = nil;
    for (NSView *v in root.subviews) if ([v isKindOfClass:NSTextField.class] && !((NSTextField *)v).isEditable) fav = (NSTextField *)v;
    BOOL art = YES;
    for (NSString *n in @[@"connect-push-clear", @"connect-push-blue", @"connect-push-disabled", @"connect-push-bluepressed", @"connect-help",
                          @"connect-help-pressed", @"connect-help-inactive", @"connect-bevel-active", @"connect-bevel-pressed", @"connect-bevel-disabled", @"connect-plus",
                          @"connect-clock", @"connect-arrow", @"connect-arrow-pressed", @"connect-field-focus", @"infofield"]) art = art && [TPSCarousel pixelArt:n];
    if (!cto_ready || !root || root.isFlipped || ![cb isKindOfClass:NSComboBox.class] || ![seg isKindOfClass:NSSegmentedControl.class] || seg.segmentCount < 2 || !sv || !connect
        || !spin || !help || !browse || !fav || !art || objc_getAssociatedObject(wc, kCTOKey)) { tps_log("connectto: left stock"); return; }

    NSMutableArray *off = [root.constraints mutableCopy];                           // the nib's 21, and the table's height >= 72
    for (NSLayoutConstraint *c in sv.constraints) if (c.firstItem == sv && !c.secondItem) [off addObject:c];
    [NSLayoutConstraint deactivateConstraints:off];
    seg.hidden = YES;                                                               // SL has none (nor its Cmd-= / Cmd--)
    w.backgroundColor = iw_gray(237);                                               // SL's (the art carries it); no wallpaper tint
    if ([root respondsToSelector:@selector(setBackgroundColor:)]) [(id)root setBackgroundColor:iw_gray(237)];
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    w.contentMinSize = NSMakeSize(353, 195);                                        // SL's nib; Finder's came from the constraints just dropped
    if (NSWidth(root.bounds) < 353 || NSHeight(root.bounds) < 195) [w setContentSize:NSMakeSize(MAX(NSWidth(root.bounds), 353), MAX(NSHeight(root.bounds), 195))];

    NSString *ph = cb.placeholderString.length ? cb.placeholderString : @"Server Address";   // Finder's own string; SL's field shows none
    cb.placeholderString = nil;
    NSTextField *addr = [NSTextField labelWithString:[ph stringByAppendingString:@":"]];
    NSButton *plus = [NSButton buttonWithTitle:@"" target:wc action:sel_registerName("addBookmark")];   // no-arg actions: the sender is ignored
    NSButton *remove = [NSButton buttonWithTitle:[seg toolTipForSegment:1] ?: @"Remove" target:wc action:sel_registerName("removeSelectedBookmarks")];
    TPSConnectRecents *recents = [TPSConnectRecents buttonWithTitle:@"" target:nil action:@selector(pop:)];
    recents.target = recents; recents.ctl = wc;
    plus.toolTip = [seg toolTipForSegment:0]; plus.accessibilityLabel = plus.toolTip;
    recents.accessibilityLabel = @"Recent Servers";
    TPSConnectTableBorder *border = [TPSConnectTableBorder new];
    for (NSView *v in @[addr, plus, recents, remove]) [root addSubview:v];
    [cb.cell setAccessibilityTitleUIElement:addr];                                  // the placeholder was the field's only accessible name
    [root addSubview:border positioned:NSWindowBelow relativeTo:sv];

    addr.font = fav.font = iw_lucida(11, NO);
    objc_setAssociatedObject(fav, kCTSFontKey, iw_lucida(11, NO), OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // should Finder best-fit it again
    addr.textColor = fav.textColor = cb.textColor = NSColor.blackColor;           // SL's solid black, not Sequoia's 85% label ink
    cb.font = iw_lucida(13, NO); cb.focusRingType = NSFocusRingTypeNone;
    ((NSScrollView *)sv).borderType = NSNoBorder; ((NSScrollView *)sv).autohidesScrollers = YES;
    if (tv.style != NSTableViewStylePlain) tv.style = NSTableViewStylePlain;
    tv.columnAutoresizingStyle = NSTableViewLastColumnOnlyAutoresizingStyle;       // SL's one column spans the table at any size (the nib's 331 doesn't)

    CGFloat W = NSWidth(root.bounds), H = NSHeight(root.bounds);                   // SL's frames, top-left; springs as SL's nib
    NSAutoresizingMaskOptions tl = NSViewMaxXMargin | NSViewMinYMargin, tr = NSViewMinXMargin | NSViewMinYMargin;
    NSAutoresizingMaskOptions bl = NSViewMaxXMargin | NSViewMaxYMargin, br = NSViewMinXMargin | NSViewMaxYMargin;
    cto_put(addr, cts_r(root, 0, 17, 7, MAX(88, ceil(addr.fittingSize.width)), 14), tl);
    cto_put(spin, cts_r(root, 0, W - 48, 6, 16, 16), tr);
    cto_put(cb, cts_r(root, 0, 17, 26, W - 119, 28), NSViewWidthSizable | NSViewMinYMargin);   // SL's field (20,29) W-125 x 22, 3 px out for the ring
    cto_put(plus, cts_r(root, 0, W - 99, 27, 30, 27), tr);
    cto_put(recents, cts_r(root, 0, W - 63, 27, 45, 27), tr);
    cto_put(fav, cts_r(root, 0, 17, 61, MAX(92, ceil(fav.fittingSize.width)), 14), tl);
    cto_put(border, cts_r(root, 0, 20, 83, W - 40, H - 135), NSViewWidthSizable | NSViewHeightSizable);
    cto_put(sv, cts_r(root, 0, 21, 84, W - 42, H - 137), NSViewWidthSizable | NSViewHeightSizable);
    cto_put(help, cts_r(root, 0, 17, H - 41, 25, 25), bl);
    cto_put(remove, cts_r(root, 0, 45, H - 44, 102, 32), bl);
    cto_put(browse, cts_r(root, 0, W - 206, H - 44, 96, 32), br);
    cto_put(connect, cts_r(root, 0, W - 110, H - 44, 96, 32), br);
    [tv sizeLastColumnToFit];

    objc_setAssociatedObject(cb.cell, kCTOKey, @"field", OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSDictionary<NSString *, NSArray *> *kinds = @{@"push": @[remove, browse, connect], @"help": @[help], @"plus": @[plus], @"recents": @[recents]};
    for (NSString *k in kinds) for (NSButton *b in kinds[k]) {
        objc_setAssociatedObject(b.cell, kCTOKey, k, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        b.needsLayout = YES;                                                        // the next layout drops AppKit's bezel/title subviews
        b.needsDisplay = YES;
    }
    cb.needsDisplay = YES;

    cb.nextKeyView = plus; plus.nextKeyView = recents; recents.nextKeyView = tv; tv.nextKeyView = help; help.nextKeyView = remove; remove.nextKeyView = browse;
    objc_setAssociatedObject(wc, kCTOKey, @[plus, remove], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL))objc_msgSend)(wc, sel_registerName("updatePlusMinusButtons"));   // it ran inside windowDidLoad, before + and Remove were here
    growbox_refresh(w);
}

@interface TPS_TConnectToWindowController : NSWindowController @end
@implementation TPS_TConnectToWindowController
- (void)windowDidLoad { ZKOrig(void); cto_style(self); }                           // after Finder's observers and its saved frame (FXConnectToBounds)
- (void)updatePlusMinusButtons {                                                    // text edits, favourite selection, the saved address
    ZKOrig(void);
    NSArray<NSButton *> *b = objc_getAssociatedObject(self, kCTOKey);
    NSSegmentedControl *seg = cts_ivar(self, "_addRemoveActionButton");
    if (b.count == 2) { b[0].enabled = [seg isEnabledForSegment:0]; b[1].enabled = [seg isEnabledForSegment:1]; }
}
@end

void connectto_install(void) {
    BOOL b = ZKSwizzle(TPS_NSButtonCell_cto, NSButtonCell), n = ZKSwizzle(TPS_NSButton_cto, NSButton), c = ZKSwizzle(TPS_NSComboBoxCell_cto, NSComboBoxCell);
    cto_ready = b && n && c && objc_getClass("TConnectToWindowController") && ZKSwizzle(TPS_TConnectToWindowController, TConnectToWindowController);
    tps_log(cto_ready ? "install: connectto OK" : "install: connectto FAILED");
}

#pragma mark - savepanel

static const NSSize sp_size = {537, 400};
static char kSPPanelKey, kSPFinderKey, kSPSavedKey, kSPTouchedKey, kSPOursKey, kSPDumpKey, kSPExpKey, kSPConsKey, kSPSizedKey;

static NSView *sp_content(NSView *v) {
    static Class c;
    if (!c) c = objc_getClass("NSOpenAndSavePanelContentView");
    for (; c && v; v = v.superview) if ([v isKindOfClass:c]) return v;
    return nil;
}
static id sp_find_panel(NSView *cv, const char **how) {
    static Class remote, service;
    if (!remote) { remote = objc_getClass("NSRemoteSavePanel"); service = objc_getClass("NSOpenAndSavePanelService"); }
    id p = [(TPSWeakBox *)objc_getAssociatedObject(cv, &kSPPanelKey) obj];
    if (p) { *how = "tag"; return p; }
    Class local = getenv("TPS_SAVEPANEL_HARNESS") ? objc_getClass("NSLocalSavePanel") : nil;
    NSResponder *r = cv.nextResponder;
    for (int i = 0; r && i < 12; r = r.nextResponder, i++) {
        if ((remote && [r isKindOfClass:remote]) || (local && [r isKindOfClass:local])) { *how = "responder"; return r; }
        if (service && [r isKindOfClass:service] && [r respondsToSelector:@selector(panel)]) { *how = "service"; return ((id (*)(id, SEL))objc_msgSend)(r, @selector(panel)); }
    }
    *how = "none";
    return nil;
}
static int sp_pid(id p) {
    Class remote = objc_getClass("NSRemoteSavePanel");
    Ivar iv = remote ? class_getInstanceVariable(remote, "_remotePID") : NULL;
    if (!iv || strcmp(ivar_getTypeEncoding(iv) ?: "", "i") || ![p isKindOfClass:remote]) return -1;
    return *(int *)((char *)(__bridge void *)p + ivar_getOffset(iv));
}
static BOOL sp_finder_client(id p) {
    if (getenv("TPS_SAVEPANEL_HARNESS") && iw_is(p, "NSLocalSavePanel")) return YES;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    int pid = sp_pid(p);
    return pid > 0 && proc_pidpath(pid, path, sizeof path) > 0 && !strcmp(path, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder");
}
// p is Finder's save panel; the verdict is cached once the client pid is known
static BOOL sp_fin(id p, const char *how) {
    if (!p || iw_is(p, "NSRemoteOpenPanel") || iw_is(p, "NSLocalOpenPanel") || ![p respondsToSelector:@selector(isExpanded)]) return NO;
    NSNumber *ok = objc_getAssociatedObject(p, &kSPFinderKey);
    if (ok) return ok.boolValue;
    if (sp_pid(p) <= 0 && !(getenv("TPS_SAVEPANEL_HARNESS") && iw_is(p, "NSLocalSavePanel"))) return NO;
    ok = @(sp_finder_client(p));
    objc_setAssociatedObject(p, &kSPFinderKey, ok, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (ok.boolValue) tps_logf([NSString stringWithFormat:@"savepanel: Finder's panel %@ via %s", [p class], how]);
    return ok.boolValue;
}
// Finder's save panel owning v, else nil
static id sp_panel(NSView *v) {
    NSView *cv = sp_content(v);
    const char *how;
    id p = cv ? sp_find_panel(cv, &how) : nil;
    return sp_fin(p, how) ? p : nil;
}
// v sits in Finder's save panel, either state (the browser's gate; its views live in the panel window)
static BOOL sp_fwin(NSView *v) {
    NSWindow *w = v.window;
    if (!w) return NO;
    return [w respondsToSelector:@selector(isExpanded)] ? sp_fin(w, "window") : sp_panel(v) != nil;
}
static int sp_kind(NSView *v) {                       // 1 Cancel/Save, 2 the Where pop-up, 3 the name field
    NSString *i = v.identifier;
    int k = [i isEqualToString:@"CancelButton"] || [i isEqualToString:@"OKButton"] || [i isEqualToString:@"NewFolderButton"] ? 1 : [i isEqualToString:@"WherePopUp"] ? 2 : [i isEqualToString:@"saveAsNameTextField"] ? 3 : 0;
    return k && sp_panel(v) ? k : 0;
}
static BOOL sp_key(NSView *v) { return v.window.isKeyWindow; }
// SL -_fetchExpandedFrameSize: NSNavPanelExpandedSizeForSaveMode (the client's domain: the service impersonates it), per side >= the min
// (itself <= 3/4 screen); nothing stored = the min. Stock writes it back on resize. Ours: garbage = nothing, never past the screen.
static NSSize sp_exp_size(NSWindow *p) {
    static Class d;
    static SEL rd;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class c = objc_getClass("NSOSPDefaults");
        Method m = c ? class_getClassMethod(c, rd = sel_registerName("_readExpandedSizeValueForIdentifier:inSaveMode:")) : NULL;
        if (m && !strcmp(method_getTypeEncoding(m), "@28@0:8@16B24")) d = c;
    });
    id s = d ? ((id (*)(id, SEL, id, BOOL))objc_msgSend)(d, rd, p.identifier, YES) : [NSUserDefaults.standardUserDefaults stringForKey:@"NSNavPanelExpandedSizeForSaveMode"];
    NSSize z = [s isKindOfClass:NSString.class] && [s length] ? NSSizeFromString(s) : NSZeroSize;
    if (!isfinite(z.width) || !isfinite(z.height)) z = NSZeroSize;
    NSSize v = (p.screen ?: NSScreen.mainScreen).visibleFrame.size;
    NSSize lo = {MIN(sp_size.width, floor(v.width * 0.75)), MIN(sp_size.height, floor(v.height * 0.75))};
    return NSMakeSize(MAX(lo.width, MIN(z.width, v.width)), MAX(lo.height, MIN(z.height, v.height)));
}
static void sp_cols(NSString *name, CGFloat sx, CGFloat sw, NSRect dst) {   // art columns sx..sx+sw over dst
    NSImage *img = [TPSCarousel pixelArt:name];
    [img drawInRect:dst fromRect:NSMakeRect(sx, 0, sw, img.size.height) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES
              hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
static BOOL sp_search(NSView *v) { return [v.superview.identifier isEqualToString:@"TopBar"] && sp_panel(v); }   // the nav row's search field (searchfield section's hooks)

// SL's nav-row segmented controls (NSNavView: regular CoreUI segment 34x24 sliced 14|6|14, 25-pt segments, SArt templates #515151):
// art (26n+5)x24 centred on the control; states and dividers over rows 0..20 only (21..23 are every piece's shared shadow)
static char kSPVSKey;
@interface TPSSPViewSwitcher : NSSegmentedControl   // NSNavView _fileListModeControl, driving FinderKit's container
@property (weak) id container;
@property (strong, nonatomic) id model;           // FIViewOptionsPopUpController (encodings checked by sp_navrow); held, so the observer always comes off
@end
@implementation TPSSPViewSwitcher
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsMake(0, 2, 0, 2); }
- (void)tps_pick:(id)s {
    SEL a[3] = {sel_registerName("cmdViewAsIcons:"), sel_registerName("cmdViewAsList:"), sel_registerName("cmdViewAsColumns:")};
    NSInteger i = self.selectedSegment;
    if (i >= 0 && i < 3 && self.container) [NSApp sendAction:a[i] to:self.container from:self];
}
- (void)tps_sync {
    int vs = self.model ? ((int (*)(id, SEL))objc_msgSend)(self.model, sel_registerName("viewStyle")) : 0;
    NSInteger want = vs == 0x69636E76 ? 0 : vs == 0x4E6C7376 ? 1 : vs == 0x636C6D76 ? 2 : -1;   // 'icnv' 'Nlsv' 'clmv'
    if (self.selectedSegment != want) self.selectedSegment = want;
}
- (void)setModel:(id)m {                              // ⌘1-3 and the like change it with no panel layout pass
    if (m == _model) return;
    [_model removeObserver:self forKeyPath:@"viewStyle" context:&kSPVSKey];
    _model = m;
    [m addObserver:self forKeyPath:@"viewStyle" options:0 context:&kSPVSKey];
}
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)ctx {
    if (ctx != &kSPVSKey) return [super observeValueForKeyPath:k ofObject:o change:c context:ctx];
    __weak TPSSPViewSwitcher *ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [ws tps_sync]; });
}
- (void)dealloc { [_model removeObserver:self forKeyPath:@"viewStyle" context:&kSPVSKey]; }
@end
static BOOL sp_seg_ours(NSView *ctl) {
    static Class fk;
    if (!fk) fk = objc_getClass("FI_TSegmentedControl");
    BOOL k = [ctl isKindOfClass:TPSSPViewSwitcher.class] || (fk && [ctl isKindOfClass:fk] && [ctl.superview.superview.identifier isEqualToString:@"TopBar"]);
    return k && sp_panel(ctl);
}
static int sp_seg_rank(NSString *s) { return !s ? 0 : [s hasSuffix:@"pressed"] ? 3 : [s isEqualToString:@"-blue"] ? 2 : 1; }
static void sp_seg_draw(NSSegmentedControl *ctl, NSView *in) {
    NSArray<NSView *> *it = tl_segments(ctl);
    NSInteger n = it.count;
    if (n < 2 || n > 3) return;
    CGFloat W = 26 * n + 5;
    BOOL fl = ctl.isFlipped;
    NSRect a = NSMakeRect(floor((NSWidth(ctl.bounds) - W) / 2), floor((NSHeight(ctl.bounds) - 24) / 2), W, 24);
    NSRect (^R)(CGFloat, CGFloat, CGFloat, CGFloat) = ^NSRect(CGFloat x, CGFloat y, CGFloat w, CGFloat h) {   // art-local, top-down
        return [ctl convertRect:NSMakeRect(NSMinX(a) + x, fl ? NSMinY(a) + y : NSMaxY(a) - y - h, w, h) toView:in];
    };
    NSString *st[3] = {nil, nil, nil};
    for (NSInteger k = 0; k < n; k++) {
        BOOL hi = tl_bool(it[k], @"highlighted"), sel = [ctl isSelectedForSegment:k];
        st[k] = hi ? (sel ? @"-blue-pressed" : @"-pressed") : sel ? (sp_key(ctl) ? @"-blue" : @"-on") : nil;
    }
    iw_three(@"savepanel-seg", R(0, 0, W, 24), 14, 14);
    for (NSInteger k = 0; k < n; k++) if (st[k]) {
        CGFloat x0 = k ? 2 + 26 * k : 0, x1 = k < n - 1 ? 2 + 26 * (k + 1) : W;
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(R(x0, 0, x1 - x0, 21));
        iw_three([@"savepanel-seg" stringByAppendingString:st[k]], R(0, 0, W, 24), 14, 14);
        [NSGraphicsContext restoreGraphicsState];
    }
    for (NSInteger k = 1; k < n; k++) {
        NSString *s = sp_seg_rank(st[k]) >= sp_seg_rank(st[k - 1]) ? st[k] : st[k - 1];
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(R(2 + 26 * k, 0, 1, 21));
        sp_cols([@"savepanel-seg-sep" stringByAppendingString:s ?: @""], [s isEqualToString:@"-pressed"] ? 12 : 11, 1, R(2 + 26 * k, 0, 1, 24));   // clear-pressed slices 12|1|11
        [NSGraphicsContext restoreGraphicsState];
    }
    NSArray<NSString *> *names = n == 2 ? @[@"back", @"forward"] : @[@"icon", @"list", @"column"];
    for (NSInteger k = 0; k < n; k++) {
        NSImage *g = tl_glyph_image(names[k]);
        if (!g) continue;
        NSImage *t = tl_tinted(g, ^(NSRect q) { [iw_gray(81) set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); });
        BOOL en = ctl.isEnabled && [ctl isEnabledForSegment:k];
        [t drawInRect:R(3 + 26 * k + (n == 2 ? 8 : 7), n == 2 ? 7 : 6, g.size.width, g.size.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
             fraction:en ? 1 : 0.6 respectFlipped:YES hints:nil];
    }
}
@interface TPS_NSSegmentItemBezelView_sp : NSView @end
@implementation TPS_NSSegmentItemBezelView_sp
- (BOOL)wantsUpdateLayer { return sp_seg_ours(self.superview.superview) ? NO : ZKOrig(BOOL); }
- (void)_windowChangedKeyState { ZKOrig(void); if (sp_seg_ours(self.superview.superview)) self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    NSView *item = self.superview, *ctl = item.superview;
    if (![ctl isKindOfClass:NSSegmentedControl.class] || !sp_seg_ours(ctl)) return ZKOrig(void, r);
    for (NSView *v in item.subviews) if (iw_is(v, "NSSegmentItemImageView") && v.alphaValue > 0) v.alphaValue = 0;
    for (CALayer *l in self.layer.sublayers) if (l.class == CALayer.class && !l.hidden) l.hidden = YES;   // the widget's slices, left on top by an updateLayer pass before the gate opened (expanding from collapsed)
    NSArray<NSView *> *it = tl_segments(ctl);
    NSRect clip = self.bounds;                        // clipsToBounds is NO: each bezel paints its own part only, or the shadow rows double
    if (item == it.firstObject) { clip.origin.x -= 2; clip.size.width += 2; }
    if (item == it.lastObject) clip.size.width += 2;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(clip);
    sp_seg_draw((NSSegmentedControl *)ctl, self);
    [NSGraphicsContext restoreGraphicsState];
}
@end
@interface TPS_NSSegmentItemView_sp : NSView @end    // a divider lies in the neighbour's bezel: every state change redraws them all
static void sp_seg_dirty(NSView *item) {
    if (!sp_seg_ours(item.superview)) return;
    for (NSView *i in item.superview.subviews) for (NSView *b in i.subviews) if (iw_is(b, "NSSegmentItemBezelView")) b.needsDisplay = YES;
}
@implementation TPS_NSSegmentItemView_sp
- (void)setSelected:(BOOL)s { ZKOrig(void, s); sp_seg_dirty(self); }
- (void)setHighlighted:(BOOL)h { ZKOrig(void, h); sp_seg_dirty(self); }
- (void)setEnabled:(BOOL)e { ZKOrig(void, e); sp_seg_dirty(self); }
@end

// KVC set, the first value kept for sp_undo (the expanded panel reuses these views)
static void sp_kv(NSView *cv, id o, NSString *k, id val) {
    if (!o) return;
    NSMutableDictionary *d = objc_getAssociatedObject(o, &kSPSavedKey);
    if (!d) { d = [NSMutableDictionary dictionary]; objc_setAssociatedObject(o, &kSPSavedKey, d, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    NSHashTable *t = objc_getAssociatedObject(cv, &kSPTouchedKey);
    if (!t) { t = [NSHashTable weakObjectsHashTable]; objc_setAssociatedObject(cv, &kSPTouchedKey, t, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    [t addObject:o];
    id cur = [o valueForKey:k];
    if (!d[k]) d[k] = cur ?: NSNull.null;
    if (![cur isEqual:val]) [o setValue:val forKey:k];
}
static void sp_undo(NSView *cv) {
    for (id o in [objc_getAssociatedObject(cv, &kSPTouchedKey) allObjects]) {
        NSDictionary *d = objc_getAssociatedObject(o, &kSPSavedKey);
        for (NSString *k in d) { id v = d[k] == NSNull.null ? nil : d[k]; if (v && ![[o valueForKey:k] isEqual:v]) [o setValue:v forKey:k]; }
        objc_setAssociatedObject(o, &kSPSavedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(cv, &kSPTouchedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// expanded and settled: constraints set mid-animation leave the next collapse 507 wide
static BOOL sp_on(id p, BOOL *exp) {
    SEL an = sel_registerName("_animatingExpandCollapse");
    *exp = ((BOOL (*)(id, SEL))objc_msgSend)(p, @selector(isExpanded));
    return *exp && !([p respondsToSelector:an] && ((BOOL (*)(id, SEL))objc_msgSend)(p, an));
}
static void sp_unkv(id o, NSString *k) {              // back to the first value, record kept
    id v = [objc_getAssociatedObject(o, &kSPSavedKey) objectForKey:k];
    if (v && v != NSNull.null && ![[o valueForKey:k] isEqual:v]) [o setValue:v forKey:k];
}
static void sp_ekv(NSView *cv, id o, NSString *k, id val) {   // expanded-only sp_kv; the set holds o strongly (a deactivated constraint is freed by its view)
    if (!o) return;
    NSMutableOrderedSet *s = objc_getAssociatedObject(cv, &kSPExpKey);
    if (!s) { s = [NSMutableOrderedSet orderedSet]; objc_setAssociatedObject(cv, &kSPExpKey, s, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    [s addObject:@[o, k]];
    sp_kv(cv, o, k, val);
}
static void sp_exp_off(NSView *cv) {                  // ours deactivate before FinderKit's come back: never both at once
    NSOrderedSet *s = objc_getAssociatedObject(cv, &kSPExpKey);
    for (int pass = 0; pass < 2; pass++)
        for (NSArray *e in s) {
            BOOL ours = [e[1] isEqualToString:@"active"] && [[objc_getAssociatedObject(e[0], &kSPSavedKey) objectForKey:@"active"] isEqual:@NO];
            if (ours == !pass) sp_unkv(e[0], e[1]);
        }
}
static NSLayoutConstraint *sp_find(NSView *in, id a, NSLayoutAttribute aa, id b, NSLayoutAttribute ba) {   // FinderKit's own, exact class
    for (NSLayoutConstraint *c in in.constraints)
        if (c.class == NSLayoutConstraint.class && c.active && c.firstItem == a && c.firstAttribute == aa && c.secondItem == b && (!b || c.secondAttribute == ba)) return c;
    return nil;
}
static NSMutableDictionary *sp_cons(NSView *cv) {
    NSMutableDictionary *d = objc_getAssociatedObject(cv, &kSPConsKey);
    if (!d) { d = [NSMutableDictionary dictionary]; objc_setAssociatedObject(cv, &kSPConsKey, d, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    return d;
}
static NSLayoutConstraint *sp_con(NSView *cv, NSString *name, id a, id b, NSLayoutConstraint *(^get)(void)) {   // found once, kept while its items stand
    if (!a) return nil;
    NSMutableDictionary *d = sp_cons(cv);
    NSLayoutConstraint *c = d[name];
    if (c && c.firstItem == a && c.secondItem == b) return c;
    if (c) objc_setAssociatedObject(c, &kSPSavedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // FinderKit rebuilt the views: never revert the stale one
    return d[name] = get();
}

// SL's primary group box round the accessory slot. Nothing of ours may lie over the slot: the panel's content view is an
// NSOcclusionDetectionViewLayer, and an occluded accessory gets no clicks (Add To Sidebar could not be unchecked). So the
// fill under FinderKit's bottom stack draws the box, and TPSSPBox only covers the 6-pt strip above the slot.
static void sp_box_draw(NSView *in, NSView *acc, BOOL fill, BOOL tall) {   // follows the slot (mid-animation it starts at the sidebar)
    if (!acc || acc.hidden || acc.window != in.window) return;
    NSRect a = [acc convertRect:acc.bounds toView:nil];
    NSRect art = NSMakeRect(NSMinX(a) + 7, NSMinY(a) - (tall ? 12 : 4), NSWidth(a) - 14, NSHeight(a) + (tall ? 18 : 10));   // visible edge 10 in (3-pt art margin; VM); 6 over the slot, 6 (expanded 14: SL's 50-pt box) under it less the 2-pt foot
    NSRect clip = in.bounds;                                  // the fill stops at the slot's top, where the strip takes over: the art is translucent, so no row twice
    if (fill) clip = NSIntersectionRect(clip, [in convertRect:NSMakeRect(NSMinX(art), NSMinY(art), NSWidth(art), NSMaxY(a) - NSMinY(art)) fromView:nil]);
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(clip);
    cto_nine(@"savepanel-groupbox", [in convertRect:art fromView:nil], in, 8, 8, 7, 7);
    [NSGraphicsContext restoreGraphicsState];
}
@interface TPSSPFill : NSView @property (weak) NSView *boxAcc; @property int nav; @end   // SL's sheet grey under the overlays (their material blurs FinderKit's browser); nav 1 top / 2 bottom overlay, expanded
@implementation TPSSPFill
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (BOOL)isOpaque { return YES; }
- (void)drawRect:(NSRect)r {
    NSRect b = self.bounds;
    [iw_gray(237) setFill]; NSRectFill(NSIntersectionRect(r, b));   // dirty rects run past the bounds (clipsToBounds NO)
    if (self.nav == 1) { [iw_gray(138) setFill]; NSRectFill(NSMakeRect(0, 43, NSWidth(b), 1)); }   // save pane / nav separator, from the bottom as the TopBar (any overlay height); nav box lines below
    if (self.nav) { [iw_gray(169) setFill]; NSRectFill(NSMakeRect(0, self.nav == 1 ? 0 : NSHeight(b) - 1, NSWidth(b), 1)); }
    sp_box_draw(self, self.boxAcc, YES, self.nav != 0);
    if (self.nav == 2) iw_art(@"savepanel-grip", NSMakeRect(NSMaxX(b) - 15, NSMinY(b), 15, 15), 1);   // SL's grow box, expanded only (DrawGrowBox, opaque NO)
}
@end
@interface TPSSPBox : NSView @property (weak) NSView *boxAcc; @end
@implementation TPSSPBox
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r { sp_box_draw(self, self.boxAcc, NO, NO); }
@end
@interface NSView (TPSPrivate) - (void)_windowChangedKeyState; @end
// SL's regular checkbox (18x18 CoreUI, Lucida 13 title 20 in, baseline 14 under the art's top): Hide extension here, the savesheet's Add To Sidebar
static void sp_checkbox_draw(BOOL on, BOOL en, BOOL hi, BOOL key, NSString *title, NSRect f, NSView *v) {
    NSString *a = !en ? (on ? @"checkbox-regular-on-disabled" : @"checkbox-regular-off-disabled")
                : hi ? (on ? @"checkbox-regular-on-pressed" : @"checkbox-regular-off-pressed")
                : on ? (key ? @"checkbox-regular-on" : @"checkbox-regular-on-inactive") : @"checkbox-regular-off";
    NSRect art = NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - 18) / 2), 18, 18);
    iw_art(a, art, 1);
    NSDictionary *at = @{NSFontAttributeName: iw_lucida(13, NO), NSForegroundColorAttributeName: en ? NSColor.blackColor : iw_gray(128)};
    [title drawWithRect:NSMakeRect(NSMinX(art) + 20, v.isFlipped ? NSMinY(art) + 14 : NSMaxY(art) - 14, NSMaxX(f) - NSMinX(art) - 20, 0) options:0 attributes:at context:nil];
}
// SL's Hide extension (NSSavePanel _hideExtensionButton, left of New Folder): AppKit 15 dropped the box but kept the property it drove
@interface TPSSPHideExtension : NSButton @property (weak) id panel; @end
@implementation TPSSPHideExtension
- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 115, 18)])) {
        self.bordered = NO; self.title = @""; [self setButtonType:NSButtonTypePushOnPushOff];   // no AppKit checkbox subviews: drawn below
        self.target = self; self.action = @selector(tps_click:);
        self.accessibilityRole = NSAccessibilityCheckBoxRole; self.accessibilityLabel = @"Hide extension";
        self.translatesAutoresizingMaskIntoConstraints = NO;
    }
    return self;
}
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsMake(0, 5, -2, 0); }   // the stack's leading 22, the art at 17; New Folder's 20 tall (or the stack hugs 18), the art 1 above its centre (VM)
- (BOOL)wantsUpdateLayer { return NO; }
- (void)_windowChangedKeyState { [super _windowChangedKeyState]; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r { sp_checkbox_draw(self.state == NSControlStateValueOn, self.isEnabled, self.cell.isHighlighted, sp_key(self), @"Hide extension", self.bounds, self); }
- (void)tps_click:(id)s { [self.panel setExtensionHidden:self.state == NSControlStateValueOn]; [self tps_sync]; }   // SL's -hideExtensionButtonClick: (the panel redoes the name field)
- (void)tps_sync {
    NSControlStateValue st = [self.panel isExtensionHidden] ? NSControlStateValueOn : NSControlStateValueOff;
    if (self.state != st) self.state = st;
}
@end
// SL's search count (NSNavView _searchResultsCountField): Lucida 13, ink 10 before the field, the browser's own itemCount
static char kSPNKey;
@interface TPSSPCount : NSTextField @property (strong, nonatomic) id model; @end
@implementation TPSSPCount
- (void)tps_sync {
    unsigned long n = self.model ? ((unsigned long (*)(id, SEL))objc_msgSend)(self.model, sel_registerName("itemCount")) : 0;
    NSString *t = [NSString stringWithFormat:n == 1 ? @"%lu item" : @"%lu items", n];
    if (![self.stringValue isEqualToString:t]) self.stringValue = t;
}
- (void)setModel:(id)m {
    if (m == _model) return;
    [_model removeObserver:self forKeyPath:@"itemCount" context:&kSPNKey];
    _model = m;
    [m addObserver:self forKeyPath:@"itemCount" options:0 context:&kSPNKey];
    [self tps_sync];
}
- (void)observeValueForKeyPath:(NSString *)k ofObject:(id)o change:(NSDictionary *)c context:(void *)ctx {
    if (ctx != &kSPNKey) return [super observeValueForKeyPath:k ofObject:o change:c context:ctx];
    __weak TPSSPCount *ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [ws tps_sync]; });
}
- (void)dealloc { [_model removeObserver:self forKeyPath:@"itemCount" context:&kSPNKey]; }
@end
@interface TPSSPDisclosure : NSButton @property (weak) NSButton *orig; @property BOOL up; @end   // SL's disclosure on the Save As row (FinderKit's sits on the Where row)
@implementation TPSSPDisclosure
- (instancetype)init {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, 29, 26)])) {
        self.bordered = NO; self.title = @""; [self setButtonType:NSButtonTypeMomentaryChange];
        self.target = self; self.action = @selector(tps_click:);
        self.translatesAutoresizingMaskIntoConstraints = NO;
    }
    return self;
}
- (BOOL)wantsUpdateLayer { return NO; }
- (void)_windowChangedKeyState { [super _windowChangedKeyState]; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    NSString *a = !self.isEnabled ? @"-disabled" : self.cell.isHighlighted ? @"-pressed" : sp_key(self) ? @"" : @"-inactive";
    a = [NSString stringWithFormat:@"savepanel-disclosure%@%@", self.up ? @"-up" : @"", a];
    iw_art(a, NSMakeRect(NSMinX(self.bounds) + 1, self.isFlipped ? NSMinY(self.bounds) : NSMaxY(self.bounds) - 26, 27, 26), 1);
}
- (void)tps_click:(id)s { NSButton *o = self.orig; if (o.action) [NSApp sendAction:o.action to:o.target from:o]; }
@end

static char kSPSliceCVKey;
static void sp_search_changed(NSView *slice) {       // the scope row came or went: the nav row's search layout (sp_exp, sp_count) is redone
    if (!sp_fwin(slice)) return;
    NSView *cv = sp_content(slice);
    if (cv) { TPSWeakBox *b = [TPSWeakBox new]; b.obj = cv; objc_setAssociatedObject(slice, &kSPSliceCVKey, b, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    else cv = [(TPSWeakBox *)objc_getAssociatedObject(slice, &kSPSliceCVKey) obj];   // leaving, its controller's view is already out of the panel
    __weak NSView *wcv = cv;
    if (cv) dispatch_async(dispatch_get_main_queue(), ^{ wcv.needsLayout = YES; });   // it goes mid-pass: a mark set now is cleared with that pass
}
static BOOL sp_searching(NSDictionary<NSString *, NSView *> *cls) { NSView *s = cls[@"FI_TSearchScopeSlice"]; return s.window && !s.isHiddenOrHasHiddenAncestor; }

// SL's expanded sheet on FinderKit's one FIFinderView: 537x400, full-width overlays (125 / 102), sidebar 159, SL nav row
// and button bar (NSSavePanel _layoutViewsVerticallyAndResize, NSNavView _positionAndResizeSearchParts, VM). Off: first values back.
static void sp_exp(NSView *cv, id p, NSDictionary<NSString *, NSView *> *ids, NSDictionary<NSString *, NSView *> *cls, BOOL exp, BOOL on) {
    NSMutableDictionary *cd = sp_cons(cv);
    if (!on) {
        sp_exp_off(cv);
        if (!exp) {
            objc_setAssociatedObject(p, &kSPSizedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            for (NSString *k in @[@"ov00", @"ov01", @"ov10", @"ov11"]) objc_setAssociatedObject(cd[k], &kSPSavedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // FinderKit drops its pairs collapsed: nothing to undo
        }
        return;
    }
    NSView *guts = ids[@"FIFinderViewGuts"], *bc = cls[@"bc"], *top = ids[@"Top Browser Overlay Visual Effect View"], *bot = ids[@"Bottom Browser Overlay Visual Effect View"];
    NSView *mc = ids[@"_messageContainer"], *msg = ids[@"_messageTextField"], *fn = ids[@"fileNameContainer"], *field = ids[@"saveAsNameTextField"];
    NSView *tb = ids[@"TopBar"], *wb = ids[@"Where Buttons"], *pop = ids[@"WherePopUp"], *bar = ids[@"OSPButtonBar"], *nf = ids[@"NewFolderButton"];
    NSView *lst = cls[@"FI_TSegmentedControl"].superview, *srch = cls[@"FI_TSuggestionsSearchField"], *left = nf.superview, *right = ids[@"CancelButton"].superview;
    NSScrollView *sbs = (NSScrollView *)cls[@"FI_TSidebarScrollView"];
    NSLayoutAttribute L = NSLayoutAttributeLeading, T = NSLayoutAttributeTrailing, TP = NSLayoutAttributeTop, B = NSLayoutAttributeBottom,
                      W = NSLayoutAttributeWidth, H = NSLayoutAttributeHeight, CX = NSLayoutAttributeCenterX, CY = NSLayoutAttributeCenterY;
    #define SP_FK(name, in, a, aa, b, ba) sp_con(cv, name, a, b, ^{ return sp_find(in, a, aa, b, ba); })
    // FinderKit's overlay pairs (a fresh set each expansion, none collapsed): found every pass, off by sp_kv only (never back on
    // at collapse); then ours on, pair by pair
    NSView *ovs[] = {top, bot};
    NSLayoutAttribute hz[] = {L, T};
    for (int i = 0; i < 2 && guts && bc; i++) for (int j = 0; j < 2; j++) {
        NSView *ov = ovs[i];
        NSLayoutAttribute at = hz[j];
        NSString *k = [NSString stringWithFormat:@"ov%d%d", i, j];
        NSLayoutConstraint *fk = sp_find(guts, ov, at, bc, at);
        if (fk) { cd[k] = fk; sp_kv(cv, fk, @"active", @NO); }
        if (!cd[k]) continue;
        sp_ekv(cv, sp_con(cv, [@"+" stringByAppendingString:k], ov, guts, ^{ return j ? [ov.trailingAnchor constraintEqualToAnchor:guts.trailingAnchor] : [ov.leadingAnchor constraintEqualToAnchor:guts.leadingAnchor]; }), @"active", @YES);
    }
    NSLayoutConstraint *wcx = tb ? SP_FK(@"wcx", tb, wb, CX, tb, CX) : nil;
    if (wcx) {
        sp_ekv(cv, wcx, @"active", @NO);
        sp_ekv(cv, sp_con(cv, @"+wl", wb, tb, ^{ return [wb.leadingAnchor constraintEqualToAnchor:tb.leadingAnchor constant:162]; }), @"active", @YES);   // pop-up frame x 159 (alignment +3)
    }
    if (top && field) {                                   // the Where row's ties to the name field: the field's @750 centring would shrink the panel to 531
        sp_ekv(cv, SP_FK(@"xpop", top, pop, L, field, L), @"active", @NO);
        sp_ekv(cv, SP_FK(@"xwb", top, wb, T, field, T), @"active", @NO);
    }
    if (nf) sp_ekv(cv, sp_con(cv, @"+nw", nf, nil, ^{ NSLayoutConstraint *c = [nf.widthAnchor constraintEqualToConstant:101]; c.priority = 999; return c; }), @"active", @YES);   // art 111
    sp_ekv(cv, SP_FK(@"msg", mc, msg, TP, mc, TP), @"constant", @14);
    sp_ekv(cv, SP_FK(@"msgb", mc, mc, B, msg, B), @"constant", @(MAX(0, 14 - ceil(msg.intrinsicContentSize.height))));   // SL's field is 14 tall, Lucida 11's 13: same baseline, the pane still 11 under 28
    sp_ekv(cv, SP_FK(@"row", fn, field.superview, TP, fn, TP), @"constant", @17);
    sp_ekv(cv, SP_FK(@"fnh", fn, fn, H, nil, 0), @"constant", @39);
    sp_ekv(cv, SP_FK(@"fcx", fn, field, CX, fn, CX), @"constant", @(-0.5));   // field x 143, disclosure 398
    sp_ekv(cv, SP_FK(@"tbh", tb, tb, H, nil, 0), @"constant", @57);
    sp_ekv(cv, SP_FK(@"lcy", tb, lst, CY, tb, CY), @"constant", @8.5);
    sp_ekv(cv, SP_FK(@"wcy", tb, wb, CY, tb, CY), @"constant", @7.5);
    sp_ekv(cv, SP_FK(@"scy", tb, srch, CY, tb, CY), @"constant", @8.5);
    sp_ekv(cv, SP_FK(@"ll", tb, lst, L, tb, L), @"constant", @13);         // history frame x 10: art (57) centred, visible 10..62 (VM)
    CGFloat avail = MAX(130, NSWidth(cv.bounds) - 407), d = MAX(0, avail - 230);   // _positionAndResizeSearchParts: search <= 230 ending 9 in, pop-up 233..280 (cv: the TopBar's frame is last pass's here)
    BOOL searching = sp_searching(cls);                   // searching, SL hides the path picker: the field from x 280 (switcher maxX 153 + 6 + 116.5 + 6, VM 280), the count before it
    sp_ekv(cv, SP_FK(@"st", tb, tb, T, srch, T), @"constant", @9);
    sp_ekv(cv, SP_FK(@"sw", srch, srch, W, nil, 0), @"constant", @(searching ? MAX(130, NSWidth(cv.bounds) - 289) : avail - d));
    NSLayoutConstraint *sx = SP_FK(@"sx", tb, srch, L, wb, T);   // field >= the hidden picker + 8: it would push the panel wider every pass
    if (searching) { sp_ekv(cv, wb, @"hidden", @YES); sp_ekv(cv, sx, @"active", @NO); }
    else { sp_unkv(wb, @"hidden"); sp_unkv(sx, @"active"); }
    sp_ekv(cv, SP_FK(@"pw", pop, pop, W, nil, 0), @"constant", @(MIN(233 + d, 280) - 7));   // frame = alignment + 7
    sp_ekv(cv, SP_FK(@"bt", bar, left, TP, bar, TP), @"constant", @23);
    sp_ekv(cv, SP_FK(@"bb", bar, bar, B, left, B), @"constant", @13);
    sp_ekv(cv, SP_FK(@"bl", bar, left, L, bar, L), @"constant", @22);
    sp_ekv(cv, SP_FK(@"br", bar, bar, T, right, T), @"constant", @22);
    NSLayoutGuide *ig = nil;                              // the browser's inset guide 1 up: FinderKit's row 0 (1 under the inset) right under the line, as SL's
    for (NSLayoutConstraint *c in guts.constraints)
        if (!ig && [c.firstItem isKindOfClass:NSLayoutGuide.class] && c.firstAttribute == TP && c.secondItem == top && c.secondAttribute == B) ig = c.firstItem;
    sp_ekv(cv, SP_FK(@"ig", guts, ig, TP, top, B), @"constant", @(-1));
    #undef SP_FK
    if ([right isKindOfClass:NSStackView.class]) sp_ekv(cv, right, @"spacing", @12);
    NSStackView *bs = (NSStackView *)ids[@"bottomStackView"];
    if ([bs isKindOfClass:NSStackView.class]) { NSEdgeInsets e = bs.edgeInsets; e.top = 14; sp_ekv(cv, bs, @"edgeInsets", [NSValue valueWithEdgeInsets:e]); }
    sp_ekv(cv, cls[@"FIArrangeByPopUp"], @"hidden", @YES);   // SL has no group-by; the stack would reach the pop-up
    if (sbs && top && bot) {                              // the sidebar runs under both overlays
        sp_ekv(cv, sbs, @"automaticallyAdjustsContentInsets", @NO);
        sp_ekv(cv, sbs, @"contentInsets", [NSValue valueWithEdgeInsets:NSEdgeInsetsMake(NSHeight(top.frame), 0, NSHeight(bot.frame), 0)]);
    }
    for (NSString *k in @[@"Horizontal Line at top", @"Horizontal Line at bottom"]) sp_kv(cv, ids[k], @"alphaValue", @0);   // AppKit hides them collapsed
    if (!objc_getAssociatedObject(p, &kSPSizedKey) && [p isKindOfClass:NSWindow.class]) {   // once per expansion (the user may resize), after the pass: the panel's first passes run in its init, before AppKit restores the stored size
        objc_setAssociatedObject(p, &kSPSizedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak NSWindow *wp = p;
        __weak NSScrollView *ws = sbs;
        __weak NSView *wcv = cv;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSWindow *w = wp;
            BOOL e;
            if (!w || !sp_on(w, &e)) { if (w) objc_setAssociatedObject(w, &kSPSizedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); return; }
            @try {
                for (NSLayoutConstraint *c in wcv.constraints) if (c.active && [c.identifier hasPrefix:@"ExpansionTemp"]) c.active = NO;   // init's (the service learns the client later): >= stored @509, undoing this until -begin
                [w setContentSize:sp_exp_size(w)];
                NSView *sv = ws.superview;
                while (sv && ![sv isKindOfClass:NSSplitView.class]) sv = sv.superview;
                if (sv.subviews.count > 1) [(NSSplitView *)sv setPosition:159 ofDividerAtIndex:0];   // not a width constraint: it would beat the split's holding priority after a drag
                [w.contentView layoutSubtreeIfNeeded];    // FinderKit scrolled its browser at the stored size and Finder's row height: the path's end back in view
                iw_walk(w.contentView, ^(NSView *v) {
                    if (![v isKindOfClass:NSBrowser.class] || ((NSBrowser *)v).lastColumn < 0) return;
                    NSBrowser *b = (NSBrowser *)v;
                    for (NSInteger c = 0; c <= b.lastColumn; c++) { NSInteger r = [b selectedRowInColumn:c]; if (r >= 0) [b scrollRowToVisible:r inColumn:c]; }
                    for (NSView *s in b.subviews) if ([s isKindOfClass:NSScrollView.class]) {   // SL's: whole columns from the left, the path's end last
                        NSClipView *cl = ((NSScrollView *)s).contentView;
                        NSInteger first = b.lastColumn;
                        CGFloat room = NSWidth(cl.bounds) - [b widthOfColumn:first];
                        while (first > 0 && room >= [b widthOfColumn:first - 1]) room -= [b widthOfColumn:--first];
                        [cl scrollToPoint:NSMakePoint(MAX(0, NSMinX(cl.bounds) + NSMinX([b frameOfColumn:first])), NSMinY(cl.bounds))];
                        [(NSScrollView *)s reflectScrolledClipView:cl];
                    }
                });
                tps_logf([NSString stringWithFormat:@"savepanel: expanded to %@, sidebar %g", NSStringFromSize([w contentRectForFrameRect:w.frame].size), NSWidth(ws.frame)]);
            } @catch (NSException *x) { tps_logf([@"savepanel: sizing threw " stringByAppendingString:x.reason ?: @"?"]); }
        });
    }
}

// SL's view switcher in place of FinderKit's view pop-down (hidden; its controller stays the model: viewStyle FourCC)
static BOOL sp_segs;                                  // the segment hooks took (savepanel_install)
static void sp_navrow(NSView *cv, NSMutableDictionary<NSString *, NSView *> *ours, NSView *tb, NSView *vo, BOOL on) {
    TPSSPViewSwitcher *sw = (TPSSPViewSwitcher *)ours[@"viewsw"];
    static Class vcc;
    static BOOL enc;
    if (!vcc && (vcc = objc_getClass("FIViewOptionsPopUpController"))) {
        Method m1 = class_getInstanceMethod(vcc, sel_registerName("viewStyle")), m2 = class_getInstanceMethod(vcc, sel_registerName("containerController"));
        enc = m1 && m2 && !strcmp(method_getTypeEncoding(m1), "i16@0:8") && !strcmp(method_getTypeEncoding(m2), "@16@0:8");
        if (!enc) tps_log("savepanel: FIViewOptionsPopUpController changed, no view switcher");
    }
    id vc = vo.nextResponder;
    if (!on || !tb || !enc || !sp_segs || ![vc isKindOfClass:vcc]) { if (sw && !sw.hidden) sw.hidden = YES; return; }   // no segment hooks: FinderKit's pop-down stays
    if (!sw || sw.superview != tb) {
        [sw removeFromSuperview];
        sw = [TPSSPViewSwitcher new];
        sw.segmentCount = 3;
        sw.segmentStyle = NSSegmentStyleSeparated;
        sw.trackingMode = NSSegmentSwitchTrackingSelectOne;
        NSArray<NSString *> *gn = @[@"icon", @"list", @"column"], *ax = @[@"Icon", @"List", @"Columns"];
        for (NSInteger i = 0; i < 3; i++) {
            [sw setWidth:25 forSegment:i];
            NSImage *g = [tl_glyph_image(gn[i]) copy];
            g.accessibilityDescription = ax[i];
            [sw setImage:g forSegment:i];
        }
        sw.target = sw;
        sw.action = @selector(tps_pick:);
        sw.translatesAutoresizingMaskIntoConstraints = NO;
        [tb addSubview:sw];
        [NSLayoutConstraint activateConstraints:@[[sw.widthAnchor constraintEqualToConstant:79], [sw.heightAnchor constraintEqualToConstant:24],   // frame 83 = the art, x 70 (VM)
                                                 [sw.leadingAnchor constraintEqualToAnchor:tb.leadingAnchor constant:72], [sw.centerYAnchor constraintEqualToAnchor:tb.centerYAnchor constant:8.5]]];
        ours[@"viewsw"] = sw;
    }
    sw.container = ((id (*)(id, SEL))objc_msgSend)(vc, sel_registerName("containerController"));
    sw.model = vc;
    [sw tps_sync];
    if (sw.hidden) sw.hidden = NO;
    sp_ekv(cv, vo, @"hidden", @YES);
}

// SL's -_configureBottomControls: Hide extension iff expanded, canSelectHiddenExtension and Finder's "Show all filename extensions" off
static void sp_hidex(NSView *cv, NSMutableDictionary<NSString *, NSView *> *ours, id p, NSDictionary<NSString *, NSView *> *ids, BOOL exp) {
    static BOOL (*showAll)(void);
    if (!showAll) showAll = (BOOL (*)(void))dlsym(RTLD_DEFAULT, "_LSGetShowAllExtensionsPreference");
    TPSSPHideExtension *hx = (TPSSPHideExtension *)ours[@"hidex"];
    NSView *nf = ids[@"NewFolderButton"];
    NSStackView *left = [nf.superview isKindOfClass:NSStackView.class] ? (NSStackView *)nf.superview : nil;
    BOOL want = exp && left && showAll && !showAll() && [p respondsToSelector:@selector(canSelectHiddenExtension)] && [p canSelectHiddenExtension];
    if (!want) { if (hx && !hx.hidden) hx.hidden = YES; return; }
    if (!hx || hx.superview != left) {
        [hx removeFromSuperview];
        hx = [TPSSPHideExtension new];
        [left insertArrangedSubview:hx atIndex:0];
        CGFloat w = 20 + ceil([@"Hide extension" sizeWithAttributes:@{NSFontAttributeName: iw_lucida(13, NO)}].width);
        [hx.widthAnchor constraintEqualToConstant:w].active = YES;
        [hx.heightAnchor constraintEqualToConstant:20].active = YES;      // the alignment rect (frame 18)
        [left setCustomSpacing:MAX(8, 127 - w) afterView:hx];          // New Folder's bezel 149 in (VM): 22 + w + this
        ours[@"hidex"] = hx;
    }
    hx.panel = p;
    [hx tps_sync];
    if (hx.hidden) hx.hidden = NO;
}
static void sp_count(NSView *cv, NSMutableDictionary<NSString *, NSView *> *ours, NSDictionary<NSString *, NSView *> *ids, NSDictionary<NSString *, NSView *> *cls, BOOL on) {
    TPSSPCount *n = (TPSSPCount *)ours[@"count"];
    NSView *tb = ids[@"TopBar"], *srch = cls[@"FI_TSuggestionsSearchField"];
    id bv = cls[@"bv"].nextResponder;
    static BOOL enc;
    static Class bbv;
    if (!bbv && (bbv = objc_getClass("FI_TBaseBrowserViewController"))) {
        Method m = class_getInstanceMethod(bbv, sel_registerName("itemCount"));
        enc = m && !strcmp(method_getTypeEncoding(m), "Q16@0:8");
        if (!enc) tps_log("savepanel: FI_TBaseBrowserViewController itemCount changed, no search count");
    }
    if (!on || !enc || !tb || !srch || srch.superview != tb || !bv || !sp_searching(cls)) { if (n && !n.hidden) n.hidden = YES; n.model = nil; return; }
    if (!n || n.superview != tb) {
        [n removeFromSuperview];
        n = [TPSSPCount labelWithString:@""];
        n.font = iw_lucida(13, NO); n.textColor = NSColor.blackColor; n.alignment = NSTextAlignmentRight;
        n.translatesAutoresizingMaskIntoConstraints = NO;
        [tb addSubview:n];
        [NSLayoutConstraint activateConstraints:@[[n.trailingAnchor constraintEqualToAnchor:srch.leadingAnchor constant:-10],   // ink 10 before the field (VM)
                                                 [n.firstBaselineAnchor constraintEqualToAnchor:srch.topAnchor constant:18]]];   // VM: baseline 18 under the field's top
        ours[@"count"] = n;
    }
    n.model = bv;
    if (n.hidden) n.hidden = NO;
}

static void sp_style(NSView *cv) {
    NSMutableDictionary<NSString *, NSView *> *ours = objc_getAssociatedObject(cv, &kSPOursKey);
    id p = sp_panel(cv);
    if (!p) {
        sp_exp_off(cv);
        sp_undo(cv);
        for (NSView *o in ours.allValues) if (!o.hidden) o.hidden = YES;
        return;
    }
    if (!ours) { ours = [NSMutableDictionary dictionary]; objc_setAssociatedObject(cv, &kSPOursKey, ours, OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
    BOOL exp, on = sp_on(p, &exp);
    static Class kc[6], bvc, bbv;
    static NSString *kn[6] = {@"FI_TSidebarScrollView", @"FI_TSuggestionsSearchField", @"FIArrangeByPopUp", @"FI_TSegmentedControl", @"FIViewOptionsPopUp", @"FI_TSearchScopeSlice"};
    if (!bvc) { for (int i = 0; i < 6; i++) kc[i] = objc_getClass(kn[i].UTF8String); bvc = objc_getClass("FI_TBrowserViewContainerController"); bbv = objc_getClass("FI_TBaseBrowserViewController"); }
    NSMutableDictionary<NSString *, NSView *> *ids = [NSMutableDictionary dictionary], *cls = [NSMutableDictionary dictionary];
    iw_walk(cv, ^(NSView *v) {
        if (v.identifier.length && !ids[v.identifier]) ids[v.identifier] = v;
        if (!on) return;
        for (int i = 0; i < 6; i++) if (kc[i] && !cls[kn[i]] && [v isKindOfClass:kc[i]]) cls[kn[i]] = v;
        if (bvc && !cls[@"bc"] && [v.nextResponder isKindOfClass:bvc]) cls[@"bc"] = v;
        if (bbv && !cls[@"bv"] && [v.nextResponder isKindOfClass:bbv] && !v.isHiddenOrHasHiddenAncestor) cls[@"bv"] = v;
    });
    #define SP_ID(cls, name) ([ids[name] isKindOfClass:cls.class] ? (cls *)ids[name] : nil)

    for (NSString *k in @[@"Top Browser Overlay Visual Effect View", @"Bottom Browser Overlay Visual Effect View"]) {
        NSView *ov = SP_ID(NSVisualEffectView, k), *bg = ours[k];
        if (!ov) continue;
        if (!bg || bg.superview != ov) {
            [bg removeFromSuperview];
            bg = [[TPSSPFill alloc] initWithFrame:ov.bounds];
            bg.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [ov addSubview:bg positioned:NSWindowBelow relativeTo:nil];
            ours[k] = bg;
        }
        if (bg.hidden) bg.hidden = NO;
    }

    NSFont *l11 = iw_lucida(11, NO), *l13 = iw_lucida(13, NO);
    NSTextField *msg = SP_ID(NSTextField, @"_messageTextField"), *nl = SP_ID(NSTextField, @"nameFieldLabel"), *wl = SP_ID(NSTextField, @"whereLabel");
    NSTextField *field = SP_ID(NSTextField, @"saveAsNameTextField");
    if (msg && l11) { sp_kv(cv, msg, @"font", l11); sp_kv(cv, msg, @"textColor", NSColor.blackColor); sp_kv(cv, msg, @"alignment", @(NSTextAlignmentCenter)); }
    if (field && l13) {
        sp_kv(cv, field, @"bezelStyle", @(NSTextFieldSquareBezel));   // SL's square field and insets (Sequoia's rounded ones sit 5 further in)
        sp_kv(cv, field, @"font", l13);
        NSText *ed = field.currentEditor;                             // editing may already have begun
        if (ed && ![ed.font isEqual:l13]) ed.font = l13;
    }
    if (nl && wl && l13) {                            // whereLabel's edges are tied to nameFieldLabel's (FinderKit re-derives its own width): size that one
        CGFloat w = 0;
        for (NSTextField *t in @[nl, wl]) {
            w = MAX(w, [t.stringValue sizeWithAttributes:@{NSFontAttributeName: l13}].width);
            sp_kv(cv, t, @"font", l13); sp_kv(cv, t, @"textColor", NSColor.blackColor); sp_kv(cv, t, @"alignment", @(NSTextAlignmentRight));
        }
        for (NSLayoutConstraint *c in nl.constraints)
            if (c.firstItem == nl && c.firstAttribute == NSLayoutAttributeWidth && !c.secondItem && c.relation == NSLayoutRelationEqual) sp_kv(cv, c, @"constant", @(ceil(w) + 4));
    }
    for (NSString *k in @[@"appCentricAccessoryViewSeparatorBoxTop", @"appCentricAccessoryViewSeparatorBoxBottom"]) sp_kv(cv, SP_ID(NSBox, k), @"alphaValue", @0);

    NSView *acc = ids[@"accessoryContainer"];
    TPSSPBox *box = (TPSSPBox *)ours[@"box"];
    if (acc && (!box || box.superview != cv)) {
        [box removeFromSuperview];
        box = [TPSSPBox new];
        box.translatesAutoresizingMaskIntoConstraints = NO;
        [cv addSubview:box];
        [NSLayoutConstraint activateConstraints:@[[box.topAnchor constraintEqualToAnchor:acc.topAnchor constant:-6], [box.bottomAnchor constraintEqualToAnchor:acc.topAnchor],   // the strip above the slot, touching it
                                                 [box.leadingAnchor constraintEqualToAnchor:acc.leadingAnchor constant:7], [box.trailingAnchor constraintEqualToAnchor:acc.trailingAnchor constant:-7]]];
        ours[@"box"] = box;
    }
    if (box) { box.boxAcc = acc; if (box.hidden) box.hidden = NO; box.needsDisplay = YES; }
    NSArray<NSString *> *ovk = @[@"Top Browser Overlay Visual Effect View", @"Bottom Browser Overlay Visual Effect View"];
    for (NSUInteger i = 0; i < ovk.count; i++) {
        TPSSPFill *f = (TPSSPFill *)ours[ovk[i]];
        BOOL holds = acc && [acc isDescendantOf:f.superview];   // only the overlay holding the slot draws the box, under FinderKit's stack
        int nav = on ? (int)i + 1 : 0;
        if (f.boxAcc != (holds ? acc : nil)) f.boxAcc = holds ? acc : nil;
        if (f.nav != nav) { f.nav = nav; f.needsDisplay = YES; }
        if (holds) f.needsDisplay = YES;
    }

    TPSSPDisclosure *d = (TPSSPDisclosure *)ours[@"disc"];
    NSButton *orig = SP_ID(NSButton, @"Collapse Button") ?: d.orig;   // a hidden arranged view may be detached
    NSView *row = ids[@"fileNameContainer"];
    if (orig && field && row && (!d || d.superview != row)) {
        [d removeFromSuperview];
        d = [TPSSPDisclosure new];
        [row addSubview:d];
        [NSLayoutConstraint activateConstraints:@[[d.widthAnchor constraintEqualToConstant:29], [d.heightAnchor constraintEqualToConstant:26],
                                                 [d.leadingAnchor constraintEqualToAnchor:field.trailingAnchor constant:5], [d.centerYAnchor constraintEqualToAnchor:field.centerYAnchor constant:1]]];
        ours[@"disc"] = d;
    }
    if (d && orig) {
        d.orig = orig;
        if (d.hidden) d.hidden = NO;
        if (d.enabled != orig.enabled) d.enabled = orig.enabled;
        if (![d.accessibilityLabel isEqualToString:orig.accessibilityLabel]) d.accessibilityLabel = orig.accessibilityLabel;
        if (d.up != exp) { d.up = exp; d.needsDisplay = YES; }
        sp_kv(cv, SP_ID(NSStackView, @"Where Buttons"), @"detachesHiddenViews", @(exp));   // first: collapsed, the hidden button keeps its slot (field 235); expanded, SL's lone pop-up. Follows isExpanded, not the settled state: flipped before AppKit's _configureSavePane it detaches whereLabel and the collapse throws
        sp_kv(cv, orig, @"hidden", @YES);
    }
    sp_exp(cv, p, ids, cls, exp, on);
    sp_navrow(cv, ours, ids[@"TopBar"], cls[@"FIViewOptionsPopUp"], on);
    sp_hidex(cv, ours, p, ids, exp);
    sp_count(cv, ours, ids, cls, on);
    #undef SP_ID
}

static void sp_dump(NSView *cv) {
    if (objc_getAssociatedObject(cv, &kSPDumpKey) || access(tps_file("tenpointsix.savepanel-dump"), F_OK)) return;
    objc_setAssociatedObject(cv, &kSPDumpKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    const char *how;
    id p = sp_find_panel(cv, &how);
    int pid = sp_pid(p);
    char path[PROC_PIDPATHINFO_MAXSIZE] = "";
    if (pid > 0 && proc_pidpath(pid, path, sizeof path) <= 0) strcpy(path, "?");
    if (pid > 0 && strcmp(path, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder") && strcmp(path, "?")) return;   // other apps' panels (typed names) stay out of the log
    NSMutableString *chain = [NSMutableString string];
    for (NSResponder *r = cv.nextResponder; r && chain.length < 600; r = r.nextResponder) [chain appendFormat:@" > %@", r.class];
    BOOL exp = [p respondsToSelector:@selector(isExpanded)] && ((BOOL (*)(id, SEL))objc_msgSend)(p, @selector(isExpanded));
    tps_logf([NSString stringWithFormat:@"savepanel: dump panel %@ via %s expanded %d pid %d %s gate %d | window %@ key %d appActive %d | panel %@ cv %@ | chain%@",
              [p class], how, exp, pid, path, sp_panel(cv) != nil, cv.window.class, cv.window.isKeyWindow, NSApp.isActive,
              [p isKindOfClass:NSWindow.class] ? NSStringFromRect([(NSWindow *)p frame]) : @"-", NSStringFromRect(cv.frame), chain]);
    if (cv.window) tps_dump_window(cv.window);
}

static void sp_sgt_install(void) {                    // Suggestions (Finder's search field cell) loads with the first panel, after our install
    static BOOL done;
    if (done || !sp_service || !objc_getClass("SGTSearchFieldCell")) return;
    done = YES;
    tps_logf([NSString stringWithFormat:@"install: savepanel SGTSearchFieldCell %@", ZKSwizzle(TPS_SGTSearchFieldCell, SGTSearchFieldCell) ? @"OK" : @"FAILED"]);
    if (sc_in_service) tps_logf([NSString stringWithFormat:@"install: savepanel suggestions off: field %@", objc_getClass("SGTSearchField") && ZKSwizzle(TPS_SGTSearchField, SGTSearchField) ? @"OK" : @"FAILED"]);
}

@interface TPS_NSOpenAndSavePanelContentView_sp : NSView @end
@implementation TPS_NSOpenAndSavePanelContentView_sp
- (void)layout {
    ZKOrig(void);
    static BOOL busy;
    if (busy) return;
    busy = YES;
    @try { sp_sgt_install(); } @catch (NSException *e) { tps_logf([@"install: savepanel SGTSearchFieldCell threw " stringByAppendingString:e.reason ?: @"?"]); }
    static NSUInteger passes;                         // a burst ends at a 1-s pause: an expand/collapse is ~100 passes, a loop never pauses
    static CFAbsoluteTime last;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - last > 1) passes = 0;
    last = now;
    if (++passes == 1000) tps_log("savepanel: 1000 layout passes without a 1-s pause (a relayout loop?)");
    @try { sp_style(self); sp_dump(self); } @catch (NSException *e) { tps_logf([@"savepanel: style threw " stringByAppendingString:e.reason ?: @"?"]); }
    busy = NO;
}
@end

static NSView *sp_cv_of(NSWindow *w) {
    __block NSView *cv = sp_content(w.contentView);
    if (!cv) iw_walk(w.contentView, ^(NSView *v) { if (!cv && iw_is(v, "NSOpenAndSavePanelContentView")) cv = v; });
    return cv;
}
static void sp_hidex_sync(NSWindow *p) {            // -setExtensionHidden: from anywhere (the client, typing the extension: AppKit's own calls it)
    if ([objc_getAssociatedObject(p, &kSPFinderKey) boolValue]) [(TPSSPHideExtension *)[objc_getAssociatedObject(sp_cv_of(p), &kSPOursKey) objectForKey:@"hidex"] tps_sync];
}
static void sp_anim_end(NSWindow *w) {                // no layout pass follows the expand/collapse animation: sp_style must see the settled state
    if ([objc_getAssociatedObject(w, &kSPFinderKey) boolValue]) sp_cv_of(w).needsLayout = YES;
}
@interface TPS_NSRemoteSavePanel_sp : NSPanel @end
@implementation TPS_NSRemoteSavePanel_sp
- (void)_configureAll {                               // tag the content view with its panel, in case ViewBridge re-hosts it off the panel's responder chain
    ZKOrig(void);
    NSView *cv = sp_cv_of(self);
    if (!cv) return;
    TPSWeakBox *b = [TPSWeakBox new];
    b.obj = self;
    objc_setAssociatedObject(cv, &kSPPanelKey, b, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
- (void)_markExpandAnimationEnd { ZKOrig(void); sp_anim_end(self); }
// AppKit's expanded size (stored, else 800x448), held >= @509 by init, -begin and the expand toggle: SL's for Finder's
- (NSSize)_readExpandedFrameSize:(NSSize)min { return sp_fin(self, "read") ? sp_exp_size(self) : ZKOrig(NSSize, min); }
- (void)setExtensionHidden:(BOOL)h { ZKOrig(void, h); sp_hidex_sync(self); }
@end
@interface TPS_NSLocalSavePanel_sp : NSPanel @end     // the in-process harness panel (own IMPs)
@implementation TPS_NSLocalSavePanel_sp
- (void)_markExpandAnimationEnd { ZKOrig(void); sp_anim_end(self); }
- (NSSize)_readExpandedFrameSize:(NSSize)min { return sp_fin(self, "read") ? sp_exp_size(self) : ZKOrig(NSSize, min); }
- (void)setExtensionHidden:(BOOL)h { ZKOrig(void, h); sp_hidex_sync(self); }
@end

@interface TPS_NSButtonCell_sp : NSButtonCell @end
@implementation TPS_NSButtonCell_sp
- (BOOL)wantsUpdateLayerInView:(NSView *)v { int k = sp_kind(v); return k == 1 || k == 2 ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { int k = sp_kind(v); return k == 1 || k == 2 ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return sp_kind(self.controlView) == 1 ? YES : ZKOrig(BOOL); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {   // SL's regular push button; 82 of the 86-pt padded frame (SL's frames)
    if (sp_kind(v) != 1) return ZKOrig(void, f, v);
    BOOL ret = [self.keyEquivalent isEqualToString:@"\r"] || v.window.defaultButtonCell == self;
    NSRect r = NSInsetRect(f, 2, 0);
    iw_three(iw_push_art(self, ret, sp_key(v)), NSMakeRect(NSMinX(r), NSMinY(r) + floor((NSHeight(r) - 32) / 2), NSWidth(r), 32), 20, 20);
    iw_push_title(self.title, r, v.isFlipped, self.isEnabled);
}
@end
@interface TPS_NSPopUpButtonCell_sp : NSPopUpButtonCell @end
@implementation TPS_NSPopUpButtonCell_sp
- (BOOL)_needRedrawOnWindowChangedKeyState { return sp_kind(self.controlView) == 2 ? YES : ZKOrig(BOOL); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {   // labelend body + blue arrow cap (arrows in the art); icon 11 in, title origin 31 in, baseline 16 under the art's top
    if (sp_kind(v) != 2) return ZKOrig(void, f, v);
    CGFloat x0 = NSMinX(f), x1 = NSMaxX(f), y = v.isFlipped ? NSMaxY(f) - 25 : NSMinY(f);
    NSString *cap = self.isHighlighted ? @"savepanel-popup-cap-pressed" : sp_key(v) ? @"savepanel-popup-cap" : @"savepanel-popup-cap-inactive";
    sp_cols(@"savepanel-popup-body", 0, 8, NSMakeRect(x0, y, 8, 25));
    sp_cols(@"savepanel-popup-body", 8, 1, NSMakeRect(x0 + 8, y, x1 - 23 - x0 - 8, 25));
    sp_cols(cap, 3, 1, NSMakeRect(x1 - 24, y, 1, 25));
    sp_cols(cap, 6, 23, NSMakeRect(x1 - 23, y, 23, 25));
    CGFloat top = v.isFlipped ? y : NSMaxY(f), dir = v.isFlipped ? 1 : -1;
    NSImage *icon = self.selectedItem.image ?: self.image;
    if (icon) [icon drawInRect:NSMakeRect(x0 + 11, v.isFlipped ? top + 2 : top - 18, 16, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:self.isEnabled ? 1 : 0.5 respectFlipped:YES hints:nil];
    NSDictionary *at = @{NSFontAttributeName: iw_lucida(13, NO), NSForegroundColorAttributeName: self.isEnabled ? NSColor.blackColor : iw_gray(128)};
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(x0 + 31, NSMinY(f), MAX(0, x1 - 24 - x0 - 31), NSHeight(f)));
    [self.title drawWithRect:NSMakeRect(x0 + 31, top + dir * 16, x1 - x0, 0) options:0 attributes:at context:nil];
    [NSGraphicsContext restoreGraphicsState];
}
@end
@interface TPS_NSTextFieldCell_sp : NSTextFieldCell @end
@implementation TPS_NSTextFieldCell_sp
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {   // SL's square text field bezel (2|27|2 x 3|3|3)
    if (sp_kind(v) != 3) return ZKOrig(void, f, v);
    cto_nine(@"savepanel-field", f, v, 2, 2, 3, 3);
    [self drawInteriorWithFrame:f inView:v];
}
@end
@interface TPS_NSButton_sp : NSButton @end
@implementation TPS_NSButton_sp
- (BOOL)wantsUpdateLayer { int k = sp_kind(self); return k == 1 || k == 2 ? NO : ZKOrig(BOOL); }
@end
@interface TPS_NSTextField_sp : NSTextField @end      // NSSavePanelNameField in the service (a plain NSTextField in a local panel) owns no IMP of its own
@implementation TPS_NSTextField_sp
- (BOOL)wantsUpdateLayer { return sp_kind(self) == 3 ? NO : ZKOrig(BOOL); }
@end

// SL's nav browser rows: names of items Save can't pick are #808080, not tertiaryLabel (disabled rows are never selected)
@interface TPS_FI_TListNameField_sp : NSTextField @end
static void sp_dim(NSTextField *t) {
    static Class cc;
    if (!cc) cc = objc_getClass("FI_TColumnCellView");   // column view only: list mode stays stock (its other columns keep tertiaryLabel)
    SEL d = sel_registerName("isDimmed");
    if (cc && [t.superview isKindOfClass:cc] && sp_fwin(t) && [t respondsToSelector:d] && ((BOOL (*)(id, SEL))objc_msgSend)(t, d)) t.textColor = iw_gray(128);
}
@implementation TPS_FI_TListNameField_sp
- (void)updateTextColor { ZKOrig(void); sp_dim(self); }
- (void)viewDidMoveToWindow { ZKOrig(void); sp_dim(self); }   // FinderKit colours column 0 before the panel window
@end

@interface TPS_FI_TColumnRowView_sp : NSTableRowView @end   // TPS_TColumnRowView less drawSelectionInRect: (cv_band draws the band)
@implementation TPS_FI_TColumnRowView_sp
- (void)layout { ZKOrig(void); if (sp_fwin(self)) cv_style_row(self); }
- (void)setSelected:(BOOL)s { ZKOrig(void, s); if (sp_fwin(self)) cv_style_row(self); }
- (void)setEmphasized:(BOOL)e { ZKOrig(void, e); if (sp_fwin(self)) cv_style_row(self); }
@end

// FinderKit's column view in the panel: the Finder column hooks (columnview section) onto its FI_ twins, gated by sp_fwin
static void sp_browser_install(void) {
    if (!objc_getClass("FI_TColumnView")) dlopen("/System/Library/PrivateFrameworks/FinderKit.framework/FinderKit", RTLD_NOW);   // the service links it; the harness doesn't
    cv_service = YES;
    struct { const char *name; BOOL ok; } r[] = {
        {"FI_TColumnView", objc_getClass("FI_TColumnView") && ZKSwizzle(TPS_TColumnView, FI_TColumnView)},
        {"FI_TColumnViewController", objc_getClass("FI_TColumnViewController") && ZKSwizzle(TPS_TColumnViewController, FI_TColumnViewController)},
        {"FI_TBrowserTableView", objc_getClass("FI_TBrowserTableView") && ZKSwizzle(TPS_TBrowserTableView, FI_TBrowserTableView)},
        {"FI_TBrowserColumnView", objc_getClass("FI_TBrowserColumnView") && ZKSwizzle(TPS__NSBrowserColumnView, FI_TBrowserColumnView)},
        {"FI_TColumnRowView", objc_getClass("FI_TColumnRowView") && ZKSwizzle(TPS_FI_TColumnRowView_sp, FI_TColumnRowView)},
        {"FI_TColumnCellView", objc_getClass("FI_TColumnCellView") && ZKSwizzle(TPS_TColumnCellView, FI_TColumnCellView)},
        {"FI_TListNameField", objc_getClass("FI_TListNameField") && ZKSwizzle(TPS_FI_TListNameField_sp, FI_TListNameField)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: savepanel browser"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    tps_logf(m);
}

// FinderKit's list and icon views in the panel: the listview section's hooks. Rows, cells, the scroll view, items' bubbles and
// plates: on per-instance twins (TPSSP_FI_*: the FI_ class + the Finder hook class via ZKSwizzle, so ZKOrig reaches the FI_
// class), as class-wide the selectors they inherit (drawSelectionInRect:, -layout, -tile) would move every app's panel rows off
// AppKit's own drawing; only Finder's panel's instances change class. The table, grid and list controller come KVO'd: their
// hooks are class-wide, on selectors no drawing path checks, each gated (CV_OFF, gv_win, lv_icon_width's TPS scroller)
enum { SPV_SCROLL, SPV_ROW, SPV_HROW, SPV_HCELL, SPV_NAME, SPV_CELL, SPV_SIZE, SPV_ISEL, SPV_BUBBLE, SPV_N };
static Class spv[SPV_N];
static Class sp_twin(const char *base, Class hooks, Class more) {
    char n[96];
    snprintf(n, sizeof n, "TPSSP_%s", base);
    Class b = objc_getClass(base), c = b ? objc_allocateClassPair(b, n, 0) : nil;
    if (!c) return nil;
    objc_registerClassPair(c);
    return _ZKSwizzle(hooks, c) && (!more || _ZKSwizzle(more, c)) ? c : nil;
}
static void sp_as(id o, Class twin) { if (o && twin && object_getClass(o) == class_getSuperclass(twin)) object_setClass(o, twin); }   // exact class: a KVO'd one stays stock
static void sp_list_adopt(NSView *v) { for (int i = SPV_ROW; i <= SPV_SIZE; i++) sp_as(v, spv[i]); }
static void sp_row_adopt(NSTableRowView *rv) {
    sp_list_adopt(rv);
    for (NSView *c in rv.subviews) { sp_list_adopt(c); c.needsLayout = YES; }
    rv.needsLayout = YES;
    rv.needsDisplay = YES;
}
@interface TPS_FI_TListRowView_sp : NSTableRowView @end   // AppKit picks a row's layer path at init: the twin's draw overrides need the drawRect: one (labels)
@implementation TPS_FI_TListRowView_sp
- (BOOL)wantsUpdateLayer { return NO; }
@end
@interface TPS_FI_TListView_sp : NSOutlineView @end
@implementation TPS_FI_TListView_sp
- (NSArray<NSColor *> *)_alternatingRowBackgroundColors { return CV_OFF(self) ? ZKOrig(NSArray *) : @[NSColor.whiteColor, lv_rgb(0xedf3fe)]; }   // SL's stripes (Finder: TPS_NSColor_list, every table)
- (void)didAddRowView:(NSTableRowView *)rv forRow:(NSInteger)row { ZKOrig(void, rv, row); if (!CV_OFF(self)) sp_row_adopt(rv); }
- (NSView *)makeViewWithIdentifier:(NSUserInterfaceItemIdentifier)ident owner:(id)owner {   // before FinderKit fills it (tags, fonts)
    NSView *v = ZKOrig(NSView *, ident, owner);
    if (v && !CV_OFF(self)) sp_list_adopt(v);
    return v;
}
- (NSRect)frameOfCellAtColumn:(NSInteger)col row:(NSInteger)row {   // SL's save mode (indentationPerLevel 0): the name where the triangle was; keyboard-expanded children keep their step
    NSRect f = ZKOrig(NSRect, col, row);
    if (col < 0 || col >= self.numberOfColumns || self.tableColumns[col] != self.outlineTableColumn || CV_OFF(self)) return f;
    CGFloat in = self.indentationPerLevel;
    return NSMakeRect(NSMinX(f) - in, NSMinY(f), NSWidth(f) + in, NSHeight(f));
}
@end
static void sp_views_adopt(NSScrollView *sv) {
    NSView *doc = sv.documentView;
    BOOL list = [doc class] == objc_getClass("FI_TListView");
    if (!list && [doc class] != objc_getClass("FI_TIconCollectionView")) return;
    sp_as(sv, spv[SPV_SCROLL]);
    if (list) {                                       // what the Finder hooks did before the window: fonts, heights
        NSOutlineView *ov = (NSOutlineView *)doc;
        if ([ov.delegate class] == objc_getClass("FI_TListViewController")) lv_fonts(ov.delegate);
        if (ov.rowHeight == kFinderRow) ov.rowHeight = kListRow;
        [ov enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) { sp_row_adopt(rv); }];
        [ov noteHeightOfRowsWithIndexesChanged:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, ov.numberOfRows)]];
    }
    [TPSCarousel adoptLegacyScrollers:sv];
    [sv tile];
    static int n; if (n++ < 4) tps_logf([NSString stringWithFormat:@"savepanel: views %@, scroll %@", object_getClass(doc), object_getClass(sv)]);
}
@interface TPS_FI_TScrollView_sp : NSScrollView @end
@implementation TPS_FI_TScrollView_sp
- (void)viewDidMoveToWindow { ZKOrig(void); if (self.window && sp_fwin(self)) sp_views_adopt(self); }
@end
static void sp_icon_adopt(NSView *iv) {               // an item of Finder's panel's grid (gv_win): its bubble and plate
    for (NSView *v in iv.subviews) {
        Class was = object_getClass(v);
        sp_as(v, spv[SPV_BUBBLE]); sp_as(v, spv[SPV_ISEL]);
        if (object_getClass(v) == was) continue;
        if (was == class_getSuperclass(spv[SPV_ISEL]) && [v respondsToSelector:@selector(setBackgroundColor:)])   // FinderKit takes the plate's colour once, at init
            ((void (*)(id, SEL, id))objc_msgSend)(v, @selector(setBackgroundColor:), ((id (*)(id, SEL))objc_msgSend)(v, sel_registerName("_backgroundColor")));
        v.needsDisplay = YES;
    }
}
@interface TPS_FI_TListNameCellView_sp : NSTableCellView @end   // class-wide: search results' and column cells take their tags before any twin
@implementation TPS_FI_TListNameCellView_sp
- (void)setTags:(const void *)tags { ZKOrig(void, tags); lv_note_label(self, tags); }
@end
// the search path strip (FinderKit's path bar): SL's strip, 23 pt, Finder's path-bar drawing on a TPSSP_FI_TPathCell twin
static Class sp_pathcell;
@interface TPS_FI_TPathBarController_sp : NSViewController @end
@implementation TPS_FI_TPathBarController_sp
- (void)viewDidLayout {
    ZKOrig(void);
    NSView *bar = self.viewIfLoaded;
    if (!bar.window || !sp_fwin(bar)) return;
    NSControl *pc = bb_kv(self, @"pathControl");
    TPSBarBackground *bg = bb_background(bar, @"panelpath");
    if (![pc isKindOfClass:NSControl.class] || pc.superview != bar) return;
    NSArray *sv = bar.subviews;                           // over the banner's blur and its plus-darker separator (hiding leaves the separator's layer)
    if ([sv indexOfObjectIdenticalTo:bg] + 1 != [sv indexOfObjectIdenticalTo:pc]) [bar addSubview:bg positioned:NSWindowBelow relativeTo:pc];
    if (object_getClass(pc.cell) != sp_pathcell) { sp_as(pc.cell, sp_pathcell); pc.needsDisplay = YES; }
    for (NSLayoutConstraint *k in pc.constraints)        // FinderKit's bar height (28) holds the banner
        if (k.class == NSLayoutConstraint.class && k.firstAttribute == NSLayoutAttributeHeight && !k.secondItem && k.constant != kPathBarHeight) k.constant = kPathBarHeight;
}
@end
static void sp_views_install(void) {
    struct { int i; const char *base; Class hooks, more; } t[] = {
        {SPV_SCROLL, "FI_TScrollView", TPS_TScrollView_list.class}, {SPV_ROW, "FI_TListRowView", TPS_TListRowView.class, TPS_FI_TListRowView_sp.class},
        {SPV_HROW, "FI_TListHeaderRowView", TPS_TListHeaderRowView.class}, {SPV_HCELL, "FI_TListHeaderCellView", TPS_TListHeaderCellView.class},
        {SPV_NAME, "FI_TListNameCellView", TPS_TListNameCellView.class}, {SPV_CELL, "FI_TListCellView", TPS_TListCellView.class},
        {SPV_SIZE, "FI_TListSizeCellView", TPS_TListSizeCellView.class},
        {SPV_ISEL, "FI_TIconSelectionView", TPS_TIconSelectionView.class}, {SPV_BUBBLE, "FI_TTitleBubbleView", TPS_TTitleBubbleView.class}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: savepanel views"];
    for (size_t k = 0; k < sizeof t / sizeof t[0]; k++) {
        spv[t[k].i] = sp_twin(t[k].base, t[k].hooks, t[k].more);
        [m appendFormat:@" TPSSP_%s %@", t[k].base, spv[t[k].i] ? @"OK" : @"FAILED"];
    }
    [m appendFormat:@" FI_TScrollView %@", objc_getClass("FI_TScrollView") && ZKSwizzle(TPS_FI_TScrollView_sp, FI_TScrollView) ? @"OK" : @"FAILED"];
    sp_pathcell = sp_twin("FI_TPathCell", TPS_NSPathCell.class, nil);
    [m appendFormat:@" TPSSP_FI_TPathCell %@", sp_pathcell ? @"OK" : @"FAILED"];
    struct { const char *name; BOOL ok; } r[] = {
        {"FI_TListView", objc_getClass("FI_TListView") && ZKSwizzle(TPS_TListView, FI_TListView) && ZKSwizzle(TPS_FI_TListView_sp, FI_TListView)},
        {"FI_TListViewController", objc_getClass("FI_TListViewController") && ZKSwizzle(TPS_TListViewController, FI_TListViewController)},
        {"FI_TIconCollectionView", objc_getClass("FI_TIconCollectionView") && ZKSwizzle(TPS_TIconCollectionView, FI_TIconCollectionView)},
        {"FI_TIconView", objc_getClass("FI_TIconView") && ZKSwizzle(TPS_TIconView, FI_TIconView)},
        {"FI_TListNameCellView", objc_getClass("FI_TListNameCellView") && ZKSwizzle(TPS_FI_TListNameCellView_sp, FI_TListNameCellView)},
        {"FI_TPathBarController", objc_getClass("FI_TPathBarController") && ZKSwizzle(TPS_FI_TPathBarController_sp, FI_TPathBarController)}};
    for (size_t k = 0; k < sizeof r / sizeof r[0]; k++) [m appendFormat:@" %s %@", r[k].name, r[k].ok ? @"OK" : @"FAILED"];
    tps_logf(m);
}

// FinderKit's sidebar in the panel: the sidebar section's hooks on its FI_ twins (sb_window = this gate), plus where FinderKit
// differs: heights come from _uncachedRowHeightForRow:, and its zone order (regID 0x154) is read once, before the window
static char kSPZoneKey;
static BOOL sb_fk_devfirst;
@interface TPS_FI_TSidebarView_sp : NSOutlineView @end
@implementation TPS_FI_TSidebarView_sp
- (double)_uncachedRowHeightForRow:(long long)row {   // hidden rows stay 0
    double h = ZKOrig(double, row);
    return h > 0 && sb_window(self.window) ? sb_height(self.delegate, NULL, self, [self itemAtRow:row]) : h;
}
- (void)layout {                                      // once in the gated panel: the zones again, DEVICES first
    ZKOrig(void);
    if (objc_getAssociatedObject(self, &kSPZoneKey) || !sb_window(self.window)) return;
    objc_setAssociatedObject(self, &kSPZoneKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak NSOutlineView *ov = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SEL rp = sel_registerName("repopulateReadZoneOrderFromPrefs:");
        id d = ov.delegate;
        @try { if ([d respondsToSelector:rp]) ((void (*)(id, SEL, BOOL))objc_msgSend)(d, rp, YES); }
        @catch (NSException *x) { tps_logf([@"savepanel: sidebar repopulate threw " stringByAppendingString:x.reason ?: @"?"]); }
    });
}
@end
// FK_SidebarWidth (com.apple.finder) sizes every app's panels: Finder's panel saves none (FinderKit takes our setPosition:, the
// collapse and the re-expansion for resizes, user flag or not; each expansion is set to 159 anyway)
@interface TPS_FI_TSidebarSplitViewController_sp : NSSplitViewController @end
@implementation TPS_FI_TSidebarSplitViewController_sp
- (void)saveSidebarColumnWidthToDisk:(double)w didUserResizeSidebar:(BOOL)user {   // the verdict outlives the window (a save at teardown)
    if (sb_window(self.viewIfLoaded.window)) objc_setAssociatedObject(self, &kSPFinderKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (![objc_getAssociatedObject(self, &kSPFinderKey) boolValue]) ZKOrig(void, w, user);
}
@end
static BOOL sp_zone_order(Class vc) {                 // 0x154 answered DEVICES first only inside a gated controller's zone update
    Class ud = objc_getClass("FI_TUserDefaults");
    SEL as = sel_registerName("arrayForRegID:"), us = sel_registerName("updateZoneListToMatchPrefs:"), sb = sel_registerName("sidebar");
    Method am = ud ? class_getClassMethod(ud, as) : NULL, um = vc ? class_getInstanceMethod(vc, us) : NULL;
    if (!am || !um || strcmp(method_getTypeEncoding(am), "@20@0:8i16") || strcmp(method_getTypeEncoding(um), "v20@0:8B16")) return NO;
    id (*ao)(id, SEL, int) = (void *)method_getImplementation(am);
    void (*uo)(id, SEL, BOOL) = (void *)method_getImplementation(um);
    method_setImplementation(am, imp_implementationWithBlock(^id(id me, int rid) {
        return rid == 0x154 && sb_fk_devfirst ? @[@"devices", @"favorites", @"icloud_drive", @"tags"] : ao(me, as, rid);
    }));
    method_setImplementation(um, imp_implementationWithBlock(^(id me, BOOL read) {
        BOOL prev = sb_fk_devfirst;
        NSView *ov = [me respondsToSelector:sb] ? ((id (*)(id, SEL))objc_msgSend)(me, sb) : nil;
        sb_fk_devfirst = [ov isKindOfClass:NSView.class] && sb_window(ov.window);
        uo(me, us, read);
        sb_fk_devfirst = prev;
    }));
    return YES;
}
static void sp_sidebar_install(void) {
    Class vc = objc_getClass("FI_TSidebarViewController");
    if (!vc || !objc_getClass("FI_TSidebarView")) { tps_log("install: savepanel sidebar FAILED (no FinderKit sidebar)"); return; }
    sb_in_service = YES;
    struct { const char *name; BOOL ok; } r[] = {
        {"FI_TSidebarView", ZKSwizzle(TPS_TSidebarView, FI_TSidebarView) && ZKSwizzle(TPS_FI_TSidebarView_sp, FI_TSidebarView)},
        {"FI_TSidebarItemCell", objc_getClass("FI_TSidebarItemCell") && ZKSwizzle(TPS_TSidebarItemCell, FI_TSidebarItemCell)},
        {"FI_TImageView", objc_getClass("FI_TImageView") && ZKSwizzle(TPS_TImageView_sidebar, FI_TImageView)},
        {"NSTableRowView", ZKSwizzle(TPS_NSTableRowView_sidebar, NSTableRowView)},
        {"width", objc_getClass("FI_TSidebarSplitViewController") && ZKSwizzle(TPS_FI_TSidebarSplitViewController_sp, FI_TSidebarSplitViewController)},
        {"zone-order", sp_zone_order(vc)},
        {"zones", sb_hide_zones(vc, YES)},
        {"rows", sb_vc_hooks(vc)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: savepanel sidebar"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    tps_logf(m);
}

// the panel's search scope row: the scopebar section's hooks on FinderKit's twins (sc_in_service: sc_slice / sc_in_browser = sp_fwin). Not
// usesSuggestions NO: FinderKit then queries names only (Contents = File Name); the field's own hook (sp_sgt_install) stops the menu
static void sp_scope_install(void) {
    sc_in_service = YES;
    struct { const char *name; BOOL ok; } r[] = {
        {"FI_TSearchScopeSlice", objc_getClass("FI_TSearchScopeSlice") && ZKSwizzle(TPS_TSearchScopeSlice, FI_TSearchScopeSlice)},
        {"FI_TSearchSliceController", objc_getClass("FI_TSearchSliceController") && ZKSwizzle(TPS_TSearchSliceController, FI_TSearchSliceController)},
        {"NSButtonCell", ZKSwizzle(TPS_NSButtonCell_scope, NSButtonCell)},
        {"_NSBannerDecorationView", objc_getClass("_NSBannerDecorationView") && ZKSwizzle(TPS_NSBannerDecoration, _NSBannerDecorationView)},
        {"NSPopUpButtonCell", ZKSwizzle(TPS_NSPopUpButtonCell_scope, NSPopUpButtonCell)},       // the criteria rows (sc_crit_editor); their value fields: sc_crit_fields
        {"NSRuleEditor", ZKSwizzle(TPS_NSRuleEditor_scope, NSRuleEditor)},
        {"NSRuleEditorViewSliceRow", objc_getClass("NSRuleEditorViewSliceRow") && ZKSwizzle(TPS_NSRuleEditorViewSliceRow, NSRuleEditorViewSliceRow)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: savepanel scope"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    tps_logf(m);
}

// the instance serves Finder (launchd makes the client app responsible for it): the browser, sidebar and nav row's global hooks go
// only there (a cell with -drawWithFrame:inView: takes every search field off AppKit's text layer, stock magnifier 1 level off)
static BOOL sp_finder_process(void) {
    if (getenv("TPS_SAVEPANEL_HARNESS")) return YES;
    pid_t (*rp)(pid_t) = (pid_t (*)(pid_t))dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    char path[PROC_PIDPATHINFO_MAXSIZE];
    pid_t r = rp ? rp(getpid()) : -1;
    return r > 0 && proc_pidpath(r, path, sizeof path) > 0 && !strcmp(path, "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder");
}

void savepanel_install(void) {                         // com.apple.appkit.xpc.openAndSavePanelService only (TenPointSix.m)
    static BOOL done;
    if (done) return;
    done = YES;
    const char *need[] = {"NSOpenAndSavePanelContentView", "NSRemoteSavePanel"};
    for (int i = 0; i < 2; i++) if (!objc_getClass(need[i])) { tps_logf([NSString stringWithFormat:@"install: savepanel FAILED (no %s)", need[i]]); return; }
    BOOL ok = ZKSwizzle(TPS_NSOpenAndSavePanelContentView_sp, NSOpenAndSavePanelContentView);
    ok &= ZKSwizzle(TPS_NSRemoteSavePanel_sp, NSRemoteSavePanel);
    ok &= ZKSwizzle(TPS_NSButtonCell_sp, NSButtonCell);
    ok &= ZKSwizzle(TPS_NSPopUpButtonCell_sp, NSPopUpButtonCell);
    ok &= ZKSwizzle(TPS_NSTextFieldCell_sp, NSTextFieldCell);
    ok &= ZKSwizzle(TPS_NSButton_sp, NSButton);
    ok &= ZKSwizzle(TPS_NSTextField_sp, NSTextField);
    if (getenv("TPS_SAVEPANEL_HARNESS") && objc_getClass("NSLocalSavePanel")) ok &= ZKSwizzle(TPS_NSLocalSavePanel_sp, NSLocalSavePanel);
    tps_log(ok ? "install: savepanel OK" : "install: savepanel FAILED (a swizzle)");
    if (!sp_finder_process()) { tps_log("install: savepanel browser/sidebar/navrow skipped (not Finder's instance)"); return; }
    @try { sp_browser_install(); } @catch (NSException *e) { tps_logf([@"install: savepanel browser threw " stringByAppendingString:e.reason ?: @"?"]); }
    @try { sp_views_install(); } @catch (NSException *e) { tps_logf([@"install: savepanel views threw " stringByAppendingString:e.reason ?: @"?"]); }
    @try { sp_sidebar_install(); } @catch (NSException *e) { tps_logf([@"install: savepanel sidebar threw " stringByAppendingString:e.reason ?: @"?"]); }
    @try { sp_scope_install(); } @catch (NSException *e) { tps_logf([@"install: savepanel scope threw " stringByAppendingString:e.reason ?: @"?"]); }
    @try { cs_service_install(); } @catch (NSException *e) { tps_logf([@"install: savepanel criteria sheet threw " stringByAppendingString:e.reason ?: @"?"]); }
    @try { dates_install(); } @catch (NSException *e) { tps_logf([@"install: savepanel dates threw " stringByAppendingString:e.reason ?: @"?"]); }
    @try {                                            // the nav row: SL segments on FinderKit's back/forward + our switcher, SL search field
        sp_service = YES;
        BOOL seg = (!objc_getClass("NSSegmentItemBezelView") || ZKSwizzle(TPS_NSSegmentItemBezelView_sp, NSSegmentItemBezelView))
                && (!objc_getClass("NSSegmentItemView") || ZKSwizzle(TPS_NSSegmentItemView_sp, NSSegmentItemView));
        sp_segs = seg;
        BOOL sf = ZKSwizzle(TPS_NSSearchField_tl, NSSearchField) && ZKSwizzle(TPS_NSSearchFieldCell_tl, NSSearchFieldCell);
        tps_logf([NSString stringWithFormat:@"install: savepanel navrow segments %@ search %@", seg ? @"OK" : @"FAILED", sf ? @"OK" : @"FAILED"]);
    } @catch (NSException *e) { tps_logf([@"install: savepanel navrow threw " stringByAppendingString:e.reason ?: @"?"]); }
}

#pragma mark - savesheet

BOOL ss_save_sheet(NSWindow *w) {
    Class c = objc_getClass("TSaveSearchAccessoryViewController");
    return c && [w isKindOfClass:NSSavePanel.class] && [w.contentView respondsToSelector:@selector(accessoryView)]
             && [((NSSavePanel *)w).accessoryView.nextResponder isKindOfClass:c];
}
// a sheet the panel service puts on it (the Other… sheet): ViewBridge's rendezvous window (-[NSRemoteView _beginSheet:…], styleMask Titled)
BOOL ss_service_sheet(NSWindow *w) {
    if (!ss_save_sheet(w.sheetParent)) return NO;          // Finder only: no TSaveSearchAccessoryViewController elsewhere
    Class c = w.class;                                     // -class: a KVO subclass reports its original
    return c == objc_getClass("NSWindow.ViewBridge.rendezvous") || c == objc_getClass("NSPanel.ViewBridge.rendezvous");
}
static BOOL ss_accessory(NSButtonCell *c, NSView *v) {
    static Class aw, vc;
    if (!aw) aw = objc_getClass("NSAccessoryViewWindow");
    if (!vc) vc = objc_getClass("TSaveSearchAccessoryViewController");
    if (!aw || !vc || ![v.window isKindOfClass:aw] || !iw_checkbox(c)) return NO;
    for (NSView *s = v; s; s = s.superview) if ([s.nextResponder isKindOfClass:vc]) return YES;
    return NO;
}
static BOOL ss_key(NSView *v) { NSWindow *w = v.window.parentWindow ?: v.window; return NSApp.isActive && w.isKeyWindow; }   // the accessory window is never key itself

@interface TPS_NSButtonCell_savesheet : NSButtonCell @end
@implementation TPS_NSButtonCell_savesheet
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return ss_accessory(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return ss_accessory(self, v) ? NO : ZKOrig(BOOL, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {   // no _needRedrawOnWindowChangedKeyState YES here: AppKit would call TButton's, which disables it in this never-key window
    if (!ss_accessory(self, v)) return ZKOrig(void, f, v);
    static char kDumped;
    if (!objc_getAssociatedObject(v.window, &kDumped) && !access(tps_file("tenpointsix.savepanel-dump"), F_OK)) {
        objc_setAssociatedObject(v.window, &kDumped, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak NSWindow *ww = v.window;
        dispatch_async(dispatch_get_main_queue(), ^{ if (ww) tps_dump_window(ww); });
    }
    static char kObserved;
    NSWindow *pw = v.window.parentWindow;
    if (pw && objc_getAssociatedObject(v, &kObserved) != pw) {   // the sheet's key state, not the accessory window's
        objc_setAssociatedObject(v, &kObserved, pw, OBJC_ASSOCIATION_ASSIGN);
        for (NSNotificationName n in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:v selector:@selector(tps_ssKeyChanged:) name:n object:pw];
    }
    sp_checkbox_draw(self.state != NSControlStateValueOff, self.isEnabled, self.isHighlighted, ss_key(v), self.title, f, v);
}
@end
@interface TPS_NSButton_savesheet : NSButton @end
// SL (VM, Finder's own sheet): the box's visible edge 10 in from the sheet's sides, the checkbox art 11 inside it - not centred as
// Sequoia's NavSaveSearch.nib has it. The accessory view spans the panel from x 0, and the art sits on the button's origin.
static void ss_left(NSButton *b) {
    static char kLeft;
    if (objc_getAssociatedObject(b, &kLeft) || ![b.cell isKindOfClass:NSButtonCell.class] || !ss_accessory(b.cell, b) || !b.superview) return;
    NSView *sv = b.superview;
    for (NSLayoutConstraint *c in sv.constraints)
        if (c.active && ((c.firstItem == b && c.firstAttribute == NSLayoutAttributeCenterX) || (c.secondItem == b && c.secondAttribute == NSLayoutAttributeCenterX))) c.active = NO;
    NSLayoutConstraint *l = [b.leadingAnchor constraintEqualToAnchor:sv.leadingAnchor constant:21 + b.alignmentRectInsets.left];   // the anchor is the alignment rect; the art is on the frame
    l.active = YES;
    objc_setAssociatedObject(b, &kLeft, l, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@implementation TPS_NSButton_savesheet
- (BOOL)wantsUpdateLayer { return [self.cell isKindOfClass:NSButtonCell.class] && ss_accessory(self.cell, self) ? NO : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow { ZKOrig(void); ss_left(self); }
- (void)tps_ssKeyChanged:(NSNotification *)n { self.needsDisplay = YES; }
@end
@interface TPS_NSThemeFrame_savesheet : NSView @end
@implementation TPS_NSThemeFrame_savesheet
- (id)_cornerMask {
    NSImage *m = ZKOrig(id);
    if (!m || !(ss_save_sheet(self.window) || al_sheet(self.window))) return m;       // and Get Info's alert sheets
    static NSMutableDictionary<NSString *, NSImage *> *masks;
    if (!masks) masks = [NSMutableDictionary dictionary];
    NSString *k = NSStringFromSize(m.size);
    NSImage *sq = masks[k];
    if (!sq) {
        sq = [NSImage imageWithSize:m.size flipped:NO drawingHandler:^BOOL(NSRect r) { [NSColor.blackColor setFill]; NSRectFill(r); return YES; }];
        sq.capInsets = m.capInsets;
        sq.resizingMode = m.resizingMode;
        masks[k] = sq;
    }
    return sq;
}
@end

// ViewBridge makes the service sheet's window (defer:NO, so shaped) before it has a parent: shaped again once it's on Finder's panel
@interface TPS_NSWindow_savesheet : NSWindow @end
@implementation TPS_NSWindow_savesheet
- (void)_setSheetParent:(NSWindow *)p { ZKOrig(void, p); if (ss_service_sheet(self)) ((void (*)(id, SEL))objc_msgSend)(self, NSSelectorFromString(@"_cornerMaskChanged")); }
@end

void savesheet_install(void) {
    BOOL ok = ZKSwizzle(TPS_NSButtonCell_savesheet, NSButtonCell) && ZKSwizzle(TPS_NSButton_savesheet, NSButton) && objc_getClass("NSThemeFrame") && ZKSwizzle(TPS_NSThemeFrame_savesheet, NSThemeFrame);
    Method sp = class_getInstanceMethod(NSWindow.class, NSSelectorFromString(@"_setSheetParent:")), cm = class_getInstanceMethod(NSWindow.class, NSSelectorFromString(@"_cornerMaskChanged"));
    BOOL reshape = sp && cm && !strcmp(method_getTypeEncoding(sp), "v24@0:8@16") && !strcmp(method_getTypeEncoding(cm), "v16@0:8") && ZKSwizzle(TPS_NSWindow_savesheet, NSWindow);
    tps_logf([NSString stringWithFormat:@"install: savesheet %@ service-sheet reshape %@", ok ? @"OK" : @"FAILED", reshape ? @"OK" : @"FAILED"]);
}

#pragma mark - labels

static Class lb_kit(void) { return objc_getClass("NSLabelViewCell"); }
static BOOL lb_menu(NSView *v) { static Class c; if (!c) c = objc_getClass("TLabelViewForMenu"); return c && [v isKindOfClass:c]; }
static NSRect lb_part(id cell, NSInteger p, NSRect f) {
    SEL s = NSSelectorFromString(@"part:boundsWithFrame:");
    return ((NSRect (*)(id, SEL, NSInteger, NSRect))class_getMethodImplementation(lb_kit(), s))(cell, s, p, f);
}
static void lb_ink(NSControl *lv) {                       // "Label:" greys with the picker (VM File menu: 128)
    NSColor *ink = lv.isEnabled ? NSColor.blackColor : [NSColor colorWithSRGBRed:0.5 green:0.5 blue:0.5 alpha:1];
    for (NSTextField *t in lv.superview.subviews)
        if ([t.identifier isEqualToString:@"tps-label-title"] && ![t.textColor isEqual:ink]) t.textColor = ink;
}
static void lb_layout(NSView *c) {
    NSView *lv = nil;
    for (NSView *s in c.subviews.copy) {
        if (lb_menu(s)) lv = s;
        else if ([s isKindOfClass:objc_getClass("TFakeTagsMenuItemView")]) [s removeFromSuperview];   // SL had no Tags… (Get Info's Tags field does it)
    }
    if (!lv) return;
    NSTextField *t = [NSTextField labelWithString:@"Label:"];
    t.font = [NSFont fontWithName:@"LucidaGrande" size:14] ?: [NSFont menuFontOfSize:14];
    t.identifier = @"tps-label-title";
    [t sizeToFit];
    CGFloat th = NSHeight(t.frame);
    c.frame = NSMakeRect(NSMinX(c.frame), NSMinY(c.frame), 190, 37 + th);
    t.frame = NSMakeRect(19, c.isFlipped ? 0 : 37, NSWidth(t.frame), th);
    lv.frame = NSMakeRect(19, c.isFlipped ? 5 + th : 0, 152, 32);
    [c addSubview:t];
    lb_ink((NSControl *)lv);
}
static void lb_draw(NSActionCell *me, NSRect f, NSView *v) {
    static NSActionCell *a;                                // AppKit's own cell paints: Finder's overrides never see it
    if (!a) { a = [lb_kit() new]; ((void (*)(id, SEL, NSUInteger))objc_msgSend)(a, @selector(setImagePosition:), 5); }
    SEL is = NSSelectorFromString(@"_isSelectedPart:"), sp = NSSelectorFromString(@"_selectPart:"), dp = NSSelectorFromString(@"_deselectPart:");
    SEL dr = NSSelectorFromString(@"_drawPart:withFrame:"), bg = NSSelectorFromString(@"_drawBackgroundForPartRect:isPressedOrHovered:");
    NSInteger hov = ((NSInteger (*)(id, SEL))objc_msgSend)(me, @selector(hoveredPart));
    BOOL any = NO;
    a.controlView = nil;                                   // its setters may redisplay their control
    a.enabled = me.isEnabled;
    for (NSInteger p = 1; p < 8; p++) {
        BOOL s = ((BOOL (*)(id, SEL, NSInteger))objc_msgSend)(me, is, p);
        any |= s;
        ((void (*)(id, SEL, NSInteger))objc_msgSend)(a, s ? sp : dp, p);
    }
    ((void (*)(id, SEL, NSInteger))objc_msgSend)(a, NSSelectorFromString(@"setHoveredPart:"), hov);
    a.controlView = v;
    BOOL none = !any && me.isEnabled;                      // SL frames ⊠ when nothing selected carries a label (VM: disabled File menu, no frame)
    NSRect r = lb_part(a, 0, f);
    if (none || hov == 0) ((void (*)(id, SEL, NSRect, BOOL))objc_msgSend)(a, bg, r, !none);
    NSBezierPath *stop = [NSBezierPath bezierPath];        // SL's stop: 8 pt at +4 (0x69b76f), not AppKit's thin 16-pt one. Fitted to the VM
    CGFloat x0 = NSMinX(r) + 4, y0 = NSMinY(r) + 4, e = 1.15;   // gear capture (448,410): mean |d| 0.25; disabled alpha from the File menu's
    [stop moveToPoint:NSMakePoint(x0 + e, y0 + e)]; [stop lineToPoint:NSMakePoint(x0 + 8 - e, y0 + 8 - e)];
    [stop moveToPoint:NSMakePoint(x0 + e, y0 + 8 - e)]; [stop lineToPoint:NSMakePoint(x0 + 8 - e, y0 + e)];
    stop.lineWidth = 1.65; stop.lineCapStyle = NSLineCapStyleSquare;
    [[NSColor colorWithSRGBRed:0.2 green:0.2 blue:0.2 alpha:me.isEnabled ? 0.85 : 0.52] set];
    [stop stroke];
    for (NSInteger p = 1; p < 8; p++) ((void (*)(id, SEL, NSInteger, NSRect))objc_msgSend)(a, dr, p, f);
    NSString *name = hov > 0 && hov < 8 ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(a, NSSelectorFromString(@"_nameForLabelPart:"), hov) : nil;
    a.controlView = nil;
    if (!name.length) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *at = @{NSFontAttributeName: [NSFont fontWithName:@"LucidaGrande-Bold" size:11] ?: [NSFont boldSystemFontOfSize:11],
                         NSForegroundColorAttributeName: NSColor.grayColor, NSParagraphStyleAttributeName: ps};
    NSSize z = [name sizeWithAttributes:at];
    CGFloat x = MAX(NSMinX(f), NSMinX(f) + floor((NSMaxX(lb_part(a, 7, f)) - NSMinX(f) - z.width) / 2));
    [name drawInRect:NSMakeRect(x, v.isFlipped ? NSMinY(f) + 17 : NSMaxY(f) - 17 - z.height, NSWidth(f), ceil(z.height)) withAttributes:at];
}

static char kLbHad;                                        // the favourites the selection carries, as Finder validated them
@interface TPS_TLabelViewCell_labels : NSActionCell @end
@implementation TPS_TLabelViewCell_labels
- (NSRect)part:(NSInteger)p boundsWithFrame:(NSRect)f { return lb_menu(self.controlView) ? lb_part(self, p, f) : ZKOrig(NSRect, p, f); }
- (NSInteger)_partAtPoint:(NSPoint)pt inFrame:(NSRect)f {     // AppKit's: Finder's maps ⊠ to -1
    if (!lb_menu(self.controlView)) return ZKOrig(NSInteger, pt, f);
    return ((NSInteger (*)(id, SEL, NSPoint, NSRect))class_getMethodImplementation(lb_kit(), _cmd))(self, _cmd, pt, f);
}
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { if (lb_menu(v)) lb_draw(self, f, v); else ZKOrig(void, f, v); }
- (void)setSelectedFavoriteTags:(NSUInteger)m { ZKOrig(void, m); objc_setAssociatedObject(self, &kLbHad, @(m), OBJC_ASSOCIATION_RETAIN_NONATOMIC); }
@end
@interface TPS_TLabelViewForMenu_labels : NSControl @end
@implementation TPS_TLabelViewForMenu_labels
+ (id)labelViewForMenu:(id)m { NSView *c = ZKOrig(id, m); if ([c isKindOfClass:NSView.class]) lb_layout(c); return c; }
- (void)viewDidMoveToWindow {                             // "Label:" in its menu's size: SL's gear (pop-up) 13, menu-bar / context 14
    ZKOrig(void);
    NSFont *mf = self.enclosingMenuItem.menu.font;
    if (!mf) return;
    CGFloat sz = mf.pointSize < 13.5 ? 13 : 14;
    for (NSTextField *f in self.superview.subviews)
        if ([f.identifier isEqualToString:@"tps-label-title"] && f.font.pointSize != sz) f.font = [NSFont fontWithName:@"LucidaGrande" size:sz] ?: f.font;
}
- (void)setEnabled:(BOOL)e { ZKOrig(void, e); lb_ink(self); }
- (void)gumdropFavoriteTagChosenInMenu:(id)s {             // ⊠: Finder's own removal of each favourite (colour) the selection has, as its dots do
    if (((NSInteger (*)(id, SEL))objc_msgSend)(self, NSSelectorFromString(@"favoriteValue")) != 0) return ZKOrig(void, s);
    NSUInteger had = [objc_getAssociatedObject(self.cell, &kLbHad) unsignedIntegerValue];
    NSMenuItem *it = self.enclosingMenuItem;
    for (int p = 1; p < 8; p++) {
        if (!(had >> p & 1)) continue;
        SEL a = NSSelectorFromString([NSString stringWithFormat:@"cmdRemoveLabel%d:", p]);
        id t = it.target ?: [NSApp targetForAction:a to:nil from:self];
        [t tryToPerform:a with:s];
    }
    [it.menu cancelTracking];
}
@end

void labels_install(void) {
    Class cc = objc_getClass("TLabelViewCell"), mc = objc_getClass("TLabelViewForMenu");
    NSMutableString *miss = [NSMutableString string];      // ZKSwizzle adds a missing selector silently: each must exist on Finder's class first
    for (NSString *s in @[@"part:boundsWithFrame:", @"_partAtPoint:inFrame:", @"drawInteriorWithFrame:inView:", @"setSelectedFavoriteTags:"])
        if (!cc || !class_getInstanceMethod(cc, NSSelectorFromString(s))) [miss appendFormat:@" TLabelViewCell.%@", s];
    for (NSString *s in @[@"gumdropFavoriteTagChosenInMenu:", @"setEnabled:"])
        if (!mc || !class_getInstanceMethod(mc, NSSelectorFromString(s))) [miss appendFormat:@" TLabelViewForMenu.%@", s];
    if (!mc || !class_getClassMethod(mc, NSSelectorFromString(@"labelViewForMenu:"))) [miss appendString:@" +TLabelViewForMenu.labelViewForMenu:"];
    if (!lb_kit() || !class_getInstanceMethod(lb_kit(), NSSelectorFromString(@"_drawBackgroundForPartRect:isPressedOrHovered:"))) [miss appendString:@" NSLabelViewCell"];
    BOOL ok = !miss.length && ZKSwizzle(TPS_TLabelViewCell_labels, TLabelViewCell) && ZKSwizzle(TPS_TLabelViewForMenu_labels, TLabelViewForMenu);
    tps_logf([NSString stringWithFormat:@"install: labels %@%@", ok ? @"OK" : @"FAILED", miss.length ? [@" missing" stringByAppendingString:miss] : @""]);
}

#pragma mark - netauth

// SL's network password dialog, one NetAuthAgent AuthDialog in 10.6, on both of Sequoia's: NetAuthAgent's AuthDialogController
// (Finder's Connect to Server sign-in) and Screen Sharing's in-process SSConnectionAuthenticationVNCViewController. SL's 430-pt
// panel, Lucida 13, its push/radio/checkbox art and square fields (infofield + connect-field-focus, as Connect to Server), rows
// at the VM's baselines; each process keeps its own controls, actions and strings (Screen Sharing's reworded from NetAuthAgent's).
static char kNAKey;                                                    // cell: push / check / radio / field
static BOOL na_on;
static NSString *na_kind(NSCell *c) { return na_on ? objc_getAssociatedObject(c, &kNAKey) : nil; }
static void na_mark(NSControl *c, NSString *k) { objc_setAssociatedObject(c.cell, &kNAKey, k, OBJC_ASSOCIATION_RETAIN_NONATOMIC); c.needsLayout = YES; c.needsDisplay = YES; }
static id na_ivar(id o, const char *n, Class k) { id v = cts_ivar(o, n); return [v isKindOfClass:k] ? v : nil; }
static NSString *na_str(NSString *key, NSString *table, NSString *fallback) {          // NetAuthAgent's own (localized) SL wording
    static NSBundle *b;
    if (!b) b = [NSBundle bundleWithPath:@"/System/Library/CoreServices/NetAuthAgent.app"];
    NSString *s = [b localizedStringForKey:key value:@"" table:table];
    return s.length && ![s isEqualToString:key] ? s : fallback;
}
static BOOL na_af;                                                     // -[NSTextField _setPasswordAutofillEnabled:], checked at install
static void na_noautofill(NSTextField *f) { if (na_af) ((void (*)(id, SEL, BOOL))objc_msgSend)(f, sel_registerName("_setPasswordAutofillEnabled:"), NO); }   // AppKit's per-field gate on the Passwords… bubble (SL had none)
static CGFloat na_tw(NSString *s) { return ceil([s sizeWithAttributes:@{NSFontAttributeName: iw_lucida(13, NO)}].width); }

// SL's regular checkbox / radio (CoreUI 18x18, same states): title Lucida 13, 20 in, baseline 14 under the art's top
static void na_toggle(NSString *pre, BOOL on, BOOL en, BOOL hi, BOOL key, NSString *title, NSRect f, NSView *v) {
    NSString *st = !en ? (on ? @"on-disabled" : @"off-disabled") : hi ? (on ? @"on-pressed" : @"off-pressed") : on ? (key ? @"on" : @"on-inactive") : @"off";
    NSRect art = cts_r(v, 0, 0, 0, 18, 18);
    iw_art([NSString stringWithFormat:@"%@-regular-%@", pre, st], art, 1);
    NSDictionary *at = @{NSFontAttributeName: iw_lucida(13, NO), NSForegroundColorAttributeName: en ? NSColor.blackColor : iw_gray(128)};
    [title drawWithRect:NSMakeRect(20, v.isFlipped ? 14 : NSHeight(v.bounds) - 14, NSWidth(f) - 20, 0) options:0 attributes:at context:nil];
}
static BOOL na_draw(NSButtonCell *c, NSView *v) {
    NSString *k = na_kind(c);
    if (!k) return NO;
    BOOL en = c.isEnabled, key = iw_active(v.window), on = c.state == NSControlStateValueOn;
    if ([k isEqualToString:@"push"]) {                                 // the default's blue only on the key window (VM); AppKit blanks its \r off-key
        BOOL def = [c.keyEquivalent isEqualToString:@"\r"] || v.window.defaultButtonCell == c;
        iw_three(iw_push_art(c, key && def, key), cts_r(v, 0, 0, 0, NSWidth(v.bounds), 32), 20, 20);
        iw_push_title(c.title, v.bounds, v.isFlipped, en);
    } else na_toggle([k isEqualToString:@"radio"] ? @"radio" : @"checkbox", on, en, en && c.isHighlighted, key, c.title, v.bounds, v);
    return YES;
}
@interface TPS_NSButtonCell_na : NSButtonCell @end
@implementation TPS_NSButtonCell_na
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return na_kind(self) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return na_kind(self) ? YES : ZKOrig(BOOL); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { if (!na_draw(self, v)) ZKOrig(void, f, v); }
@end
@interface TPS_NSButton_na : NSButton @end
@implementation TPS_NSButton_na
- (BOOL)wantsUpdateLayer { return na_kind(self.cell) ? NO : ZKOrig(BOOL); }
@end
// fields: SL's square bezel, its blue ring while editing on the key window; the control sits 3 out on every side for the ring
@interface TPS_NSTextFieldCell_na : NSTextFieldCell @end
@implementation TPS_NSTextFieldCell_na
- (NSRect)drawingRectForBounds:(NSRect)b { return na_kind(self) ? NSOffsetRect(ZKOrig(NSRect, NSInsetRect(b, 3, 3)), -1, 0) : ZKOrig(NSRect, b); }   // SL's text 4 in
- (BOOL)_needRedrawOnWindowChangedKeyState { return na_kind(self) ? YES : ZKOrig(BOOL); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!na_kind(self)) return ZKOrig(void, f, v);
    NSText *ed = ((NSControl *)v).currentEditor;
    if (ed && iw_active(v.window) && v.window.firstResponder == ed) cto_nine(@"connect-field-focus", f, v, 6, 6, 6, 5);
    else cto_nine(@"infofield", NSInsetRect(f, 3, 3), v, 2, 2, 3, 2);
    [self drawInteriorWithFrame:f inView:v];
}
- (void)editWithFrame:(NSRect)f inView:(NSView *)v editor:(NSText *)t delegate:(id)d event:(NSEvent *)e { ZKOrig(void, f, v, t, d, e); if (na_kind(self)) v.needsDisplay = YES; }
- (void)selectWithFrame:(NSRect)f inView:(NSView *)v editor:(NSText *)t delegate:(id)d start:(NSInteger)s length:(NSInteger)l { ZKOrig(void, f, v, t, d, s, l); if (na_kind(self)) v.needsDisplay = YES; }
- (void)endEditing:(NSText *)t { ZKOrig(void, t); if (na_kind(self)) self.controlView.needsDisplay = YES; }
@end
@interface TPS_NSTextField_na : NSTextField @end
@implementation TPS_NSTextField_na
- (BOOL)wantsUpdateLayer { return na_kind(self.cell) ? NO : ZKOrig(BOOL); }
@end

// SL's rows, top-left, from the VM (baselines where the ink sits): message 96 in, first baseline 34, 17 a line; radios at 178,
// 24 under its last baseline, 20 apart, "Connect as:" a point above the first; fields 180..410 x 22, the first 28 under the text
// (32 under the last radio), 32 apart, labels' ink ending at 171, baseline 17 under the field's top; the checkbox 107 in, 36 under
// the last field; buttons 32 under it (30 under the last radio), Connect 14 off the right, Cancel against it, pills 82; 12 below
static const CGFloat kNAW = 430;
static NSRect na_place(NSView *v, NSView *root, CGFloat x, CGFloat y, CGFloat w, CGFloat h) { NSRect r = cts_r(root, 0, x, y, w, h); cts_put(v, r); return r; }
static void na_at(NSTextField *t, NSView *root, CGFloat x, CGFloat base, CGFloat w) {   // its first baseline on SL's
    CGFloat h = ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, w, CGFLOAT_MAX)].height);
    na_place(t, root, x, 0, w, h);
    na_place(t, root, x, round(base - t.firstBaselineOffsetFromTop), w, h);
}
static void na_label(NSTextField *t, NSView *root, CGFloat right, CGFloat base) {   // right-aligned, ink ending at SL's
    t.font = iw_lucida(13, NO); t.textColor = NSColor.blackColor; t.alignment = NSTextAlignmentRight;
    CGFloat w = ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, CGFLOAT_MAX, CGFLOAT_MAX)].width);
    na_at(t, root, right - w, base, w);
}
static CGFloat na_msg(NSTextField *t, NSView *root, CGFloat x, CGFloat base, CGFloat w) {   // -> its last baseline
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.minimumLineHeight = p.maximumLineHeight = 17;                     // SL's line, not Sequoia's 16
    t.attributedStringValue = [[NSAttributedString alloc] initWithString:t.stringValue attributes:@{NSFontAttributeName: iw_lucida(13, NO), NSForegroundColorAttributeName: NSColor.blackColor, NSParagraphStyleAttributeName: p}];
    na_at(t, root, x, base, w);
    return base + round(NSHeight(t.frame) - t.firstBaselineOffsetFromTop - t.lastBaselineOffsetFromBottom);
}
static void na_field(NSTextField *f, NSView *root, CGFloat top) { f.font = iw_lucida(13, NO); f.focusRingType = NSFocusRingTypeNone; na_mark(f, @"field"); na_place(f, root, 177, top - 3, 236, 28); }
static void na_toggle_put(NSButton *b, NSView *root, CGFloat x, CGFloat top, NSString *k) { na_mark(b, k); na_place(b, root, x, top, 24 + na_tw(b.title), 18); }
static CGFloat na_push_w(NSButton *b) { return MAX(92, na_tw(b.title) + 40); }
// rows present (each may be nil/hidden) -> content height; places everything
static CGFloat na_rows(NSView *root, NSImageView *icon, NSTextField *msg, NSTextField *as, NSArray<NSButton *> *radios, NSArray<NSTextField *> *labels,
                       NSArray<NSTextField *> *fields, NSButton *check, NSButton *cancel, NSButton *ok, NSButton *extra, NSView *spin, NSView *busy) {
    __block CGFloat H = 0;
    void (^pass)(BOOL) = ^(BOOL place) {                               // twice: heights first (cts_r reads the root's), then frames
        if (place) [root setFrameSize:NSMakeSize(kNAW, H)];
        if (icon) na_place(icon, root, 20, 19, 64, 64);
        CGFloat last = na_msg(msg, root, 96, 34, 314), y = last + 28, radio = -1;
        for (NSUInteger i = 0; i < radios.count; i++) { radio = last + 24 + 20 * i; na_toggle_put(radios[i], root, 178, radio, @"radio"); }
        if (radios.count && as) na_label(as, root, 175, last + 24 + 13);
        if (radio >= 0) y = radio + 32;
        CGFloat field = -1;
        for (NSUInteger i = 0; i < fields.count; i++) { field = y; na_field(fields[i], root, y); na_label(labels[i], root, 175, y + 17); y += 32; }
        CGFloat buttons = field >= 0 ? field + 42 : radio >= 0 ? radio + 30 : last + 28;
        if (check) { CGFloat c = field >= 0 ? field + 36 : radio >= 0 ? radio + 32 : last + 28; na_toggle_put(check, root, 108, c, @"check"); buttons = c + 32; }
        CGFloat wo = na_push_w(ok), wc = na_push_w(cancel);
        na_mark(ok, @"push"); na_mark(cancel, @"push");
        na_place(ok, root, kNAW - 14 - wo, buttons, wo, 32);
        na_place(cancel, root, kNAW - 14 - wo - wc, buttons, wc, 32);
        if (extra) { na_mark(extra, @"push"); na_place(extra, root, 14, buttons, na_push_w(extra), 32); }
        if (spin) na_place(spin, root, kNAW - 14 - wo - wc - 16, buttons + 7, 16, 16);
        if (busy) na_place(busy, root, kNAW - 14 - wo - wc - 20 - NSWidth(busy.frame), buttons + 9, NSWidth(busy.frame), NSHeight(busy.frame));
        H = MAX(buttons + 44, 20 + 64 + 20);
    };
    pass(NO); pass(YES);
    return H;
}
static NSImage *na_icns(NSString *name) {                              // its classic reps (it32/il32/is32) as Generic RGB, as SL's IconServices drew them
    NSImage *src = [[NSImage alloc] initWithContentsOfFile:[st_art_dir() stringByAppendingPathComponent:name]], *img = [[NSImage alloc] initWithSize:NSMakeSize(128, 128)];
    for (NSImageRep *r in src.representations)
        if ([r isKindOfClass:NSBitmapImageRep.class] && r.pixelsWide <= 128) { NSBitmapImageRep *g = [(NSBitmapImageRep *)r bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.genericRGBColorSpace]; if (g) [img addRepresentation:g]; }
    return img.representations.count ? img : src;
}
static BOOL na_art(void) {
    for (NSString *n in @[@"connect-push-clear", @"connect-push-blue", @"connect-push-bluepressed", @"connect-push-disabled", @"connect-field-focus", @"infofield",
                          @"checkbox-regular-off", @"checkbox-regular-on", @"radio-regular-off", @"radio-regular-on", @"radio-regular-on-inactive"])
        if (![TPSCarousel pixelArt:n]) return NO;
    return YES;
}
static void na_window(NSWindow *w) {                                   // SL's opaque #ededed panel under the art, no lights (SL's had none)
    if (!w) return;
    w.backgroundColor = iw_gray(237);
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    for (NSWindowButton b = NSWindowCloseButton; b <= NSWindowZoomButton; b++) [w standardWindowButton:b].hidden = YES;
    for (NSView *v in w.contentView.superview.subviews) if ([v isKindOfClass:NSVisualEffectView.class]) v.hidden = YES;
}
@interface TPSNAHost : NSView @end                                     // rides in Screen Sharing's view: its window, once it has one
@implementation TPSNAHost
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow { na_window(self.window); }
@end

// NetAuthAgent: its rows come and go (Guest hides name, password, keychain; options hide more), and each change lands in
// -_updateConstraints: Sequoia's constraint chain is replaced by SL's frames there, the window's top kept as SL's was
static BOOL na_auth_layout(id ctl) {
    static Class k;
    if (!k) k = objc_getClass("AuthDialogController");
    if (!na_on || object_getClass(ctl) != k) return NO;
    NSWindow *w = na_ivar(ctl, "mMainWindow", NSWindow.class);
    NSView *root = w.contentView;
    NSImageView *icon = na_ivar(ctl, "mIconView", NSImageView.class);
    NSTextField *msg = na_ivar(ctl, "mMessageTextField", NSTextField.class), *as = na_ivar(ctl, "mConnectTextField", NSTextField.class);
    NSTextField *nameL = na_ivar(ctl, "mNameStaticTextField", NSTextField.class), *name = na_ivar(ctl, "mNameEntryTextField", NSTextField.class);
    NSTextField *passL = na_ivar(ctl, "mPasswordStaticTextField", NSTextField.class), *pass = na_ivar(ctl, "mPasswordEntrySecureTextField", NSSecureTextField.class);
    NSButton *guest = na_ivar(ctl, "mGuestRadioButton", NSButton.class), *user = na_ivar(ctl, "mRegisteredUserRadioButton", NSButton.class);
    NSButton *apple = na_ivar(ctl, "mAppleIDRadioButton", NSButton.class), *remember = na_ivar(ctl, "mRememberPasswordButton", NSButton.class);
    NSButton *change = na_ivar(ctl, "mChangePasswordButton", NSButton.class), *cancel = na_ivar(ctl, "mCancelButton", NSButton.class), *ok = na_ivar(ctl, "mOKButton", NSButton.class);
    NSView *appleL = na_ivar(ctl, "mAppleIDStaticTextField", NSTextField.class), *applePop = na_ivar(ctl, "mAppleIDPopupButton", NSPopUpButton.class);
    NSView *spin = na_ivar(ctl, "mProgressIndicator", NSProgressIndicator.class);
    static char kDone;
    BOOL ours = objc_getAssociatedObject(w, &kDone) != nil;
    if (!root || !icon || !msg || !as || !nameL || !name || !passL || !pass || !guest || !user || !apple || !remember || !change || !cancel || !ok || !appleL || !applePop || !spin
        || !apple.hidden || !applePop.hidden || !appleL.hidden || !na_art()) {          // the Apple Account row is Sequoia's alone: that dialog stays stock
        if (!ours) tps_log("netauth: AuthDialog left stock");
        return NO;
    }
    if (!ours) {
        objc_setAssociatedObject(w, &kDone, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        na_window(w);
        na_noautofill(name); na_noautofill(pass);
        if ([as.stringValue isEqualToString:@"Connect As:"]) as.stringValue = @"Connect as:";   // SL's case
        int type = 0; Ivar t = class_getInstanceVariable(k, "mAuthType");
        if (t && !strcmp(ivar_getTypeEncoding(t), "i")) type = *(int *)((char *)(__bridge void *)ctl + ivar_getOffset(t));
        NSDictionary *o = na_ivar(ctl, "mOptions", NSDictionary.class);
        NSImage *sl = type == 1 && !o[@"SuggestedIcon"] ? na_icns(@"doc-CoreTypes-GenericFileServerIcon.icns") : nil;   // a file server: SL's
        if (sl) icon.image = sl;
        tps_logf([NSString stringWithFormat:@"netauth: AuthDialog restyled (type %d%@)", type, sl ? @", SL server icon" : @""]);
    }
    [NSLayoutConstraint deactivateConstraints:root.constraints];
    CGFloat chrome = NSHeight(w.frame) - NSHeight(root.frame);          // TPS's 22-pt bar: not what frameRectForContentRect: answers
    NSMutableArray *radios = [NSMutableArray array], *labels = [NSMutableArray array], *fields = [NSMutableArray array];
    if (!guest.hidden) [radios addObject:guest];
    if (!user.hidden) [radios addObject:user];
    if (!name.hidden) { [labels addObject:nameL]; [fields addObject:name]; }
    if (!pass.hidden) { [labels addObject:passL]; [fields addObject:pass]; }
    CGFloat H = na_rows(root, icon, msg, as.hidden ? nil : as, radios, labels, fields, remember.hidden ? nil : remember, cancel, ok, change.hidden ? nil : change, spin, nil);
    NSRect fr = w.frame, nf = NSMakeRect(NSMinX(fr), NSMaxY(fr) - H - chrome, kNAW, H + chrome);
    if (!NSEqualRects(nf, fr)) [w setFrame:nf display:w.isVisible];
    [root setFrameSize:NSMakeSize(kNAW, H)];
    return YES;
}
@interface TPS_AuthDialogController : NSObject @end
@implementation TPS_AuthDialogController
- (void)_updateConstraints { if (!na_auth_layout(self)) ZKOrig(void); }
+ (id)imageForAuthType:(int)t withSuggestedIcon:(id)s {                // a file server's, SL's (its error alerts take this one too)
    NSImage *sl = na_on && t == 1 && !s ? na_icns(@"doc-CoreTypes-GenericFileServerIcon.icns") : nil;
    return sl.isValid ? sl : ZKOrig(id, t, s);
}
@end

// Screen Sharing: its VNC password prompt is SL's password-only AuthDialog, reworded as NetAuthAgent words it ("Enter your
// password to share the screen of", Connect, Remember this password in my keychain); Connect is the default, as SL's was
static void na_ss_layout(NSViewController *vc, NSString *host) {
    static Class k;
    if (!k) k = objc_getClass("SSConnectionAuthenticationVNCViewController");
    if (!na_on || object_getClass(vc) != k || !vc.isViewLoaded) return;
    NSView *root = vc.view;
    NSTextField *msg = na_ivar(vc, "mHostNameLabel", NSTextField.class), *passL = na_ivar(vc, "mPasswordLabel", NSTextField.class);
    NSTextField *pass = na_ivar(vc, "mPasswordField", NSSecureTextField.class), *busy = na_ivar(vc, "mConnectingText", NSTextField.class);
    NSButton *remember = na_ivar(vc, "mSaveToKeychainCheckbox", NSButton.class), *ok = na_ivar(vc, "mConnectButton", NSButton.class), *cancel = nil;
    NSView *spin = na_ivar(vc, "mConnectingProgressSpinner", NSProgressIndicator.class);
    NSImageView *icon = nil;
    for (NSView *v in root.subviews) {
        if ([v isKindOfClass:NSImageView.class]) icon = (NSImageView *)v;
        if ([v isKindOfClass:NSButton.class] && ((NSButton *)v).action == sel_registerName("cancelClicked:")) cancel = (NSButton *)v;
    }
    if (!msg || !passL || !pass || !busy || !remember || !ok || !cancel || !spin || !icon || !na_art() || ![host isKindOfClass:NSString.class]) { tps_log("netauth: Screen Sharing prompt left stock"); return; }
    na_noautofill(pass);
    NSString *fmt = na_str(@"SS_MSG_PASS", @"Localizable", @"Enter your password to share the screen of “%@”.");
    if ([fmt componentsSeparatedByString:@"%@"].count != 2 || [[fmt stringByReplacingOccurrencesOfString:@"%@" withString:@""] containsString:@"%"]) fmt = @"Enter your password to share the screen of “%@”.";
    msg.stringValue = [NSString stringWithFormat:fmt, host];
    ok.title = na_str(@"CONNECT", @"Localizable", @"Connect");
    ok.keyEquivalent = @"\r";
    remember.title = na_str(@"600268.title", @"AuthDialog", @"Remember this password in my keychain");
    NSImage *sl = na_icns(@"app-screensharing.icns");                   // SL's Screen Sharing icon (liaison.icns)
    if (sl) icon.image = sl;
    [NSLayoutConstraint deactivateConstraints:root.constraints];
    CGFloat H = na_rows(root, icon, msg, nil, @[], @[passL], @[pass], remember, cancel, ok, nil, spin, busy);
    static char kSize;
    [NSLayoutConstraint deactivateConstraints:objc_getAssociatedObject(vc, &kSize) ?: @[]];
    NSArray *size = @[[root.widthAnchor constraintEqualToConstant:kNAW], [root.heightAnchor constraintEqualToConstant:H]];   // the window fits its view
    [NSLayoutConstraint activateConstraints:size];
    objc_setAssociatedObject(vc, &kSize, size, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BOOL host_view = NO;
    for (NSView *v in root.subviews) if ([v isKindOfClass:TPSNAHost.class]) host_view = YES;
    if (!host_view) [root addSubview:[[TPSNAHost alloc] initWithFrame:NSZeroRect]];
    na_window(root.window);
    tps_log("netauth: Screen Sharing prompt restyled");
}
@interface TPS_SSConnectionAuthenticationViewController : NSViewController @end
@implementation TPS_SSConnectionAuthenticationViewController
- (void)setHostName:(id)h isVNC:(BOOL)vnc { ZKOrig(void, h, vnc); na_ss_layout(self, h); }
@end

void netauth_install(void) {                                           // NetAuthAgent and Screen Sharing only (TenPointSix.m)
    struct { const char *cls, *sel, *enc; } need[] = {
        {"AuthDialogController", "_updateConstraints", "v16@0:8"}, {"+AuthDialogController", "imageForAuthType:withSuggestedIcon:", "@28@0:8i16@20"},
        {"SSConnectionAuthenticationViewController", "setHostName:isVNC:", "v28@0:8@16B24"},
        {"NSButtonCell", "_wantsSeparatedContentSubviewsInView:", "B24@0:8@16"}, {"NSButtonCell", "_needRedrawOnWindowChangedKeyState", "B16@0:8"},
        {"NSTextFieldCell", "_needRedrawOnWindowChangedKeyState", "B16@0:8"}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: netauth"];
    BOOL enc = YES, auth = YES, ss = NO;
    for (size_t i = 0; i < sizeof need / sizeof *need; i++) {
        BOOL meta = need[i].cls[0] == '+';
        Class c = objc_getClass(need[i].cls + meta);
        Method x = !c ? NULL : meta ? class_getClassMethod(c, sel_registerName(need[i].sel)) : class_getInstanceMethod(c, sel_registerName(need[i].sel));
        if (!c && i < 3) { if (i < 2) auth = NO; continue; }           // the other process's class
        BOOL ok = x && !strcmp(method_getTypeEncoding(x), need[i].enc);
        if (!ok) [m appendFormat:@" %s.%s '%s'", need[i].cls, need[i].sel, x ? method_getTypeEncoding(x) : "missing"];
        if (i < 2) auth &= ok; else if (i == 2) ss = ok; else enc &= ok;
    }
    if (!auth && !ss) { tps_logf([m stringByAppendingString:@" no dialog class here (NetAuthSysAgent shares the bundle id)"]); return; }
    BOOL cells = enc && ZKSwizzle(TPS_NSButtonCell_na, NSButtonCell) && ZKSwizzle(TPS_NSButton_na, NSButton) && ZKSwizzle(TPS_NSTextFieldCell_na, NSTextFieldCell) && ZKSwizzle(TPS_NSTextField_na, NSTextField);
    auth = cells && auth && ZKSwizzle(TPS_AuthDialogController, AuthDialogController);
    ss = cells && ss && ZKSwizzle(TPS_SSConnectionAuthenticationViewController, SSConnectionAuthenticationViewController);
    na_on = auth || ss;
    BOOL alerts = na_on && al_app_install();                           // every NSAlert here: SL's (al_*), on these cells
    Method af = class_getInstanceMethod(NSTextField.class, sel_registerName("_setPasswordAutofillEnabled:"));
    na_af = af && !strcmp(method_getTypeEncoding(af), "v20@0:8B16");
    [m appendFormat:@" cells %@ AuthDialogController %@ SSConnectionAuthenticationViewController %@ autofill-off %@ alerts %@", cells ? @"OK" : @"FAILED", auth ? @"OK" : @"-", ss ? @"OK" : @"-", na_af ? @"OK" : @"FAILED", alerts ? @"OK" : @"FAILED"];
    tps_logf(m);
}

#pragma mark - aboutmac

// SL's About This Mac (loginwindow's AboutThisMac.nib + VM pixels), in System Information's About window: SL's art and
// layout, this Mac's own values. Content 307 x 363, flipped; positions are the VM's, baselines where the ink sits.
static const CGFloat kAboutW = 307, kAboutH = 363, kBar = 16;      // SL's utility window: a 16-px bar over the content

static NSString *am_sysctl(const char *name) {
    size_t n = 0;
    if (sysctlbyname(name, NULL, &n, NULL, 0) || !n) return nil;
    char *b = malloc(n);
    NSString *s = sysctlbyname(name, b, &n, NULL, 0) ? nil : @(b);
    free(b);
    return s;
}
static NSString *am_serial(void) {
    io_service_t e = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"));
    if (!e) return nil;
    NSString *s = CFBridgingRelease(IORegistryEntryCreateCFProperty(e, CFSTR("IOPlatformSerialNumber"), kCFAllocatorDefault, 0));
    IOObjectRelease(e);
    return s;
}

@interface TPSAboutView : NSView
@property (weak) id controller;
@property int versionMode;                                       // SL: a click on the version shows the build, then the serial
@property int pressed;                                           // 1 Software Update, 2 More Info, 4 close
@property BOOL hover;                                            // the pointer over the lights
@property int keyState;                                          // 0 the window's, 1 key, 2 not (harness)
@end
@implementation TPSAboutView
- (BOOL)isFlipped { return YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(kAboutW, kBar + kAboutH); }
- (BOOL)isKey { return self.keyState ? self.keyState == 1 : self.window.isKeyWindow; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (NSString *)versionLine {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    NSString *ver = v.patchVersion ? [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion]
                                   : [NSString stringWithFormat:@"%ld.%ld", (long)v.majorVersion, (long)v.minorVersion];
    NSString *build = am_sysctl("kern.osversion"), *serial = am_serial();
    if (self.versionMode == 1 && build) return [@"Build " stringByAppendingString:build];
    if (self.versionMode == 2 && serial) return serial;
    return [@"Version " stringByAppendingString:ver];
}
static void am_text(NSString *s, NSFont *f, NSColor *c, CGFloat x, CGFloat baseline, int align) {   // align -1 right of x, 0 centred on x, 1 from x
    if (!s.length || !f) return;
    NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: c};
    CGFloat w = [s sizeWithAttributes:a].width;
    [s drawAtPoint:NSMakePoint(align < 0 ? x - w : align == 0 ? round(x - w / 2) : x, baseline - f.ascender) withAttributes:a];
}
static NSRect am_button(int which) { return NSMakeRect(88, which == 1 ? 170 : 288, 131, 23); }   // SL's pill with its shadow
static NSRect am_lights(void) { return NSMakeRect(5, 1, 49, 14); }
// SL's utility bar (VM, key / not key): a highlight row, a 14-row ramp, a dark bottom line; its lights (ArtFile utilwin)
static const uint8_t kBarKey[16] = {226, 206, 204, 202, 199, 196, 192, 189, 186, 183, 179, 176, 173, 170, 168, 81};
static const uint8_t kBarIdle[16] = {244, 237, 236, 234, 232, 231, 229, 228, 226, 224, 223, 221, 219, 218, 217, 153};
- (void)drawBar {
    BOOL key = self.isKey;
    for (int y = 0; y < 16; y++) { CGFloat g = (key ? kBarKey : kBarIdle)[y] / 255.0; [[NSColor colorWithSRGBRed:g green:g blue:g alpha:1] set]; NSRectFill(NSMakeRect(0, y, kAboutW, 1)); }
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    NSString *close = self.pressed == 4 ? @"utl-close-pressed" : self.hover ? @"utl-close-rollover" : key ? @"utl-close" : @"utl-close-nokey";
    NSArray *lights = @[close, @"utl-min-disabled", @"utl-zoom-disabled"];
    for (NSUInteger i = 0; i < 3; i++)
        [[TPSCarousel pixelArt:lights[i]] drawInRect:NSMakeRect(NSMinX(am_lights()) + 18 * i, NSMinY(am_lights()), 13, 14) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    am_text(@"About This Mac", [NSFont fontWithName:@"LucidaGrande" size:11], key ? NSColor.blackColor : [NSColor colorWithWhite:94 / 255.0 alpha:1], kAboutW / 2, 11, 0);
}
- (void)drawRect:(NSRect)r {
    [self drawBar];
    NSAffineTransform *t = [NSAffineTransform transform]; [t translateXBy:0 yBy:kBar]; [t concat];
    [[NSColor colorWithSRGBRed:237 / 255.0 green:237 / 255.0 blue:237 / 255.0 alpha:1] set];
    NSRectFill(NSMakeRect(0, 0, kAboutW, kAboutH));
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [[TPSCarousel pixelArt:@"about-macosx"] drawInRect:NSMakeRect(47, 29, 214, 124) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    NSFont *f10 = [NSFont fontWithName:@"LucidaGrande" size:10], *f11 = [NSFont fontWithName:@"LucidaGrande" size:11];
    NSFont *f12 = [NSFont fontWithName:@"LucidaGrande" size:12], *b11 = [NSFont fontWithName:@"LucidaGrande-Bold" size:11];
    am_text(self.versionLine, f12, [NSColor colorWithWhite:128 / 255.0 alpha:1], kAboutW / 2, 159, 0);
    NSImage *pill = [TPSCarousel pixelArt:@"about-push"];
    for (int b = 1; b <= 2; b++) {
        NSRect p = am_button(b);
        CGFloat W = pill.size.width, H = pill.size.height, L = 20, R = 21;
        [pill drawInRect:NSMakeRect(NSMinX(p), NSMinY(p), L, H) fromRect:NSMakeRect(0, 0, L, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
        [pill drawInRect:NSMakeRect(NSMinX(p) + L, NSMinY(p), NSWidth(p) - L - R, H) fromRect:NSMakeRect(L, 0, 1, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
        [pill drawInRect:NSMakeRect(NSMaxX(p) - R, NSMinY(p), R, H) fromRect:NSMakeRect(W - R, 0, R, H) operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
        if (self.pressed == b) { [[NSColor colorWithWhite:0 alpha:0.18] set]; NSRectFillUsingOperation(NSInsetRect(p, 4, 3), NSCompositingOperationSourceAtop); }
        am_text(b == 1 ? @"Software Update..." : @"More Info...", f11, NSColor.blackColor, 153, NSMinY(p) + 14, 0);
    }
    unsigned long long mem = 0; size_t n = sizeof mem; sysctlbyname("hw.memsize", &mem, &n, NULL, 0);
    NSString *disk = nil; [[NSURL fileURLWithPath:@"/"] getResourceValue:&disk forKey:NSURLVolumeLocalizedNameKey error:nil];
    NSArray *rows = @[@[@"Processor", am_sysctl("machdep.cpu.brand_string") ?: @"—"],
                      @[@"Memory", [NSString stringWithFormat:@"%llu GB RAM", mem >> 30]],
                      @[@"Startup Disk", disk ?: @"—"]];
    for (NSUInteger i = 0; i < rows.count; i++) {
        am_text(rows[i][0], b11, NSColor.blackColor, 113, 219 + 28 * i, -1);
        am_text(rows[i][1], f11, NSColor.blackColor, 123, 219 + 28 * i, 1);
    }
    NSInteger year = [NSCalendar.currentCalendar component:NSCalendarUnitYear fromDate:NSDate.date];
    NSColor *legal = [NSColor colorWithWhite:98 / 255.0 alpha:1];
    am_text([NSString stringWithFormat:@"TM and © 1983–%ld Apple Inc.", (long)year], f10, legal, kAboutW / 2, 333, 0);
    am_text(@"All Rights Reserved.", f10, legal, kAboutW / 2, 346, 0);
}
- (int)hit:(NSEvent *)e {                                                  // 1, 2 buttons, 3 version, 4 close, 5 the bar
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (p.y < kBar) return NSPointInRect(p, NSMakeRect(NSMinX(am_lights()), NSMinY(am_lights()), 13, 14)) ? 4 : 5;
    p.y -= kBar;
    for (int b = 1; b <= 2; b++) if (NSPointInRect(p, NSInsetRect(am_button(b), 3, 2))) return b;
    return NSPointInRect(p, NSMakeRect(20, 147, 267, 16)) ? 3 : 0;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:am_lights() options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { self.hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { self.hover = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)e {
    int h = [self hit:e];
    if (h == 5) { [self.window performWindowDragWithEvent:e]; return; }
    if (h == 3) { self.versionMode = (self.versionMode + 1) % 3; self.needsDisplay = YES; return; }
    if (!h) return;
    self.pressed = h; self.needsDisplay = YES;
    for (NSEvent *ev = e; ev.type != NSEventTypeLeftMouseUp; ) {           // a button tracks the pointer, as SL's does
        ev = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        int now = [self hit:ev] == h ? h : 0;
        if (now != self.pressed) { self.pressed = now; self.needsDisplay = YES; }
        if (ev.type == NSEventTypeLeftMouseUp) break;
    }
    BOOL fire = self.pressed == h;
    self.pressed = 0; self.needsDisplay = YES;
    if (!fire) return;
    if (h == 4) [self.window close];
    else if (h == 1) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Software-Update-Settings.extension"]];
    else if ([self.controller respondsToSelector:NSSelectorFromString(@"moreInfoAction:")])
        ((void (*)(id, SEL, id))objc_msgSend)(self.controller, NSSelectorFromString(@"moreInfoAction:"), self);
}
- (void)tps_window {                                                     // SL's utility window: our bar, square corners, the shadow
    NSWindow *w = self.window;
    if (!w) return;
    if (w.styleMask != NSWindowStyleMaskBorderless) w.styleMask = NSWindowStyleMaskBorderless;
    w.hasShadow = YES; w.title = @"About This Mac";
    w.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    if (!NSEqualSizes(w.contentView.frame.size, NSMakeSize(kAboutW, kBar + kAboutH))) [w setContentSize:NSMakeSize(kAboutW, kBar + kAboutH)];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSString *k in @[NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification]) {
        [nc removeObserver:self name:k object:nil];
        [nc addObserver:self selector:@selector(tps_key:) name:k object:w];
    }
}
- (void)tps_key:(NSNotification *)n { self.needsDisplay = YES; }
- (void)viewDidMoveToWindow {
    [self tps_window];
    dispatch_async(dispatch_get_main_queue(), ^{ [self tps_window]; });   // again after the window's own setup
}
@end

static BOOL am_ours(NSWindow *w) { return [w.contentView isKindOfClass:TPSAboutView.class]; }
@interface TPS_NSWindow_about : NSWindow @end                           // borderless, yet key and closable like SL's panel
@implementation TPS_NSWindow_about
- (BOOL)canBecomeKeyWindow { return am_ours(self) || ZKOrig(BOOL); }
- (BOOL)canBecomeMainWindow { return am_ours(self) || ZKOrig(BOOL); }
- (void)performClose:(id)s { if (am_ours(self)) [self close]; else ZKOrig(void, s); }
@end

@interface TPS_SPAboutViewController : NSViewController @end
@implementation TPS_SPAboutViewController
- (void)loadView {
    ZKOrig(void);
    TPSAboutView *v = [[TPSAboutView alloc] initWithFrame:NSMakeRect(0, 0, kAboutW, kBar + kAboutH)];
    v.controller = self;
    [v.widthAnchor constraintEqualToConstant:kAboutW].active = YES;
    [v.heightAnchor constraintEqualToConstant:kBar + kAboutH].active = YES;
    self.view = v;
}
@end

void aboutmac_install(void) {
    if (objc_getClass("SPAboutViewController")) ZKSwizzle(TPS_SPAboutViewController, SPAboutViewController) && ZKSwizzle(TPS_NSWindow_about, NSWindow);
}

#pragma mark - stacks

// SL's stacks are dark. Sequoia picks the stack look from one flag, darkDock (-[DockGlobals darkDock],
// -[Environment darkDock]): grid backdrop material 8 vs 2 + darkMode, title, names, hover, go-back button, fan pills.
// It answers YES while a stack method runs; the bar keeps the system look. On top: SL's panel art, scroll bar, Lucida.
static __thread int st_depth;

#pragma mark - SL art (Dock.app Resources: stackbackground-*, ecsbl_*), 1x

static CGImageRef st_png(NSString *name) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary new];
    id hit = cache[name];
    if (hit) return (__bridge CGImageRef)hit;
    const char *dir = getenv("TPS_ART");   // harness only
    NSURL *u = [NSURL fileURLWithPath:[NSString stringWithFormat:@"%s/%@.png", dir ?: "/private/var/ammonia/core/tweaks/TenPointSix.bundle/Contents/Resources", name]];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
    CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    if (src) CFRelease(src);
    if (!img) { NSLog(@"tpsstacks: art %@ missing", name); return NULL; }
    cache[name] = (__bridge_transfer id)img;
    return img;
}

static CGContextRef st_ctx(CGFloat w, CGFloat h, CGFloat scale) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, (size_t)ceil(w * scale), (size_t)ceil(h * scale), 8, 0, cs,
                                           kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
    CGColorSpaceRelease(cs);
    CGContextScaleCTM(c, scale, scale);
    CGContextSetInterpolationQuality(c, scale == floor(scale) ? kCGInterpolationNone : kCGInterpolationHigh);
    return c;
}

static void st_draw(CGContextRef c, NSString *n, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    CGImageRef i = st_png(n);
    if (i && w > 0 && h > 0) CGContextDrawImage(c, CGRectMake(x, y, w, h), i);
}

// the SL panel: 9-slice + the callout tip at `center` (image coords) on the Dock's side (0 bottom, 1 left, 2 right)
static CGImageRef st_backdrop(CGSize sz, CGFloat center, int side, CGFloat scale) {
    CGFloat W = sz.width, H = sz.height, k = 40;
    if (W < 2 * k + 55 || H < 2 * k + 55) return NULL;
    CGContextRef c = st_ctx(W, H, scale);
    st_draw(c, @"stack-bg-tl", 0, H - k, k, k);
    st_draw(c, @"stack-bg-tr", W - k, H - k, k, k);
    st_draw(c, @"stack-bg-bl", 0, 0, k, k);
    st_draw(c, @"stack-bg-br", W - k, 0, k, k);
    st_draw(c, @"stack-bg-tm", k, H - k, W - 2 * k, k);
    st_draw(c, @"stack-bg-c", k, k, W - 2 * k, H - 2 * k);
    if (side == 0) {
        CGFloat a = round(MIN(MAX(center - 22.5, k), W - k - 45));
        st_draw(c, @"stack-bg-bm", k, 0, a - k, k);
        st_draw(c, @"stack-bg-bt", a, 0, 45, k);
        st_draw(c, @"stack-bg-bm", a + 45, 0, W - k - a - 45, k);
    } else st_draw(c, @"stack-bg-bm", k, 0, W - 2 * k, k);
    CGFloat t = round(MIN(MAX(center - 27.5, k), H - k - 55));
    if (side == 1) {
        st_draw(c, @"stack-bg-l", 0, k, k, t - k);
        st_draw(c, @"stack-bg-lt", 0, t, k, 55);
        st_draw(c, @"stack-bg-l", 0, t + 55, k, H - k - t - 55);
    } else st_draw(c, @"stack-bg-l", 0, k, k, H - 2 * k);
    if (side == 2) {
        st_draw(c, @"stack-bg-r", W - k, k, k, t - k);
        st_draw(c, @"stack-bg-rt", W - k, t, k, 55);
        st_draw(c, @"stack-bg-r", W - k, t + 55, k, H - k - t - 55);
    } else st_draw(c, @"stack-bg-r", W - k, k, k, H - 2 * k);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return img;
}

// Sequoia's bounds = its panel body + the tip (body edge 11 pt short of the tip, 12 on a side Dock); SL's art carries a shadow
// margin: rim 24 in from the side pieces, 19 down the top, 28 up the bottom, the bottom tip 12 up, the side tips 8 in.
// Outsets put SL's rim on Sequoia's body edge: the grid's own insets (content 17 in, scroll bar 5) are SL's.
typedef struct { CGFloat l, r, t, b, bodyL, bodyR, bodyB; } st_geo;
static st_geo st_geometry(int side) {
    st_geo g = { 24, 24, 19, 28, 0, 0, 0 };
    if (side == 0) { g.bodyB = 11; g.b = 28 - 11; }
    if (side == 1) { g.bodyL = 12; g.l = 24 - 12; }
    if (side == 2) { g.bodyR = 12; g.r = 24 - 12; }
    return g;
}

static int st_side(void) {
    NSString *o = CFBridgingRelease(CFPreferencesCopyAppValue(CFSTR("orientation"), CFSTR("com.apple.dock")));
    return [o isEqual:@"left"] ? 1 : [o isEqual:@"right"] ? 2 : 0;
}

static id st_ivar(id o, const char *name) {
    Ivar v = class_getInstanceVariable(object_getClass(o), name);
    return v ? object_getIvar(o, v) : nil;
}

static CTFontRef st_font(CGFloat size) {
    static CTFontRef f12, f13, f14;
    CTFontRef *slot = size == 12 ? &f12 : size == 13 ? &f13 : &f14;
    if (!*slot) *slot = CTFontCreateWithName(CFSTR("LucidaGrande-Bold"), size, NULL);
    return *slot;
}

static void st_shadow(CALayer *l, CGFloat radius) {
    l.shadowColor = CGColorGetConstantColor(kCGColorBlack);
    l.shadowOpacity = 1;
    l.shadowRadius = radius;
    l.shadowOffset = CGSizeMake(0, -1);
}

static void st_goback_art(CALayer *gb) {
    BOOL hi = ((BOOL (*)(id, SEL))objc_msgSend)(gb, sel_registerName("highlighted"));
    CGImageRef img = st_png(hi ? @"stack-back-pressed" : @"stack-back");
    if (!img) return;
    for (CALayer *s in gb.sublayers) s.hidden = YES;
    gb.contents = (__bridge id)img;
    gb.contentsScale = 1;
    gb.compositingFilter = nil;
}

static char kSLBackdrop;

// after Sequoia's layout: SL's panel in the backdrop layer (Sequoia's material/shadow/rims hidden), SL's grey title
static void st_restyle(CALayer *grid) {
    id ctl = st_ivar(grid, "_backdropLayerController");
    CALayer *bl = ctl ? ((CALayer *(*)(id, SEL))objc_msgSend)(ctl, sel_registerName("layer")) : nil;
    if (!bl) return;
    double center = ((double (*)(id, SEL))objc_msgSend)(ctl, sel_registerName("center"));
    float scale = ((float (*)(id, SEL))objc_msgSend)(ctl, sel_registerName("scaleFactor"));
    if (scale <= 0) scale = 2;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *mine = objc_getAssociatedObject(bl, &kSLBackdrop);
    if (!mine) {
        static BOOL once;
        if (!once) {
            once = YES;
            NSMutableArray *subs = [NSMutableArray array];
            for (CALayer *s in bl.sublayers) [subs addObject:[NSString stringWithFormat:@"%@ %@", s.class, NSStringFromRect(NSRectFromCGRect(s.frame))]];
            NSLog(@"tpsstacks: backdrop %@ %@ center %.1f scale %.1f bf %@ f %@ subs %@", bl.class, NSStringFromRect(NSRectFromCGRect(bl.frame)),
                  center, scale, bl.backgroundFilters, bl.filters, subs);
        }
        mine = [CALayer layer];
        mine.name = @"tps.sl.backdrop";
        objc_setAssociatedObject(bl, &kSLBackdrop, mine, OBJC_ASSOCIATION_RETAIN);
    }
    if (mine.superlayer != bl) [bl insertSublayer:mine atIndex:0];
    for (CALayer *s in bl.sublayers) if (s != mine) s.hidden = YES;
    bl.shadowOpacity = 0;
    int side = st_side();
    st_geo g = st_geometry(side);
    CGSize B = bl.bounds.size;
    CGRect art = CGRectMake(-g.l, -g.b, B.width + g.l + g.r, B.height + g.t + g.b);
    NSString *key = [NSString stringWithFormat:@"%.0fx%.0f@%.1f/%.0f/%d", B.width, B.height, center, scale, side];
    if (![[mine valueForKey:@"tpsKey"] isEqual:key]) {
        CGImageRef img = st_backdrop(art.size, center + (side == 0 ? g.l : g.b), side, scale);
        mine.contents = (__bridge_transfer id)img;
        mine.contentsScale = scale;
        [mine setValue:key forKey:@"tpsKey"];
    }
    mine.frame = art;

    // SL's scroll bar: 8 pt inside the top and bottom rims, its 17-pt piece 6 in from the right rim
    CALayer *sb = st_ivar(grid, "_scrollbarLayer");
    if (sb && sb.bounds.size.width >= 17) {
        CGFloat y = g.bodyB + 8;
        sb.frame = CGRectMake(B.width - g.bodyR - 6 - 17, y, 17, B.height - 8 - y);
    }
    // SL's back button: 30x23 art, 9 in from the left rim, 8 down from the top
    CALayer *gb = ((CALayer *(*)(id, SEL))objc_msgSend)(grid, sel_registerName("goBackButtonLayer"));
    if (gb) {
        gb.frame = CGRectMake(g.bodyL + 9, B.height - 8 - 23, 30, 23);
        st_goback_art(gb);
    }

    CALayer *vt = st_ivar(grid, "_titleTextLayer");
    CALayer *tt = vt ? ((CALayer *(*)(id, SEL))objc_msgSend)(vt, sel_registerName("textLayer")) : nil;
    if ([tt isKindOfClass:CATextLayer.class]) {
        vt.compositingFilter = nil; vt.filters = nil;
        tt.compositingFilter = nil; tt.filters = nil;
        CGColorRef grey = CGColorCreateSRGB(0.6, 0.6, 0.6, 1);
        if (!CGColorEqualToColor(((CATextLayer *)tt).foregroundColor, grey)) { ((CATextLayer *)tt).foregroundColor = grey; [tt setNeedsDisplay]; }
        CGColorRelease(grey);
        st_shadow(tt, 1);
    }
    [CATransaction commit];
}

// the scroll bar's art by name → SL's (17 pt, the "always" scroll bar: the stacks hook answers visibility 2)
static id st_scrollbar_art(NSString *name, float scale) {
    if (![name hasPrefix:@"scrollbar_"] || [name hasPrefix:@"scrollbar_thin_"]) return nil;
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary new];
    NSString *key = [NSString stringWithFormat:@"%@@%.1f", name, scale];
    if (cache[key]) return cache[key];
    CGImageRef src = st_png([@"stack-sb-" stringByAppendingString:[name substringFromIndex:10]]);
    if (!src || scale <= 0) return nil;
    CGFloat w = CGImageGetWidth(src), h = CGImageGetHeight(src);
    CGContextRef c = st_ctx(w, h, scale);
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), src);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    cache[key] = (__bridge_transfer id)img;
    return cache[key];
}

@interface TPS_StDark : NSObject @end
@implementation TPS_StDark
- (BOOL)darkDock { return st_depth > 0 || ZKOrig(BOOL); }
- (NSInteger)scrollbarVisibility { return st_depth > 0 ? 2 : ZKOrig(NSInteger); }
@end

@interface TPS_StDarkEnv : NSObject @end   // ZKSwizzle takes each source class once
@implementation TPS_StDarkEnv
- (BOOL)darkDock { return st_depth > 0 || ZKOrig(BOOL); }
- (NSInteger)scrollbarVisibility { return st_depth > 0 ? 2 : ZKOrig(NSInteger); }
@end

@interface TPS_StStack : NSObject @end
@implementation TPS_StStack
- (void)expandUsingHandler:(id)h fromKeyboard:(BOOL)k ignoringMouseDraggedEvents:(BOOL)i { st_depth++; ZKOrig(void, h, k, i); st_depth--; }
- (void)drillUsingHandler:(id)h atIndex:(NSUInteger)i { st_depth++; ZKOrig(void, h, i); st_depth--; }
@end

@interface TPS_StGrid : NSObject @end
@implementation TPS_StGrid
+ (CTFontRef)titleFont { return st_font(13); }
- (void)layout { st_depth++; ZKOrig(void); st_depth--; st_restyle((CALayer *)self); }
- (void)setSelectedIndex:(NSUInteger)i { st_depth++; ZKOrig(void, i); st_depth--; }
- (void)_expandTextOfItemLayer:(id)l { st_depth++; ZKOrig(void, l); st_depth--; }
@end

@interface TPS_StFan : NSObject @end
@implementation TPS_StFan
- (void)setSelectedIndex:(NSUInteger)i { st_depth++; ZKOrig(void, i); st_depth--; }
@end

@interface TPS_StItem : NSObject @end
@implementation TPS_StItem
+ (CTFontRef)itemFont { return st_font(12); }
- (void)_setText:(id)t {
    st_depth++; ZKOrig(void, t); st_depth--;
    if (![self isKindOfClass:objc_getClass("DOCKStackGridItemLayer")]) return;
    CALayer *tl = ((CALayer *(*)(id, SEL))objc_msgSend)(self, sel_registerName("textLayer"));
    if (tl) { tl.compositingFilter = nil; st_shadow(tl, 1.5); }
}
- (void)setDarkened:(BOOL)b { st_depth++; ZKOrig(void, b); st_depth--; }
- (void)setIsRestricted:(BOOL)b { st_depth++; ZKOrig(void, b); st_depth--; }
@end

@interface TPS_StGridItem : NSObject @end
@implementation TPS_StGridItem
- (void)setTinted:(BOOL)b { st_depth++; ZKOrig(void, b); st_depth--; }
@end

@interface TPS_StFanItem : NSObject @end
@implementation TPS_StFanItem
- (void)_setText:(id)t { st_depth++; ZKOrig(void, t); st_depth--; }
- (void)setTinted:(BOOL)b { st_depth++; ZKOrig(void, b); st_depth--; }
- (void)setIsRestricted:(BOOL)b { st_depth++; ZKOrig(void, b); st_depth--; }
@end

static NSString *st_art_dir(void) { const char *d = getenv("TPS_ART"); return d ? @(d) : @"/private/var/ammonia/core/tweaks/TenPointSix.bundle/Contents/Resources"; }
static id st_finder_tile(float scale) {                                                 // SL's Finder for the Dock's own Finder tile (DOCKDesktopTile): it comes from com.apple.dock.iconcache or finder@2x.png, never IconServices
    if (scale <= 0) return nil;
    static NSMutableDictionary *cache; if (!cache) cache = [NSMutableDictionary new];
    NSString *key = [NSString stringWithFormat:@"%.1f", scale];
    if (cache[key]) return cache[key];
    NSImage *im = [[NSImage alloc] initWithContentsOfFile:[st_art_dir() stringByAppendingPathComponent:@"app-finder.icns"]];
    if (!im) return nil;
    size_t px = (size_t)(128 * scale); NSRect r = NSMakeRect(0, 0, px, px);
    CGImageRef img = [im CGImageForProposedRect:&r context:nil hints:@{NSImageHintInterpolation: @(NSImageInterpolationHigh), NSImageHintCTM: [NSAffineTransform transform]}];
    if (!img) return nil;
    cache[key] = (__bridge id)img;
    return cache[key];
}
@interface TPS_StImages : NSObject @end
@implementation TPS_StImages
- (id)imageWithName:(NSString *)n andScaleFactor:(float)s removingOtherScaleFactors:(BOOL)r {
    return st_scrollbar_art(n, s) ?: ZKOrig(id, n, s, r);
}
@end
static BOOL st_trash_replacing;                                                         // the trash's eject image passes through untouched
static BOOL st_trash_full(id tile) {
    static Ivar iv; if (!iv) iv = class_getInstanceVariable(objc_getClass("DOCKTrashTile"), "_trashFull");
    return iv && *((BOOL *)((uint8_t *)(__bridge void *)tile + ivar_getOffset(iv)));
}
@interface TPS_StTileImage : NSObject @end
@implementation TPS_StTileImage
- (void)setImage:(id)img {                                                               // render / resetTrashIcon read com.apple.dock.iconcache first, so the setter is the one door
    if (img && CFGetTypeID((__bridge CFTypeRef)img) == CGImageGetTypeID()) {
        if ([self isKindOfClass:objc_getClass("DOCKDesktopTile")]) img = st_finder_tile(CGImageGetWidth((__bridge CGImageRef)img) / 128.0f) ?: img;
        else if (!st_trash_replacing && [self isKindOfClass:objc_getClass("DOCKTrashTile")])
            img = (__bridge id)st_png(st_trash_full(self) ? @"dock-trashfull" : @"dock-trashempty") ?: img;   // SL Dock.app's own art (128 px)
    }
    ZKOrig(void, img);
}
@end
@interface TPS_StTrash : NSObject @end
@implementation TPS_StTrash
- (void)setRepacementImage:(id)img { st_trash_replacing = YES; ZKOrig(void, img); st_trash_replacing = NO; }
@end

// Calendar's Dock tile is drawn by its plug-in inside com.apple.dock.extra: the plug-in's view is swapped for SL's iCal page
// with today's month and day (iCal's own look while it ran). Geometry from App.icns at 512: "JUL" white bold 62 px, left 85,
// baseline 192; "17" bold 215 px centred, baseline 365.
@interface TPSICalTileView : NSView
@property (weak) NSDockTile *tile;
@end
@implementation TPSICalTileView
- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(dayChanged:) name:NSCalendarDayChangedNotification object:nil];
    return self;
}
- (void)dayChanged:(NSNotification *)n { dispatch_async(dispatch_get_main_queue(), ^{ self.needsDisplay = YES; [self.tile display]; }); }
- (void)drawRect:(NSRect)r {
    NSRect b = self.bounds; CGFloat W = NSWidth(b), H = NSHeight(b);
    static NSImage *page; if (!page) page = [[NSImage alloc] initWithContentsOfFile:[st_art_dir() stringByAppendingPathComponent:@"app-ical-empty.icns"]];
    [page drawInRect:b fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
    NSDateFormatter *f = [NSDateFormatter new]; f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"MMM"; NSString *mon = [[f stringFromDate:NSDate.date] uppercaseString];
    f.dateFormat = @"d"; NSString *day = [f stringFromDate:NSDate.date];
    NSFont *mf = [NSFont fontWithName:@"HelveticaNeue-Bold" size:W * 62 / 512] ?: [NSFont boldSystemFontOfSize:W * 62 / 512];
    NSFont *df = [NSFont fontWithName:@"HelveticaNeue-Bold" size:W * 215 / 512] ?: [NSFont boldSystemFontOfSize:W * 215 / 512];
    NSDictionary *ma = @{NSFontAttributeName: mf, NSForegroundColorAttributeName: NSColor.whiteColor};
    NSDictionary *da = @{NSFontAttributeName: df, NSForegroundColorAttributeName: [NSColor colorWithWhite:0.2 alpha:1]};
    [mon drawAtPoint:NSMakePoint(W * 85 / 512, H - H * 192 / 512 + mf.descender) withAttributes:ma];
    NSSize ds = [day sizeWithAttributes:da];
    [day drawAtPoint:NSMakePoint((W - ds.width) / 2, H - H * 365 / 512 + df.descender) withAttributes:da];
}
@end
@interface TPS_DockTile : NSObject @end
@implementation TPS_DockTile
- (void)setContentView:(NSView *)v {
    NSString *owner = [NSBundle bundleForClass:v.class].bundleIdentifier ?: @"";
    if (v && ([owner containsString:@"Calendar"] || [owner containsString:@"iCal"] || [v.className hasPrefix:@"Cal"])) {
        TPSICalTileView *ours = [[TPSICalTileView alloc] initWithFrame:v.frame.size.width > 0 ? v.frame : NSMakeRect(0, 0, 128, 128)];
        ours.tile = (NSDockTile *)self;
        NSLog(@"tpsdocktiles: Calendar's tile view %@ (%@) replaced", v.className, owner);
        ZKOrig(void, ours); return;
    }
    ZKOrig(void, v);
}
@end
void docktiles_install(void) {                                                           // com.apple.dock.extra only
    @try { ZKSwizzle(TPS_DockTile, NSDockTile); }
    @catch (NSException *e) { NSLog(@"tpsdocktiles: install threw %@: %@", e.name, e.reason); return; }
    NSLog(@"tpsdocktiles: hooked");
}
void docktiles_debug_render(const char *path) {                                          // harness: the tile at 256 to a PNG
    TPSICalTileView *v = [[TPSICalTileView alloc] initWithFrame:NSMakeRect(0, 0, 256, 256)];
    NSBitmapImageRep *rep = [v bitmapImageRepForCachingDisplayInRect:v.bounds]; [v cacheDisplayInRect:v.bounds toBitmapImageRep:rep];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:@(path) atomically:YES];
}

@interface TPS_StGoBack : NSObject @end
@implementation TPS_StGoBack
- (void)setHighlighted:(BOOL)b {
    st_depth++; ZKOrig(void, b); st_depth--;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    st_goback_art((CALayer *)self);
    [CATransaction commit];
}
@end

// the open stack's tile: SL's pile arrow, untinted (Sequoia adds a vibrant filter + a "stacktint" colour-add to its own)
@interface TPS_StTile : NSObject @end
@implementation TPS_StTile
- (void)setVibrantCompositingFilter:(id)f { ZKOrig(void, st_depth > 0 ? nil : f); }
- (void)setFilter:(id)f forName:(NSString *)n { ZKOrig(void, st_depth > 0 && [n isEqual:@"stacktint"] ? nil : f, n); }
@end

#pragma mark - the Dock's app-icon hover label

// SL's label, measured off the VM against its label-free twin frame: a capsule W x 20 (radius 10) with an
// 11 x 6 triangle on its bottom edge, apex on the hovered icon's centre; one flat #1d1d1d at 0.60, no rim,
// no gradient, no layer shadow; Lucida Grande Bold 14 white, baseline 14 below the pill's top, black shadow
// 1 pt down. W = ceil(advance) + 19. Sequoia's own label box already floors at 26 = 20 + 6, so the tail fits
// inside it and -[DOCKLabelLayer update] keeps doing the positioning, the screen-edge clamp and the tail x.
#define DH_PILL 20.0
#define DH_TAIL 6.0
#define DH_TAILW 11.0
#define DH_PAD 19.0
#define DH_MAX 400.0                                                                     // a minimised window's title is a tile label too
static char kDHLayer;

static CTLineRef dh_line(NSString *s) {
    NSDictionary *a = @{ (__bridge id)kCTFontAttributeName: (__bridge id)st_font(14),
                         (__bridge id)kCTForegroundColorAttributeName: (__bridge id)CGColorGetConstantColor(kCGColorWhite) };
    CTLineRef l = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:s attributes:a]);
    if (l && CTLineGetTypographicBounds(l, NULL, NULL, NULL) > DH_MAX) {
        CTLineRef t = CTLineCreateTruncatedLine(l, DH_MAX, kCTLineTruncationEnd, NULL);
        if (t) { CFRelease(l); l = t; }
    }
    return l;
}
// one path, one fill: filling the pill and the tail separately leaves an antialiased seam where they meet
static CGImageRef dh_art(CTLineRef line, CGFloat w, CGFloat tail, CGFloat scale) {
    CGFloat adv = CTLineGetTypographicBounds(line, NULL, NULL, NULL), H = DH_PILL + DH_TAIL;
    CGContextRef c = st_ctx(w, H, scale);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathAddRoundedRect(p, NULL, CGRectMake(0, DH_TAIL, w, DH_PILL), DH_PILL / 2, DH_PILL / 2);
    CGPathMoveToPoint(p, NULL, tail - DH_TAILW / 2, DH_TAIL);
    CGPathAddLineToPoint(p, NULL, tail + DH_TAILW / 2, DH_TAIL);
    CGPathAddLineToPoint(p, NULL, tail, 0);
    CGPathCloseSubpath(p);
    CGContextAddPath(c, p);
    CGContextSetRGBFillColor(c, 29 / 255.0, 29 / 255.0, 29 / 255.0, 0.6);
    CGContextFillPath(c);
    CGPathRelease(p);
    CGContextSaveGState(c);
    CGColorRef sh = CGColorCreateSRGB(0, 0, 0, 0.75);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -1), 1, sh);
    CGColorRelease(sh);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    CGContextSetTextPosition(c, (w - adv) / 2, H - 14);
    CTLineDraw(line, c);
    CGContextRestoreGState(c);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return img;
}
// Sequoia's material, rims, shadow, its own soft 20x8 beak and its text image all hang off the backdrop
// controller's layer, so one `hidden` takes the lot and ours goes straight onto the label layer.
static void dh_build(CALayer *lab) {
    id ctl = st_ivar(lab, "_backdrop");
    CALayer *bl = ctl ? ((CALayer *(*)(id, SEL))objc_msgSend)(ctl, sel_registerName("layer")) : nil;
    id tile = ((id (*)(id, SEL))objc_msgSend)(lab, sel_registerName("source"));
    NSString *s = tile ? ((id (*)(id, SEL))objc_msgSend)(tile, sel_registerName("label")) : nil;
    if (!bl || ![s isKindOfClass:NSString.class] || !s.length) return;                   // no name: leave Sequoia's label alone
    float scale = ((float (*)(id, SEL))objc_msgSend)(ctl, sel_registerName("scaleFactor"));
    if (scale <= 0) scale = 2;
    CTLineRef line = dh_line(s);
    if (!line) return;
    CGFloat w = ceil(CTLineGetTypographicBounds(line, NULL, NULL, NULL)) + DH_PAD;
    double tail = ((double (*)(id, SEL))objc_msgSend)(ctl, sel_registerName("center"));
    if (tail < DH_TAILW / 2 || tail > w - DH_TAILW / 2) tail = w / 2;                    // before -update's first setCenter:
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CALayer *mine = objc_getAssociatedObject(lab, &kDHLayer);
    if (!mine) {
        mine = [CALayer layer];
        mine.name = @"tps.sl.hover";
        objc_setAssociatedObject(lab, &kDHLayer, mine, OBJC_ASSOCIATION_RETAIN);
    }
    if (mine.superlayer != lab) [lab addSublayer:mine];
    bl.hidden = YES;
    lab.bounds = CGRectMake(0, 0, w, DH_PILL + DH_TAIL);                                 // -update reads this for x/y, so set it first
    mine.frame = lab.bounds;
    mine.contentsScale = scale;
    mine.contents = (__bridge_transfer id)dh_art(line, w, tail, scale);
    [mine setValue:@(tail) forKey:@"tpsTail"];
    [CATransaction commit];
    CFRelease(line);
}
// -update runs every frame on com.apple.dock.animation; the only thing that moves without the text changing
// is the tail's x (Apple's screen-edge clamp), so compare that one double and do nothing else.
static void dh_sync(CALayer *lab) {
    CALayer *mine = objc_getAssociatedObject(lab, &kDHLayer);
    id ctl = mine ? st_ivar(lab, "_backdrop") : nil;
    if (!ctl) return;
    double tail = ((double (*)(id, SEL))objc_msgSend)(ctl, sel_registerName("center"));
    if (fabs(tail - [[mine valueForKey:@"tpsTail"] doubleValue]) > 0.25) dh_build(lab);
}

@interface TPS_DockHover : NSObject @end
@implementation TPS_DockHover
- (void)_updateLabelImage:(float)scale { ZKOrig(void, scale); dh_build((CALayer *)self); }   // v20@0:8f16 - float, not CGFloat
- (void)update { ZKOrig(void); dh_sync((CALayer *)self); }                                   // v16@0:8
@end

@interface TPS_StMSImage : NSObject @end
@implementation TPS_StMSImage
- (id)image {
    static NSDictionary *map;
    if (!map) map = @{ @"pileArrow": @"stack-pile-down", @"pileLeftArrow": @"stack-pile-left", @"pileRightArrow": @"stack-pile-right", @"ejectmedia": @"dock-ejectmedia" };
    NSString *n = map[((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("name")) ?: @""];
    CGImageRef sl = n ? st_png(n) : NULL;
    return sl ? (__bridge id)sl : ZKOrig(id);
}
@end

// SaltySweets (libDockReflections) keeps its window-reflection overlay on screen even with reflections off (it only pauses
// it): a sticky, opaque-flagged, transparent window that WindowServer outlines in magenta during Space swipes. Order it out
// while paused, back below the Dock window (where SaltySweets puts it) when it resumes.
typedef int (*sr_order_fn)(int cid, uint32_t wid, int mode, uint32_t relative);
static void sr_sync(id r) {
    static sr_order_fn order;
    if (!order) order = (sr_order_fn)dlsym(RTLD_DEFAULT, "SLSOrderWindow");
    uint32_t wid = ((uint32_t (*)(id, SEL))objc_msgSend)(r, sel_registerName("overlayWindow"));
    if (!order || !wid) return;
    BOOL paused = ((BOOL (*)(id, SEL))objc_msgSend)(r, sel_registerName("isPaused"));
    id wa = ((id (*)(id, SEL))objc_msgSend)(r, sel_registerName("waWindow"));
    uint32_t dock = [wa respondsToSelector:sel_registerName("wid")] ? ((uint32_t (*)(id, SEL))objc_msgSend)(wa, sel_registerName("wid")) : 0;
    int cid = ((int (*)(id, SEL))objc_msgSend)(r, sel_registerName("connection"));
    int err = order(cid, wid, paused ? 0 : -1, paused ? 0 : dock);
    NSLog(@"tpsreflect: overlay %u %s (err %d)", wid, paused ? "ordered out" : "ordered in", err);
}
@interface TPS_SOCAWindowReflections : NSObject
@end
@implementation TPS_SOCAWindowReflections
- (void)setPaused:(BOOL)p { ZKOrig(void, p); sr_sync(self); }
@end
static BOOL sr_hooked;
static void sr_try(void) {
    Class c = sr_hooked ? nil : objc_getClass("SOCAWindowReflections");
    if (!c) return;
    sr_hooked = YES;
    Method m = class_getInstanceMethod(c, sel_registerName("setPaused:"));
    const char *t = m ? method_getTypeEncoding(m) : NULL;
    BOOL ok = t && !strcmp(t, "v20@0:8B16");
    static const char *need[] = { "overlayWindow", "isPaused", "waWindow", "connection" };
    for (size_t i = 0; i < sizeof need / sizeof *need; i++) ok = ok && [c instancesRespondToSelector:sel_registerName(need[i])];
    ok = ok && ZKSwizzle(TPS_SOCAWindowReflections, SOCAWindowReflections);
    NSLog(@"tpsreflect: SaltySweets overlay hook %s (setPaused: %s)", ok ? "OK" : "FAILED", t ?: "missing");
}
static void sr_image_added(const struct mach_header *mh, intptr_t slide) { sr_try(); }
static void sr_install(void) {                                                     // libDockReflections can load after us: hook it as its image arrives, before it builds the overlay
    sr_try();
    if (!sr_hooked) _dyld_register_func_for_add_image(sr_image_added);
}

void stacks_install(void) {
    sr_install();
    const char *need[] = { "DockGlobals", "Environment", "DOCKStack", "DOCKStackGridLayer", "DOCKStackFanLayer",
                           "DOCKStackExpandedItemLayer", "DOCKStackGridItemLayer", "DOCKStackFanItemLayer", "DOCKStackGoBackButtonLayer",
                           "ECMultiScaleImageCache", "ECMultiScaleImage", "DOCKTileLayer", "Tile" };
    for (size_t i = 0; i < sizeof need / sizeof *need; i++)
        if (!objc_getClass(need[i])) { NSLog(@"tpsstacks: %s missing, not hooking", need[i]); return; }
    @try {
    ZKSwizzle(TPS_StDark, DockGlobals);
    ZKSwizzle(TPS_StDarkEnv, Environment);
    ZKSwizzle(TPS_StStack, DOCKStack);
    ZKSwizzle(TPS_StGrid, DOCKStackGridLayer);
    ZKSwizzle(TPS_StFan, DOCKStackFanLayer);
    ZKSwizzle(TPS_StItem, DOCKStackExpandedItemLayer);
    ZKSwizzle(TPS_StGridItem, DOCKStackGridItemLayer);
    ZKSwizzle(TPS_StFanItem, DOCKStackFanItemLayer);
    ZKSwizzle(TPS_StGoBack, DOCKStackGoBackButtonLayer);
    ZKSwizzle(TPS_StImages, ECMultiScaleImageCache);
    if ([objc_getClass("Tile") instancesRespondToSelector:@selector(setImage:)]) ZKSwizzle(TPS_StTileImage, Tile);
    if ([objc_getClass("DOCKTrashTile") instancesRespondToSelector:sel_registerName("setRepacementImage:")]) ZKSwizzle(TPS_StTrash, DOCKTrashTile);
    ZKSwizzle(TPS_StMSImage, ECMultiScaleImage);
    ZKSwizzle(TPS_StTile, DOCKTileLayer);
    if (objc_getClass("DOCKLabelLayer") && !tps_skip("dockhover"))                       // self-guarded: never in need[], a miss there would abort every stacks hook
        NSLog(@"tpsstacks: hover label %@", ZKSwizzle(TPS_DockHover, DOCKLabelLayer) ? @"hooked" : @"FAILED");
    } @catch (NSException *e) { NSLog(@"tpsstacks: install threw %@: %@", e.name, e.reason); return; }
    NSLog(@"tpsstacks: hooked (darkDock scoped to stacks)");
}

#pragma mark - dockbar

// SL's glass bar, phase 1 (bottom Dock): scurve floor, frontline, glass separators in a root-layer box just above FloorLayer
// (only its sublayers are hidden), icon reflections under the box, SL lights, SL baseline. Geometry decoded from SL's Dock:
// Side Dock, SaltySweets or any exception: back to Sequoia's.
// Hooks run on com.apple.dock.animation (sometimes main): no AppKit, no I/O, art loaded at install.
@interface TPSReflLayer : CALayer
@property (weak) CALayer *tile;
@end
@implementation TPSReflLayer
@end

static Class bar_cFloor, bar_cTile, bar_cInd, bar_cRefl;
static SEL bar_sOrient, bar_sImg, bar_sBarSide, bar_sTile, bar_sBg, bar_sPos;
static void (*bar_oLayout)(id, SEL), (*bar_oBg)(id, SEL), (*bar_oPos)(id, SEL, CGPoint), (*bar_oImgLayout)(id, SEL), (*bar_oSetImg)(id, SEL, id);
static float (*bar_oDist)(id, SEL);
static ptrdiff_t bar_ivUnder, bar_ivSep, bar_ivRSep, bar_ivRSepL, bar_ivIndSize;
static CGImageRef bar_scurve[4], bar_front, bar_sepArt, bar_lights[3];
static CGColorRef bar_mask[2];
static NSDictionary *bar_noact;
static BOOL bar_ok, bar_shown;                  // installed and not tripped; SL bar on screen
static int bar_side = -1;                       // 0 bottom, 1 left, 2 right
static double bar_T, bar_rest = NAN, bar_fy;    // tile size; icons' rest bottom and floor bottom, root coords
static double bar_D, bar_extra, bar_gap;        // what distanceBottom last returned; Sequoia's lift on top of it; its floor's gap off the edge
static char kBarBox, kBarRefl, kBarHid;
static const double kBarLightY[3] = { 4, 6, 7 };

static void bar_fail(NSException *e) {
    if (bar_ok) NSLog(@"tpsdock: bar off after %@: %@", e.name, e.reason);
    bar_ok = NO;
}

// neither the Dock's nor ours: another tweak's (SaltySweets: block trampolines). The Dock = FloorLayer's image, not image 0
// (an inserted library is image 0).
static BOOL bar_foreign(IMP imp) {
    Dl_info d, dock, me;
    if (!dladdr(ptrauth_strip((void *)imp, ptrauth_key_function_pointer), &d) || !dladdr((__bridge void *)bar_cFloor, &dock) || !dladdr((void *)bar_install, &me)) return YES;
    return d.dli_fbase != dock.dli_fbase && d.dli_fbase != me.dli_fbase;
}

// SaltySweets loads after us and hooks only with a theme (+[SOReflections load]): decided at the first hook call, once.
// Aside = no bar hook changes anything; stacks, tiles and icons stay ours.
static BOOL bar_own(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (!bar_ok) return;
        const char *why = NULL;
        if (bar_foreign(method_getImplementation(class_getInstanceMethod(bar_cFloor, sel_registerName("layoutSublayers")))) || bar_foreign((IMP)bar_oLayout))
            why = "another tweak owns FloorLayer layoutSublayers";
        else if (objc_getClass("SOReflections")) {
            Class tb = objc_getClass("SOGlobalThemeBundle");
            Method m = tb ? class_getClassMethod(tb, sel_registerName("theme")) : NULL;
            BOOL unknown = !m || strcmp(method_getTypeEncoding(m), "@16@0:8"), theme = NO;
            if (!unknown) @try { theme = ((id (*)(id, SEL))objc_msgSend)(tb, sel_registerName("theme")) != nil; } @catch (__unused NSException *e) { unknown = YES; }
            if (theme || unknown) why = theme ? "+[SOGlobalThemeBundle theme] set" : "SOReflections loaded, theme unreadable";
        }
        if (why) { bar_ok = NO; NSLog(@"tpsdock: dockbar: SaltySweets dock theme active -> standing aside (%s)", why); }
        else NSLog(@"tpsdock: dockbar: own");
    });
    return bar_ok;
}

static BOOL bar_active(void) { return bar_own() && bar_side == 0; }

static CALayer *bar_layer(Class c, NSString *name) {
    CALayer *l = [c layer];
    l.name = name;
    l.actions = bar_noact;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(l, sel_registerName("setAllowsHitTesting:"), NO);
    return l;
}

static int bar_lk(void) { return bar_T < 28 ? 0 : bar_T < 41 ? 1 : 2; }   // SL's light size by tile size

static BOOL bar_light_ours(CALayer *l) { CGImageRef c = (__bridge CGImageRef)l.contents; return c && (c == bar_lights[0] || c == bar_lights[1] || c == bar_lights[2]); }

static void bar_light_art(CALayer *l) {
    CGImageRef a = bar_lights[bar_lk()];
    if ((__bridge CGImageRef)l.contents != a) {
        l.contents = (__bridge id)a;
        l.backgroundColor = NULL;
        l.compositingFilter = nil;
    }
    CGSize s = CGSizeMake(CGImageGetWidth(a), CGImageGetHeight(a));
    if (!CGSizeEqualToSize(l.bounds.size, s)) l.bounds = (CGRect){ CGPointZero, s };
    if (l.cornerRadius != 0) l.cornerRadius = 0;
}

// Sequoia's x = trunc(cx - bw/2) + bw/2: snap the left edge, SL sits 1 pt left; bottom edge on the floor's
static CGPoint bar_light_at(CALayer *l, CGPoint p) {
    bar_light_art(l);
    CGFloat w = l.bounds.size.width;
    return CGPointMake(round(p.x - w / 2) + w / 2 - 1, bar_fy + kBarLightY[bar_lk()]);
}

static void bar_light_fix(CALayer *l) {           // floor moved or bar just on: x once through the hook's formula, y onto the floor
    CGPoint p = l.position;
    if (bar_light_ours(l)) { bar_light_art(l); p.y = bar_fy + kBarLightY[bar_lk()]; }
    else p = bar_light_at(l, p);
    if (!CGPointEqualToPoint(l.position, p)) bar_oPos(l, bar_sPos, p);
}

static void bar_light_off(CALayer *l) {           // Sequoia's dot: no contents, size class reset so -updateIndicatorForSize: re-sizes it
    if (!bar_light_ours(l)) return;
    l.contents = nil;
    *(long long *)((uint8_t *)(__bridge void *)l + bar_ivIndSize) = 0;
    bar_oBg(l, bar_sBg);
}

// the icon's image layer inset 1, mirrored about restBottom + 3; a bounce moves it down; under the box, as SL
static void bar_refl(CALayer *tile, CALayer *root, CALayer *box) {
    TPSReflLayer *r = objc_getAssociatedObject(tile, &kBarRefl);
    if (!r) {
        r = (TPSReflLayer *)bar_layer(bar_cRefl, @"tps.refl");
        r.tile = tile;
        r.transform = CATransform3DMakeScale(1, -1, 1);
        r.minificationFilter = kCAFilterTrilinear;
        CAGradientLayer *m = (CAGradientLayer *)bar_layer(CAGradientLayer.class, nil);
        m.colors = @[ (__bridge id)bar_mask[0], (__bridge id)bar_mask[1] ];   // 0.8 at the edge by the icon, 0 at the far edge
        r.mask = m;
        objc_setAssociatedObject(tile, &kBarRefl, r, OBJC_ASSOCIATION_RETAIN);
    }
    if (r.superlayer != root) [root insertSublayer:r below:box];
    CALayer *img = ((CALayer *(*)(id, SEL))objc_msgSend)(tile, bar_sImg);
    id c = img.contents;
    BOOL show = c && !tile.hidden && !img.hidden;
    if (r.hidden == show) r.hidden = !show;
    if (!show) return;
    if (r.contents != c) { r.contents = c; r.contentsGravity = img.contentsGravity; }
    if (r.opacity != tile.opacity) r.opacity = tile.opacity;
    CGRect I = CGRectInset([root convertRect:img.bounds fromLayer:img], 1, 1);
    double R0 = bar_rest + 1;
    CGRect b = CGRectMake(0, 0, I.size.width, I.size.height);
    CGPoint p = CGPointMake(CGRectGetMidX(I), R0 + 4 - (I.origin.y - R0) - I.size.height / 2);
    if (!CGRectEqualToRect(r.bounds, b)) { r.bounds = b; r.mask.frame = b; }
    if (!CGPointEqualToPoint(r.position, p)) r.position = p;
}

static void bar_sep(CALayer *s, CALayer *floor, CALayer *box, double pos, int h, BOOL show) {
    show = show && pos > 0 && h > 0;
    if (s.hidden == show) s.hidden = !show;
    if (!show) return;
    CGRect b = CGRectMake(0, 0, h / 2.0, h);
    CGPoint p = CGPointMake([floor convertPoint:CGPointMake(pos, 0) toLayer:box].x, h / 2.0 + 2);
    if (!CGRectEqualToRect(s.bounds, b)) s.bounds = b;
    if (!CGPointEqualToPoint(s.position, p)) s.position = p;
}

static CALayer *bar_box(CALayer *root, CALayer *floor) {
    CALayer *box = objc_getAssociatedObject(root, &kBarBox);
    if (!box) {
        box = bar_layer(CALayer.class, @"tps.floor");
        CATransform3D p = CATransform3DIdentity;
        p.m34 = 1.0 / 1500;
        box.sublayerTransform = p;
        CALayer *sc = bar_layer(CALayer.class, @"tps.scurve");
        sc.anchorPoint = CGPointMake(0.5, 0);
        sc.transform = CATransform3DMakeRotation(4 * M_PI / 13, 1, 0, 0);
        CALayer *fl = bar_layer(CALayer.class, @"tps.frontline");
        fl.contents = (__bridge id)bar_front;
        NSMutableArray *subs = [NSMutableArray arrayWithObjects:sc, fl, nil];
        for (int i = 0; i < 2; i++) {
            CALayer *s = bar_layer(CALayer.class, i ? @"tps.sep.recent" : @"tps.sep");
            s.contents = (__bridge id)bar_sepArt;
            s.contentsGravity = kCAGravityResizeAspect;
            s.minificationFilter = kCAFilterTrilinear;
            [subs addObject:s];
        }
        box.sublayers = subs;
        objc_setAssociatedObject(root, &kBarBox, box, OBJC_ASSOCIATION_RETAIN);
    }
    if (box.superlayer != root) [root insertSublayer:box above:floor];
    return box;
}

// -sublayers is the live array: always enumerate a copy (we insert/remove, and the Dock may too)
static void bar_floor_off(CALayer *floor, CALayer *root) {
    for (CALayer *s in [floor.sublayers copy])
        if (objc_getAssociatedObject(s, &kBarHid)) { s.hidden = NO; objc_setAssociatedObject(s, &kBarHid, nil, OBJC_ASSOCIATION_RETAIN); }
    for (CALayer *l in [root.sublayers copy]) {
        Class c = object_getClass(l);
        if (c == bar_cRefl) l.hidden = YES;
        else if (c == bar_cInd) bar_light_off(l);
    }
    ((CALayer *)objc_getAssociatedObject(root, &kBarBox)).hidden = YES;
    bar_shown = NO;
    bar_rest = NAN;
    NSLog(@"tpsdock: bar stood down (orientation %d%s)", bar_side, bar_ok ? "" : ", tripped");
}

static void bar_floor_on(CALayer *floor, CALayer *root) {
    uint8_t *fb = (uint8_t *)(__bridge void *)floor;
    void *under = *(void **)(fb + bar_ivUnder);
    for (CALayer *s in [floor.sublayers copy])
        if ((__bridge void *)s != under && !s.hidden) { s.hidden = YES; objc_setAssociatedObject(s, &kBarHid, @YES, OBJC_ASSOCIATION_RETAIN); }
    double x0 = INFINITY, x1 = -INFINITY, rest = INFINITY, T = bar_T;
    BOOL missing = NO;
    NSArray *subs = [root.sublayers copy];
    for (CALayer *l in subs) {          // bar extents from the tiles: bounce and magnification only grow upward
        Class c = object_getClass(l);
        if (c == bar_cTile && !l.hidden) {
            CGRect f = l.frame;
            x0 = MIN(x0, CGRectGetMinX(f)); x1 = MAX(x1, CGRectGetMaxX(f)); rest = MIN(rest, f.origin.y);
            missing = missing || !objc_getAssociatedObject(l, &kBarRefl);
        } else if (c == bar_cRefl) {
            CALayer *t = ((TPSReflLayer *)l).tile;
            if (!t || t.superlayer != root) [l removeFromSuperlayer];
        }
    }
    if (x0 > x1 || !(T > 0)) return;
    int g = (int)(6 + 0.2 * T);                   // SL's glass baseline; floor H = g + T + 6 from the screen edge
    double gapNow = CGRectGetMinY(floor.frame) - CGRectGetMinY(root.bounds);   // Sequoia's shelf floats this far up; auto-hide slides it down (max = at rest)
    if (gapNow > bar_gap && gapNow < 20) bar_gap = gapNow;
    double edge = CGRectGetMinY(floor.frame) - bar_gap;   // the screen edge, moving with the floor through auto-hide
    double lift = rest - edge - bar_D;              // Sequoia places tiles this far above distanceBottom: taken off next time
    if (bar_D > 0 && lift > -0.5 && lift < 30 && fabs(lift - bar_extra) > 0.5) bar_extra = round(lift);
    double W = x1 - x0 + T, H = g + T + 6, y = edge;
    CALayer *box = bar_box(root, floor);
    NSArray *bs = box.sublayers;
    CALayer *sc = bs[0], *fl = bs[1];
    CGRect fr = CGRectMake(x0 - T / 2, y, W, H);
    if (!CGRectEqualToRect(box.frame, fr)) {
        box.frame = fr;
        sc.bounds = CGRectMake(0, 0, W, H);
        sc.position = CGPointMake(W / 2, 0);
        fl.frame = CGRectMake(2, 0, W - 4, 3);
    }
    double rw = root.bounds.size.width;
    CGImageRef art = bar_scurve[rw <= 900 ? 0 : rw <= 1280 ? 1 : rw <= 1680 ? 2 : 3];
    if ((__bridge CGImageRef)sc.contents != art) sc.contents = (__bridge id)art;
    double th = 4 * M_PI / 13, Yf = H / 2 + (H * cos(th) - H / 2) / (1 + H * sin(th) / 1500);   // far edge after rotX + m34
    int h = (int)(Yf - 3);
    bar_sep(bs[2], floor, box, *(double *)(fb + bar_ivSep), h, YES);
    bar_sep(bs[3], floor, box, *(double *)(fb + bar_ivRSep), h, *(void **)(fb + bar_ivRSepL) != NULL);
    if (box.hidden) box.hidden = NO;
    BOOL reflow = missing || !bar_shown || rest != bar_rest || y != bar_fy;
    bar_rest = rest;
    bar_fy = y;
    bar_shown = YES;
    if (!reflow) return;
    for (CALayer *l in subs) {
        Class c = object_getClass(l);
        if (c == bar_cTile) bar_refl(l, root, box);
        else if (c == bar_cInd) bar_light_fix(l);
    }
}

static void bar_floor(CALayer *floor) {
    bar_side = (int)((long long (*)(id, SEL))objc_msgSend)(floor, bar_sOrient);
    BOOL on = bar_active();
    CALayer *root = floor.superlayer;
    if ((!on && !bar_shown) || !root) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    @try { on ? bar_floor_on(floor, root) : bar_floor_off(floor, root); }
    @finally { [CATransaction commit]; }
}

@interface TPS_DockFloor : NSObject @end
@implementation TPS_DockFloor
- (void)layoutSublayers {                         // every Dock update (setNeedsLayout), or direct on a bar-rect change
    bar_oLayout(self, _cmd);
    if (!(bar_own() || bar_shown) || object_getClass(self) != bar_cFloor) return;
    @try { bar_floor((CALayer *)self); }
    @catch (NSException *e) { bar_fail(e); @try { bar_floor((CALayer *)self); } @catch (__unused NSException *e2) { bar_shown = NO; } }
}
@end

@interface TPS_DockBar : NSObject @end
@implementation TPS_DockBar
- (float)distanceBottom {
    float d = bar_oDist(self, _cmd);
    if (!bar_own()) return d;
    @try {
        bar_side = (int)((long long (*)(id, SEL))objc_msgSend)(self, bar_sBarSide);
        float T = ((float (*)(id, SEL))objc_msgSend)(self, bar_sTile);
        if (T > 0) bar_T = T;
        if (bar_active() && bar_T > 0) return bar_D = MAX(0, (int)(6 + 0.2 * bar_T) - 1 - bar_extra);
    } @catch (NSException *e) { bar_fail(e); }
    return d;
}
@end

@interface TPS_DockIndicator : NSObject @end
@implementation TPS_DockIndicator
- (void)dockBackgroundChanged {                   // init + appearance change: SL's light instead of the material dot
    if (bar_shown && object_getClass(self) == bar_cInd && bar_active()) {
        @try {
            [CATransaction begin]; [CATransaction setDisableActions:YES];
            @try { bar_light_art((CALayer *)self); } @finally { [CATransaction commit]; }
            return;
        } @catch (NSException *e) { bar_fail(e); }
    }
    bar_oBg(self, _cmd);
}
- (void)setPosition:(CGPoint)p {                  // CALayer's, added on DOCKIndicatorLayer only
    if (bar_shown && object_getClass(self) == bar_cInd && bar_active())
        @try {
            [CATransaction begin]; [CATransaction setDisableActions:YES];
            @try { p = bar_light_at((CALayer *)self, p); } @finally { [CATransaction commit]; }
        } @catch (NSException *e) { bar_fail(e); }
    bar_oPos(self, _cmd, p);
}
@end

static void bar_tile(CALayer *t) {
    if (!bar_shown || object_getClass(t) != bar_cTile || !bar_active()) return;
    @try {
        CALayer *root = t.superlayer, *box = root ? objc_getAssociatedObject(root, &kBarBox) : nil;
        if (!box || box.superlayer != root) return;
        [CATransaction begin]; [CATransaction setDisableActions:YES];
        @try { bar_refl(t, root, box); } @finally { [CATransaction commit]; }
    } @catch (NSException *e) { bar_fail(e); }
}

@interface TPS_DockTileLayer : NSObject @end
@implementation TPS_DockTileLayer
- (void)layoutImageLayer { bar_oImgLayout(self, _cmd); bar_tile((CALayer *)self); }   // every frame change: bounce, magnification
- (void)_setImage:(id)img { bar_oSetImg(self, _cmd, img); bar_tile((CALayer *)self); }
@end

void bar_install(void) {
    static const struct { const char *cls, *sel, *enc; } need[] = {
        { "FloorLayer", "layoutSublayers", "v16@0:8" }, { "FloorLayer", "orientation", "q16@0:8" },
        { "DockBar", "distanceBottom", "f16@0:8" }, { "DockBar", "tileSize", "f16@0:8" }, { "DockBar", "barOrientation", "q16@0:8" },
        { "DOCKIndicatorLayer", "dockBackgroundChanged", "v16@0:8" }, { "DOCKIndicatorLayer", "setPosition:", "v32@0:8{CGPoint=dd}16" },
        { "DOCKTileLayer", "layoutImageLayer", "v16@0:8" }, { "DOCKTileLayer", "_setImage:", "v24@0:8@16" }, { "DOCKTileLayer", "imageLayer", "@16@0:8" },
    };
    for (size_t i = 0; i < sizeof need / sizeof *need; i++) {
        Class c = objc_getClass(need[i].cls);
        Method m = c ? class_getInstanceMethod(c, sel_registerName(need[i].sel)) : NULL;
        const char *e = m ? method_getTypeEncoding(m) : "missing";
        if (!m || strcmp(e, need[i].enc)) { NSLog(@"tpsdock: bar off: %s %s %s (want %s)", need[i].cls, need[i].sel, e, need[i].enc); return; }
    }
    static const struct { const char *cls, *name; ptrdiff_t *off; } ivars[] = {
        { "FloorLayer", "_underHitTestLayer", &bar_ivUnder }, { "FloorLayer", "_separatorPosition", &bar_ivSep },
        { "FloorLayer", "_recentSeparatorPosition", &bar_ivRSep }, { "FloorLayer", "_recentSeparatorLayer", &bar_ivRSepL },
        { "DOCKIndicatorLayer", "_currentIndicatorSize", &bar_ivIndSize },
    };
    for (size_t i = 0; i < sizeof ivars / sizeof *ivars; i++) {
        Ivar v = class_getInstanceVariable(objc_getClass(ivars[i].cls), ivars[i].name);
        if (!v) { NSLog(@"tpsdock: bar off: %s has no %s", ivars[i].cls, ivars[i].name); return; }
        *ivars[i].off = ivar_getOffset(v);
    }
    static const char *pairs[][2] = { { "TPS_DockFloor", "FloorLayer" }, { "TPS_DockBar", "DockBar" }, { "TPS_DockIndicator", "DOCKIndicatorLayer" }, { "TPS_DockTileLayer", "DOCKTileLayer" } };
    for (size_t i = 0; i < 4; i++) {                // each hook's own encoding = the Dock's
        unsigned n = 0;
        Method *ms = class_copyMethodList(objc_getClass(pairs[i][0]), &n);
        for (unsigned j = 0; j < n; j++) {
            Method d = class_getInstanceMethod(objc_getClass(pairs[i][1]), method_getName(ms[j]));
            if (!d || strcmp(method_getTypeEncoding(d), method_getTypeEncoding(ms[j]))) {
                NSLog(@"tpsdock: bar off: %s %s is %s, hook %s", pairs[i][1], sel_getName(method_getName(ms[j])), d ? method_getTypeEncoding(d) : "missing", method_getTypeEncoding(ms[j]));
                free(ms); return;
            }
        }
        free(ms);
    }
    if (![CALayer instancesRespondToSelector:sel_registerName("setAllowsHitTesting:")]) { NSLog(@"tpsdock: bar off: no -[CALayer setAllowsHitTesting:]"); return; }
    NSString *art[9] = { @"dock-scurve-sm", @"dock-scurve-m", @"dock-scurve-l", @"dock-scurve-xl", @"dock-frontline", @"dock-separator",
                         @"dock-indicator-small", @"dock-indicator-medium", @"dock-indicator-large" };
    CGImageRef *slot[9] = { &bar_scurve[0], &bar_scurve[1], &bar_scurve[2], &bar_scurve[3], &bar_front, &bar_sepArt, &bar_lights[0], &bar_lights[1], &bar_lights[2] };
    for (int i = 0; i < 9; i++) if (!(*slot[i] = st_png(art[i]))) { NSLog(@"tpsdock: bar off: art %@ missing", art[i]); return; }
    bar_cFloor = objc_getClass("FloorLayer"); bar_cTile = objc_getClass("DOCKTileLayer"); bar_cInd = objc_getClass("DOCKIndicatorLayer"); bar_cRefl = TPSReflLayer.class;
    bar_sOrient = sel_registerName("orientation"); bar_sImg = sel_registerName("imageLayer"); bar_sBarSide = sel_registerName("barOrientation");
    bar_sTile = sel_registerName("tileSize"); bar_sBg = sel_registerName("dockBackgroundChanged"); bar_sPos = @selector(setPosition:);
    bar_mask[0] = CGColorCreateSRGB(1, 1, 1, 0.8);
    bar_mask[1] = CGColorCreateSRGB(1, 1, 1, 0);
    NSMutableDictionary *na = [NSMutableDictionary dictionary];
    for (NSString *k in @[ @"position", @"bounds", @"frame", @"contents", @"hidden", @"opacity", @"transform", @"sublayerTransform", @"anchorPoint",
                           @"mask", @"sublayers", @"onOrderIn", @"onOrderOut", @"contentsRect", @"backgroundColor", @"cornerRadius" ]) na[k] = NSNull.null;
    bar_noact = na;
    bar_oLayout = (void *)method_getImplementation(class_getInstanceMethod(bar_cFloor, sel_registerName("layoutSublayers")));
    bar_oDist = (void *)method_getImplementation(class_getInstanceMethod(objc_getClass("DockBar"), sel_registerName("distanceBottom")));
    bar_oBg = (void *)method_getImplementation(class_getInstanceMethod(bar_cInd, bar_sBg));
    bar_oPos = (void *)method_getImplementation(class_getInstanceMethod(bar_cInd, bar_sPos));   // CALayer's: the Dock's class doesn't override it
    bar_oImgLayout = (void *)method_getImplementation(class_getInstanceMethod(bar_cTile, sel_registerName("layoutImageLayer")));
    bar_oSetImg = (void *)method_getImplementation(class_getInstanceMethod(bar_cTile, sel_registerName("_setImage:")));
    BOOL ok = YES;
    @try {
        ok = ZKSwizzle(TPS_DockFloor, FloorLayer) && ok;
        ok = ZKSwizzle(TPS_DockBar, DockBar) && ok;
        ok = ZKSwizzle(TPS_DockIndicator, DOCKIndicatorLayer) && ok;
        ok = ZKSwizzle(TPS_DockTileLayer, DOCKTileLayer) && ok;
    } @catch (NSException *e) { NSLog(@"tpsdock: bar install threw %@: %@", e.name, e.reason); ok = NO; }
    bar_ok = ok;                                    // a partial install only ever calls the originals
    NSLog(@"tpsdock: bar %s: FloorLayer layoutSublayers, DockBar distanceBottom, DOCKIndicatorLayer dockBackgroundChanged + setPosition:, "
          "DOCKTileLayer layoutImageLayer + _setImage: (10 encodings, 5 ivars, 9 art checked)", ok ? "hooked" : "FAILED");
}

#pragma mark - beachball

// SL's spinning wait cursor. WindowServer builds its system cursors from SkyLight's CursorAsset into the session's global cursor
// table (at WSInitialize and CGSessionMovedOnConsole only). A global SLSRegisterCursorWithImages under the same name replaces the
// entry, outlives the registering process, and can't be removed (com.apple.coregraphics.* is refused), so the Dock reads the
// original first and registers it back on exit. Art = SL CoreGraphics' _CGXWaitCursor: 6 frames of 32x32 BGRA premultiplied,
// hot spot 15,13, 1/30 s (its system cursor table). SL has no 2x frames: WindowServer scales the 1x on Retina.
typedef CGError (*bb_reg_fn)(int, const char *, bool, bool, CGSize, CGPoint, NSUInteger, CFArrayRef, int *, CGFloat);
typedef CGError (*bb_copy_fn)(int, const char *, CGSize *, CGPoint *, NSUInteger *, CGFloat *, CFArrayRef *);
typedef kern_return_t (*bb_stub_fn)(mach_port_t, const char *, unsigned, unsigned, float, float, float, float, unsigned, float, const int32_t *, unsigned, const void *, unsigned, int *);
static const char kBBName[128] = "com.apple.coregraphics.Wait";
static int (*bb_cid)(void);
static mach_port_t (*bb_port)(int);
static bb_stub_fn bb_stub;
static struct { CGSize size; CGPoint hot; NSUInteger frames; CGFloat dur; CFArrayRef imgs; } bb_orig;

static void *bb_bl(const uint32_t *i) { return (*i & 0xFC000000) == 0x94000000 ? (void *)((uintptr_t)i + (intptr_t)((int32_t)(*i << 6) >> 6) * 4) : NULL; }
static BOOL bb_resolve(bb_reg_fn reg) {                    // the wrapper caps frames at 24, Sequoia's Wait has 30: the put-back calls its MIG stub (15.8.3 24H241 layout, checked)
    static const uint32_t pro[4] = { 0xd503237f, 0x6db733ed, 0x6d012beb, 0x6d0223e9 };
    const uint32_t *a = ptrauth_strip((const uint32_t *)(void *)reg, ptrauth_key_function_pointer);
    void *port = bb_bl(a + 0x2c8 / 4), *stub = bb_bl(a + 0x304 / 4);
    if (memcmp(a, pro, 16) || !port || !stub || memcmp(stub, pro, 16) || ((const uint32_t *)port)[0] != 0xd503237f || ((const uint32_t *)port)[1] != 0xd10103ff) return NO;
    bb_port = (mach_port_t (*)(int))ptrauth_sign_unauthenticated(port, ptrauth_key_function_pointer, 0);
    bb_stub = (bb_stub_fn)ptrauth_sign_unauthenticated(stub, ptrauth_key_function_pointer, 0);
    return YES;
}
static NSData *bb_raw(CGImageRef im) { return CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(im))); }

__attribute__((destructor)) static void bb_revert(void) {
    if (!bb_orig.imgs) return;
    @autoreleasepool {
        CFIndex n = CFArrayGetCount(bb_orig.imgs);
        if (n > 16) return;
        NSMutableData *px = [NSMutableData data]; int32_t desc[4 * 16];
        for (CFIndex i = 0; i < n; i++) {
            CGImageRef im = (CGImageRef)CFArrayGetValueAtIndex(bb_orig.imgs, i);
            int32_t w = (int32_t)CGImageGetWidth(im), h = (int32_t)CGImageGetHeight(im);
            if (CGImageGetBitmapInfo(im) != (kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little) || CGImageGetBitsPerPixel(im) != 32 || CGImageGetBytesPerRow(im) != (size_t)w * 4) return;
            desc[i * 4] = w; desc[i * 4 + 1] = h; desc[i * 4 + 2] = (int32_t)(px.length / 4); desc[i * 4 + 3] = w * h;
            [px appendData:bb_raw(im)];
        }
        int seed = 0;
        kern_return_t r = bb_stub(bb_port(bb_cid()), kBBName, 1, 0, bb_orig.size.width, bb_orig.size.height, bb_orig.hot.x, bb_orig.hot.y, (unsigned)bb_orig.frames,
                                  (float)bb_orig.dur, desc, (unsigned)n * 4, px.bytes, (unsigned)(px.length / 4), &seed);
        NSLog(@"tpsbeachball: exit, Sequoia's wait cursor put back (%d)", r);
    }
}

static CGError bb_put(bb_reg_fn reg, NSData *sl) {
    CGDataProviderRef p = CGDataProviderCreateWithCFData((__bridge CFDataRef)sl);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGImageRef im = CGImageCreate(32, 32 * 6, 8, 32, 32 * 4, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little, p, NULL, false, kCGRenderingIntentDefault);
    CFArrayRef imgs = CFArrayCreate(NULL, (const void **)&im, 1, &kCFTypeArrayCallBacks);
    int seed = 0;
    CGError e = reg(bb_cid(), kBBName, true, false, CGSizeMake(32, 32), CGPointMake(15, 13), 6, imgs, &seed, 0.033333335f);
    CFRelease(imgs); CGImageRelease(im); CGColorSpaceRelease(cs); CGDataProviderRelease(p);
    return e;
}

void beachball_install(void) {
    bb_reg_fn reg = (bb_reg_fn)dlsym(RTLD_DEFAULT, "SLSRegisterCursorWithImages");
    bb_copy_fn copy = (bb_copy_fn)dlsym(RTLD_DEFAULT, "SLSCopyRegisteredCursorImages");
    bb_cid = (int (*)(void))dlsym(RTLD_DEFAULT, "SLSMainConnectionID");
    if (!reg || !copy || !bb_cid || !bb_resolve(reg)) { NSLog(@"tpsbeachball: SkyLight differs, not installed (no way to put Sequoia's back)"); return; }
    NSData *sl = [NSData dataWithContentsOfFile:[st_art_dir() stringByAppendingPathComponent:@"wait-CoreGraphics-CGXWaitCursor.bgra"]];
    if (sl.length != 6 * 32 * 32 * 4) { NSLog(@"tpsbeachball: art missing, not installed"); return; }
    CGSize sz; CGPoint hot; NSUInteger fr = 0; CGFloat dur = 0; CFArrayRef was = NULL;
    if (copy(bb_cid(), kBBName, &sz, &hot, &fr, &dur, &was) || !was || !CFArrayGetCount(was)) { NSLog(@"tpsbeachball: can't read the wait cursor, not installed"); if (was) CFRelease(was); return; }
    BOOL ours = fr == 6 && CFArrayGetCount(was) == 1 && [bb_raw((CGImageRef)CFArrayGetValueAtIndex(was, 0)) isEqualToData:sl];   // an earlier Dock's, left by a crash
    CGError e = bb_put(reg, sl);
    if (!e && !ours) bb_orig = (typeof(bb_orig)){ sz, hot, fr, dur, was }; else CFRelease(was);
    CGSize s2; CGPoint h2; NSUInteger f2 = 0; CGFloat d2 = 0; CFArrayRef back = NULL;
    BOOL ok = !e && !copy(bb_cid(), kBBName, &s2, &h2, &f2, &d2, &back) && back && CFArrayGetCount(back) == 1 && f2 == 6 && d2 == (CGFloat)0.033333335f
           && CGSizeEqualToSize(s2, CGSizeMake(32, 32)) && CGPointEqualToPoint(h2, CGPointMake(15, 13)) && [bb_raw((CGImageRef)CFArrayGetValueAtIndex(back, 0)) isEqualToData:sl];
    if (back) CFRelease(back);
    NSLog(@"tpsbeachball: SL wait cursor %@ (register %d, read back %@); Sequoia's %@", ok ? @"installed" : @"FAILED", e, ok ? @"6 x 32x32 hot 15,13 1/30 s" : @"wrong",
          bb_orig.imgs ? [NSString stringWithFormat:@"(%lu frames %gx%g) kept for exit", (unsigned long)fr, sz.width, sz.height] : @"not kept (already SL)");
    if (!ok) return;
    static int tok;                                // back from a fast user switch: WindowServer rebuilt the table (CGSessionMovedOnConsole), register again
    notify_register_dispatch(kCGNotifyGUIConsoleSessionChanged, &tok, dispatch_get_main_queue(), ^(int t) {
        NSDictionary *d = CFBridgingRelease(CGSessionCopyCurrentDictionary());
        if (![d[(__bridge NSString *)kCGSessionOnConsoleKey] boolValue]) return;
        for (int s = 1; s <= 4; s += 3)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, s * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ NSLog(@"tpsbeachball: back on console, SL wait cursor registered again (%d)", bb_put(reg, sl)); });
    });
}

#pragma mark - osd

typedef struct { long long type; unsigned filled, total; BOOL locked, chiclets, valid; } OSDShow;
typedef struct { const char *glyph, *overlay; BOOL dim, meter, client; } OSDKind;   // client: glyph is the caller's PDF path
static OSDShow osd_now;                                                    // main queue
static NSString *osd_said, *osd_path;                                      // main queue: withText / AtPath
typedef struct CGStyle *CGStyleRef;
typedef struct { unsigned version; CGFloat elevation, azimuth, ambient, height, radius, saturation; } CGShadowStyle;
CGStyleRef CGStyleCreateShadow(const CGShadowStyle *);
void CGStyleRelease(CGStyleRef);
void CGContextSetStyle(CGContextRef, CGStyleRef);
static const NSSize kOSDSL = {211, 206}, kOSDStock = {200, 200};
static char kOSDView, kOSDMask;
static BOOL osd_sl_size(NSSize z) { return z.height == kOSDSL.height && (z.width == kOSDSL.width || z.width == kOSDSL.width + 1); }

static BOOL osd_kind(long long t, OSDKind *k) {                            // OSDGraphicType -> SL's kind
    switch (t) {
        case 1: case 2: case 7: case 8: *k = (OSDKind){"brightness", NULL, NO, YES}; return YES;         // 1: -9, Option+Shift -1 (10.6.8); 2: -10/-2 locked; 7/8: -11/-12
        case 3: case 5: case 23: *k = (OSDKind){"volume", NULL, NO, YES}; return YES;                    // -5/-7/-32
        case 4: *k = (OSDKind){"mute", NULL, NO, YES}; return YES;                                       // -6
        case 16: *k = (OSDKind){"mute", NULL, NO, NO}; return YES;                                       // -24
        case 17: *k = (OSDKind){"volume", NULL, NO, NO}; return YES;                                     // -25
        case 21: *k = (OSDKind){"mute", "cantmute", YES, YES}; return YES;                               // -30
        case 22: *k = (OSDKind){"volume", "cantvol", YES, YES}; return YES;                              // -31
        case 11: case 25: *k = (OSDKind){"kbright", NULL, NO, YES}; return YES;                          // -15
        case 12: case 26: *k = (OSDKind){"kbrightoff", NULL, NO, YES}; return YES;                       // -16
        case 13: case 27: *k = (OSDKind){"kbright", "kbrightsat", YES, YES}; return YES;                 // -17
        case 14: case 28: *k = (OSDKind){"kbrightoff", "kbrightoffsat", YES, YES}; return YES;           // -18
        case 6: *k = (OSDKind){"eject", NULL, NO, NO}; return YES;                                       // -8
        case 15: *k = (OSDKind){"ajar", NULL, NO, NO}; return YES;                                       // -23
        case 9: *k = (OSDKind){"airport", NULL, NO, NO}; return YES;                                     // -13
        case 10: *k = (OSDKind){"airport", "airportout", YES, NO}; return YES;                           // -14
        default: return NO;
    }
}

static BOOL osd_kind_path(NSString *p, OSDKind *k) {                       // Sequoia's BezelServices plugins send their Bt*.pdf
    NSString *b = p.lastPathComponent.stringByDeletingPathExtension;
    if ([b hasPrefix:@"BtMouse"]) *k = (OSDKind){"btmouse"};               // + BtMouseRev: SL 10.6.0 drew one mouse (-19/-20)
    else if ([b isEqualToString:@"BtKeyboard"]) *k = (OSDKind){"btkeyboard"};   // -21/-22
    else if ([p.pathExtension.lowercaseString isEqualToString:@"pdf"]) *k = (OSDKind){p.fileSystemRepresentation, NULL, NO, NO, YES};   // BtTrackpad...: SL had none
    else return NO;
    return YES;
}

static CGPDFPageRef osd_page(const char *name) {                           // bundle osd-<name>.pdf = SL's BezelUI/HiDPI/<Name>.pdf, or an absolute path
    static NSMutableDictionary *docs;
    if (!docs) docs = [NSMutableDictionary new];
    NSString *n = @(name);
    id d = docs[n];
    if (!d) {
        NSURL *u = [NSURL fileURLWithPath:*name == '/' ? n : [NSString stringWithFormat:@"%@/osd-%@.pdf", st_art_dir(), n]];
        CGPDFDocumentRef doc = CGPDFDocumentCreateWithURL((__bridge CFURLRef)u);
        static BOOL told;
        if (!doc) { if (!told) NSLog(@"tpsosd: art %@ unreadable: Sequoia's bezel", u.path); told = YES; return NULL; }
        docs[n] = d = (__bridge_transfer id)doc;
    }
    return CGPDFDocumentGetPage((__bridge CGPDFDocumentRef)d, 1);
}

static void osd_pdf(CGContextRef c, CGPDFPageRef p, CGFloat x, CGFloat y, CGFloat s) {
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, x * s, y * s);
    CGContextScaleCTM(c, s, s);
    CGContextDrawPDFPage(c, p);
    CGContextRestoreGState(c);
}

static void osd_round(CGContextRef c, CGRect r, CGFloat rad) {             // 0x1000023c6: four arcs from the right edge's middle
    CGFloat w = r.size.width / rad, h = r.size.height / rad;
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, r.origin.x, r.origin.y);
    CGContextScaleCTM(c, rad, rad);
    CGContextBeginPath(c);
    CGContextMoveToPoint(c, w, h * 0.5);
    CGContextAddArcToPoint(c, w, h, w * 0.5, h, 1);
    CGContextAddArcToPoint(c, 0, h, 0, h * 0.5, 1);
    CGContextAddArcToPoint(c, 0, 0, w * 0.5, 0, 1);
    CGContextAddArcToPoint(c, w, 0, w, h * 0.5, 1);
    CGContextClosePath(c);
    CGContextRestoreGState(c);
    CGContextFillPath(c);
}

static CGRect osd_seg(int i, CGFloat s) { return CGRectMake((34 + 9 * i) * s, 28 * s, 7 * s, 9 * s); }

static void osd_bar(CGContextRef c, unsigned value, unsigned max, CGFloat s, CGColorRef sh) {   // 0x100001ff4
    CGRect bg = CGRectMake(32 * s, 24 * s, 146 * s, 17 * s);
    CGContextClearRect(c, bg);
    CGContextSetRGBFillColor(c, 0, 0, 0, 0.15);
    CGContextFillRect(c, bg);
    float v = (float)value / max * 16.f, frac = 0;
    int full = 16, empty = 0;
    if (v <= 16) { full = (int)floorf(v); frac = v - floorf(v); empty = 16 - (int)ceilf(v); }
    CGContextSaveGState(c);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -s), 2 * s, sh);
    for (int i = 0; i < full; i++) CGContextFillRect(c, osd_seg(i, s));
    CGContextRestoreGState(c);
    if (frac > 0) {                                                        // an empty square, then a white sliver floor(frac * 7) wide
        CGRect r = osd_seg(full, s);
        CGContextSaveGState(c);
        CGContextSetRGBFillColor(c, 0, 0, 0, 0.58);
        CGContextClearRect(c, r);
        CGContextFillRect(c, r);
        r.size.width = floor(frac * 7) * s;
        CGContextSetRGBFillColor(c, 1, 1, 1, 1);
        CGContextSetShadowWithColor(c, CGSizeMake(0, -s), 2 * s, sh);
        CGContextFillRect(c, r);
        CGContextRestoreGState(c);
    }
    CGContextSetRGBFillColor(c, 0, 0, 0, 0.58);
    for (int i = 15; i > 15 - empty; i--) { CGContextClearRect(c, osd_seg(i, s)); CGContextFillRect(c, osd_seg(i, s)); }
}

static void osd_fill(CGContextRef c, CGPDFPageRef p, CGRect plate, CGFloat x, CGFloat y, CGFloat gray, CGFloat alpha, CGFloat s) {   // p's coverage as an image mask
    size_t w = (size_t)plate.size.width, h = (size_t)plate.size.height;
    CGContextRef m = CGBitmapContextCreate(NULL, w, h, 8, w, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!m) return;
    CGContextScaleCTM(m, s, s);
    CGContextTranslateCTM(m, x, y);
    CGContextDrawPDFPage(m, p);
    CGImageRef a = CGBitmapContextCreateImage(m);
    CGFloat decode[2] = {1, 0};
    CGImageRef mask = a ? CGImageMaskCreate(w, h, 8, 8, CGBitmapContextGetBytesPerRow(m), CGImageGetDataProvider(a), decode, false) : NULL;
    CGContextSaveGState(c);
    CGContextSetRGBFillColor(c, gray, gray, gray, alpha);
    if (mask) CGContextDrawImage(c, plate, mask);
    CGContextRestoreGState(c);
    CGImageRelease(mask); CGImageRelease(a); CGContextRelease(m);
}

static CTLineRef osd_line(NSString *t, CGFloat pt) {
    CTFontRef f = CTFontCreateWithName(CFSTR("LucidaGrande"), pt, NULL);
    CTLineRef l = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:t attributes:@{(id)kCTFontAttributeName: (__bridge id)f, (id)kCTForegroundColorFromContextAttributeName: @YES}]);
    CFRelease(f);
    return l;
}

static void osd_text(CGContextRef c, NSString *t, CGFloat base, CGFloat s) {   // 0x100002a88: Lucida Grande 18 white, CGStyle shadow, centred on 211
    CGShadowStyle st = {0, 45, 90, 0.15, s, 4 * s, 1};
    CGStyleRef sty = CGStyleCreateShadow(&st);
    CGContextSaveGState(c);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGContextSetStyle(c, sty);
    CTLineRef l = osd_line(t, 18 * s);
    CGRect b = CTLineGetImageBounds(l, c);
    if (ceil(CGRectGetMaxX(b)) - floor(CGRectGetMinX(b)) >= 201 * s) { CFRelease(l); l = osd_line(t, 12 * s); b = CTLineGetImageBounds(l, c); }   // ATSUI's default 12 (SL at 1x)
    CGContextSetTextDrawingMode(c, kCGTextFill);
    CGContextSetTextPosition(c, 211 * s * 0.5 - ceil(CGRectGetMaxX(b)) * 0.5, base * s);
    CTLineDraw(l, c);
    CFRelease(l);
    CGContextRestoreGState(c);
    CGStyleRelease(sty);
}

// 0x100002607 + the bar, at SL's 1x look scaled by s; total 0 = no meter; text at baseline base = MIG 503
static CGImageRef osd_image(OSDKind k, BOOL locked, unsigned filled, unsigned total, NSString *text, CGFloat base, CGFloat s) {
    CGPDFPageRef glyph = osd_page(k.glyph), over = k.overlay ? osd_page(k.overlay) : NULL, lock = locked ? osd_page("lock") : NULL;
    if (!glyph || (k.overlay && !over) || (locked && !lock)) return NULL;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, (size_t)lround(211 * s), (size_t)lround(206 * s), 8, 0, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!c) return NULL;
    CGColorRef sh = CGColorCreateSRGB(0, 0, 0, 0.55);
    CGRect plate = CGRectMake(0, 0, 212 * s, 207 * s);                       // w + 1, h + 1: the top and right edges overhang
    CGContextSaveGState(c);
    CGContextSetRGBFillColor(c, 0, 0, 0, 0.15);
    osd_round(c, plate, 25 * s);
    CGContextSetShadowWithColor(c, CGSizeMake(0, -s), 2 * s, sh);
    if (k.dim) osd_fill(c, glyph, plate, 0, 0, 0, 0.15, s);                // painted black 0.15
    else if (k.client) osd_fill(c, glyph, plate, 20.5, 30, 1, 1, s);       // white, a 170 pt page centred on SL's Bt*/AirportRange ink (105.5, 115)
    else osd_pdf(c, glyph, 0, 0, s);
    if (over) osd_pdf(c, over, 0, 0, s);
    CGContextRestoreGState(c);
    if (text.length) osd_text(c, text, base, s);
    if (lock) {                                                            // 0x10000223e: Lock.pdf in {96, 2, 20, 23}, its own shadow
        CGColorRef sh6 = CGColorCreateSRGB(0, 0, 0, 0.6);
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeMake(0, -s), s, sh6);
        osd_pdf(c, lock, 96, 2, s);
        CGContextRestoreGState(c);
        CGColorRelease(sh6);
    }
    if (total) osd_bar(c, filled, total, s, sh);
    CGColorRelease(sh);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return img;
}

static NSRect osd_frame(NSWindow *w, BOOL sl) {                            // Sequoia: x = max((W - 200) / 2, 0); SL: (W - 211) / 2; both y 140
    CGFloat W = sl ? kOSDSL.width : kOSDStock.width, H = sl ? kOSDSL.height : kOSDStock.height, k = w.backingScaleFactor > 0 ? w.backingScaleFactor : 1;
    NSRect f = w.frame;
    if (!w.screen) return NSMakeRect(floor((NSMidX(f) - W / 2) * k) / k, NSMinY(f), W, H);
    NSRect s = w.screen.frame;
    return NSMakeRect(NSMinX(s) + (sl ? floor((NSWidth(s) - W) / 2 * k) / k : MAX((NSWidth(s) - W) / 2, 0)), NSMinY(s) + 140, W, H);
}

static NSImage *osd_clear(void) {
    static NSImage *clear;
    if (!clear) clear = [NSImage imageWithSize:NSMakeSize(1, 1) flipped:NO drawingHandler:^BOOL(NSRect r) { return YES; }];
    return clear;
}

@interface TPSOSDView : NSView
@property (strong) id art;
@end
@implementation TPSOSDView
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer { self.layer.contents = self.art; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
@end

static void osd_log(NSString *s) {                                         // once per change: a kind, not every level
    static NSString *last;
    if (![s isEqualToString:last]) { last = s; NSLog(@"tpsosd: %@", s); }
}

static NSVisualEffectView *osd_effect(NSWindow *w) { return [w.contentView isKindOfClass:NSVisualEffectView.class] ? (NSVisualEffectView *)w.contentView : nil; }

static void osd_unstyle(NSWindow *w) {                                     // hand Sequoia its bezel back, as it left it
    NSVisualEffectView *e = osd_effect(w);
    if (e.maskImage != osd_clear()) return;
    [objc_getAssociatedObject(w, &kOSDView) removeFromSuperview];
    for (NSView *v in e.subviews) v.hidden = NO;
    id m = objc_getAssociatedObject(w, &kOSDMask);
    e.maskImage = m == NSNull.null ? nil : m;
    NSSize was = w.frame.size;
    if (!osd_sl_size(was)) return;
    [w setFrame:osd_frame(w, NO) display:NO];
    for (NSView *v in e.subviews) if (NSEqualSizes(v.frame.size, was)) {   // a glyph (and its overlay) built in our frame mid-show
        v.frame = e.bounds;
        for (NSView *o in v.subviews) if (NSEqualSizes(o.frame.size, was)) o.frame = v.bounds;
    }
}

static void osd_apply(NSWindow *w) {
    NSVisualEffectView *e = osd_effect(w);
    NSSize z = w.frame.size;
    CGFloat s = w.backingScaleFactor > 0 ? w.backingScaleFactor : 2;
    OSDKind k;
    BOOL ours = e && (NSEqualSizes(z, kOSDStock) || osd_sl_size(z)) && osd_now.valid && (osd_path ? osd_kind_path(osd_path, &k) : osd_kind(osd_now.type, &k));
    CGImageRef img = NULL;
    if (ours) {                                                            // SL: whole squares, rintf(level * 16), but exact for -1/-2/-7/-32 (1, 2, 5, 23); -30 always full
        unsigned f = osd_now.filled, n = osd_now.chiclets && k.meter ? osd_now.total : 0;
        long long t = osd_now.type;                                        // 1/2 plain steps land on 1/16: -9's whole squares either way
        if (n && t != 1 && t != 2 && t != 5 && t != 23) { f = t == 21 ? 16 : (unsigned)lrintf((float)f / n * 16); n = 16; }
        img = osd_image(k, osd_now.locked, f, n, osd_said, !osd_path && (t == 9 || t == 10) ? 34 : 26, s);   // MIG 503: -13/-14 at 34
    }
    NSString *what = osd_path ? [@"path " stringByAppendingString:osd_path.lastPathComponent] : [NSString stringWithFormat:@"type %lld %s", osd_now.type, osd_now.chiclets ? "meter" : osd_said ? "text" : "plain"];
    osd_log(osd_now.valid ? [NSString stringWithFormat:@"%@ -> %s", what, img ? (k.client ? "client art" : k.glyph) : "Sequoia's"] : @"no XPC kind (full-screen) -> Sequoia's");
    if (!img) { osd_unstyle(w); return; }
    TPSOSDView *mine = objc_getAssociatedObject(w, &kOSDView);
    if (!mine) {
        mine = [[TPSOSDView alloc] initWithFrame:e.bounds];
        mine.wantsLayer = YES;
        objc_setAssociatedObject(w, &kOSDView, mine, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (e.maskImage != osd_clear()) {
        objc_setAssociatedObject(w, &kOSDMask, e.maskImage ?: NSNull.null, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        e.maskImage = osd_clear();
    }
    NSRect f = osd_frame(w, YES), g = f;                                   // AppKit keeps window origins on whole points: a 2x
    g.origin.x = floor(NSMinX(f));                                         // screen's x.5 widens the window by 1, the bezel sits in it
    if (NSMinX(f) > NSMinX(g)) g.size.width += 1;
    if (!NSEqualRects(w.frame, g)) [w setFrame:g display:NO];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSView *v in e.subviews) if (v != mine && !v.hidden) v.hidden = YES;   // removeAll rebuilds them on a type change
    if (e.subviews.lastObject != mine) [e addSubview:mine positioned:NSWindowAbove relativeTo:nil];
    mine.frame = NSMakeRect(NSMinX(f) - NSMinX(g), 0, kOSDSL.width, kOSDSL.height);
    mine.art = (__bridge_transfer id)img;
    mine.layer.contentsScale = s;
    mine.layer.contents = mine.art;
    [CATransaction commit];
}

@interface TPS_OSDRoundWindow : NSWindow @end
@implementation TPS_OSDRoundWindow
- (void)makeKeyAndOrderFront:(id)sender {                                  // every show path, after setGraphic/setChiclets
    @try { osd_apply(self); } @catch (NSException *x) { NSLog(@"tpsosd: apply threw %@: %@", x.name, x.reason); }
    ZKOrig(void, sender);
}
- (id)_cornerMask {                                                         // Sequoia's r18 window shape nicks SL's r25 plate at the corner
    return osd_effect(self).maskImage == osd_clear() ? nil : ZKOrig(id);
}
- (void)orderOut:(id)sender {                                              // the fade's end: Sequoia builds the next tree in its own frame
    ZKOrig(void, sender);
    @try { osd_unstyle(self); } @catch (NSException *x) { NSLog(@"tpsosd: unstyle threw %@: %@", x.name, x.reason); }
}
@end

// The XPC thunks hop to the main queue (DispatchQueue.main.async); blocks queued around them bracket that one show.
static void osd_mark(OSDShow s, NSString *said, NSString *path) { dispatch_async(dispatch_get_main_queue(), ^{ osd_now = s; osd_said = said; osd_path = path; }); }
static void osd_unmark(void) { dispatch_async(dispatch_get_main_queue(), ^{ osd_now.valid = NO; osd_said = osd_path = nil; }); }

@interface TPS_OSDUIHelper : NSObject @end
@implementation TPS_OSDUIHelper
- (void)showImage:(long long)t onDisplayID:(unsigned int)d priority:(unsigned int)p msecUntilFade:(unsigned int)ms filledChiclets:(unsigned int)f totalChiclets:(unsigned int)n locked:(BOOL)l {
    osd_mark((OSDShow){t, f, n, l, YES, YES}, nil, nil);
    ZKOrig(void, t, d, p, ms, f, n, l);
    osd_unmark();
}
- (void)showImage:(long long)t onDisplayID:(unsigned int)d priority:(unsigned int)p msecUntilFade:(unsigned int)ms {
    osd_mark((OSDShow){t, 0, 0, NO, NO, YES}, nil, nil);
    ZKOrig(void, t, d, p, ms);
    osd_unmark();
}
- (void)showImage:(long long)t onDisplayID:(unsigned int)d priority:(unsigned int)p msecUntilFade:(unsigned int)ms withText:(NSString *)s {
    osd_mark((OSDShow){t, 0, 0, NO, NO, YES}, [s copy], nil);
    ZKOrig(void, t, d, p, ms, s);
    osd_unmark();
}
- (void)showImageAtPath:(NSString *)path onDisplayID:(unsigned int)d priority:(unsigned int)p msecUntilFade:(unsigned int)ms withText:(NSString *)s {
    osd_mark((OSDShow){0, 0, 0, NO, NO, YES}, [s copy], [path copy]);
    ZKOrig(void, path, d, p, ms, s);
    osd_unmark();
}
@end

void osd_install(void) {                                                   // sandboxed process: logs via NSLog only
    Class win = objc_getClass("_TtC11OSDUIHelper14OSDRoundWindow"), xpc = objc_getClass("_TtC11OSDUIHelper11OSDUIHelper");
    struct { Class c; const char *sel, *enc; } need[] = {                  // OSDUIHelper 3787 (15.8.3); anything else = Sequoia's bezel
        {win, "makeKeyAndOrderFront:", "v24@0:8@16"}, {win, "orderOut:", "v24@0:8@16"}, {win, "_cornerMask", "@16@0:8"},
        {xpc, "showImage:onDisplayID:priority:msecUntilFade:filledChiclets:totalChiclets:locked:", "v48@0:8q16I24I28I32I36I40B44"},
        {xpc, "showImage:onDisplayID:priority:msecUntilFade:", "v36@0:8q16I24I28I32"},
        {xpc, "showImage:onDisplayID:priority:msecUntilFade:withText:", "v44@0:8q16I24I28I32@36"},
        {xpc, "showImageAtPath:onDisplayID:priority:msecUntilFade:withText:", "v44@0:8@16I24I28I32@36"},
    };
    for (size_t i = 0; i < sizeof need / sizeof *need; i++) {
        Method m = need[i].c ? class_getInstanceMethod(need[i].c, sel_registerName(need[i].sel)) : NULL;
        const char *t = m ? method_getTypeEncoding(m) : NULL;
        if (!t || strcmp(t, need[i].enc)) {
            NSLog(@"tpsosd: %s %s is %s (want %s), not hooking", need[i].c ? class_getName(need[i].c) : "(no class)", need[i].sel, t ?: "missing", need[i].enc);
            return;
        }
    }
    static const char *art[] = {"volume", "mute", "brightness", "lock", "cantvol", "cantmute", "kbright", "kbrightoff", "kbrightsat", "kbrightoffsat", "eject", "ajar", "airport", "airportout", "btmouse", "btkeyboard"};
    int got = 0;
    for (size_t i = 0; i < sizeof art / sizeof *art; i++) got += osd_page(art[i]) != NULL;
    if (got < (int)(sizeof art / sizeof *art)) { NSLog(@"tpsosd: art %d/%zu in %@, not hooking", got, sizeof art / sizeof *art, st_art_dir()); return; }
    @try {
        BOOL w = ZKSwizzle(TPS_OSDRoundWindow, _TtC11OSDUIHelper14OSDRoundWindow), x = w && ZKSwizzle(TPS_OSDUIHelper, _TtC11OSDUIHelper11OSDUIHelper);
        NSLog(@"tpsosd: window %s, xpc %s, art %d/%zu in %@", w ? "hooked" : "FAILED", x ? "hooked" : "FAILED", got, sizeof art / sizeof *art, st_art_dir());
    } @catch (NSException *e) { NSLog(@"tpsosd: install threw %@: %@", e.name, e.reason); }
}
