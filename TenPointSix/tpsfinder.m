// TenPointSix: Finder's surfaces, in one file (the pieces meant to go global keep their own: titlebar.m, growbox.m, coverflow.swift).
// Sections in install order: imagekit (gallery), columnview, infowindow, bottombar, sidebar, toolbar, listview, quicklook, scopebar, then aboutmac (System Information) and stacks (the Dock), each gated by its own process.

#import <Cocoa/Cocoa.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreServices/CoreServices.h>
#import <IOKit/IOKitLib.h>
#import <sys/sysctl.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "growbox.h"
#import "titlebar.h"
#import "tpsfinder.h"

#pragma mark - imagekit

// TenPointSix: replace Finder's Gallery (⌘4) content with an SL Cover Flow mirror. One arm64e dylib,
// ammonia-injected, ZKSwizzle-hooked into the gallery VC. Details: changelog/worklog.

static NSString *const kMountID = @"TPS.imagekit.coverflow";
static const void *kSigKey     = &kSigKey;      // assoc key: folder|hidden signature of the last load (NSString)
static const void *kPendingKey = &kPendingKey;  // assoc key: a deferred sync is queued      (BOOL)
static const void *kSelOnlyKey = &kSelOnlyKey;  // assoc key: pending sync is selection-only  (BOOL)
static const void *kSelKey     = &kSelKey;      // assoc key: last Finder selection idx pushed (NSNumber)

// Pure-C file logger (unified log doesn't capture this injected dylib in Finder; dyld-init safe).
#define TPS_LOGPATH "/tmp/tenpointsix-debug.log"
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

// mirror Finder's gallery nodes -> carousel; rebuild only when the folder^count signature changes
static void tps_sync(id vc, NSView *carousel, BOOL selectionOnly) {
    BOOL rebuilt = NO;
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
        if (![objc_getAssociatedObject(carousel, kSigKey) isEqual:sig]) {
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
                [TPSCarousel loadItems:carousel urls:urls];
            }
            tps_logf([NSString stringWithFormat:@"load: %@ %lu rows %.0f ms (target %@, window %@)", folder ? folder.lastPathComponent : @"<finder items>",
                      (unsigned long)[TPSCarousel rootCount:carousel], (CFAbsoluteTimeGetCurrent() - t0) * 1000, target.path ?: target, restorable.path]);
            objc_setAssociatedObject(carousel, kSigKey, sig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            rebuilt = YES;
        }
    }
    // Finder -> carousel selection; push only on change (signature) or rebuild, which also skips our own echo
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
        [TPSCarousel setSelectedURLs:carousel urls:urls active:urls.firstObject];   // none = the top item
    }
}

static void tps_mount_pass(id vc, int tries);
// one deferred mount+sync per runloop turn (the VC's view isn't parented synchronously in the hooks),
// coalesced per VC; also lands after Finder's layout pass (no surgery inside a constraint critical section)
static void tps_schedule(id vc, BOOL selectionOnly) {
    if ([objc_getAssociatedObject(vc, kPendingKey) boolValue]) {
        if (!selectionOnly) objc_setAssociatedObject(vc, kSelOnlyKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;                                                // already queued this turn — merged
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
    return menu;
}

// Finder's node actions for the overlay. open = Finder's double-click (openSelectedNodes:modifiers:allowTabs: — ⌘ new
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

// Do NOT hook updateLayoutGuideRelatedConstraintsIfNeeded — it runs inside Finder's constraint critical
// section; view surgery there = uncatchable AutoLayout re-entrancy.

- (void)aboutToTearDown {   // un-hide + remove before ZKOrig, while valid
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
// search — no directory to watch) rebuild from them. Added onto the gallery class with Finder's own runtime type
// encoding (the C++ change struct isn't in any header), calling the inherited implementation through.
static IMP tps_items_orig[2];
static void tps_items_changed(id self, SEL _cmd, const void *change, int k) {
    if (tps_items_orig[k]) ((void (*)(id, SEL, const void *))tps_items_orig[k])(self, _cmd, change);
    @try {
        NSView *car = tps_mounted(self);
        if (car && [objc_getAssociatedObject(car, kSigKey) hasPrefix:@"nodes|"]) {
            objc_setAssociatedObject(car, kSigKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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

// TenPointSix: SL column view (⌘3) — Finder's own TColumnView (NSBrowser) restyled in place, so navigation, keys,
// drag and drop, spring-loading, rename and Quick Look stay Finder's. Geometry and colours measured off the SL VM.

static void cv_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static const CGFloat kColRow = 18, kColBand = 17;   // SL: 18-pt pitch, 17-pt selection band
static const CGFloat kFinderWidth = 245, kWidth = 205;   // column widths: Finder's default → SL's (190 rows + 15 gutter)
static NSColor *cv_rgb(unsigned c) { return [NSColor colorWithSRGBRed:(c >> 16) / 255.0 green:((c >> 8) & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; }

static NSFont *cv_font(void) {
    static NSFont *f;
    if (!f) f = [NSFont fontWithName:@"LucidaGrande" size:12] ?: [NSFont systemFontOfSize:12];
    return f;
}

// a row's frame in SL's layout: icon at x6, name from x27, branch arrow 4 pt from the right edge, 5 pt down
static void cv_style_row(NSTableRowView *row) {
    CGFloat w = row.bounds.size.width;
    BOOL flip = row.isFlipped;
    for (NSView *v in row.subviews) {
        if ([v isKindOfClass:NSTableCellView.class]) {
            v.frame = NSMakeRect(6, 0, MAX(0, w - 6 - 13), kColRow);
        } else if ([v isKindOfClass:NSImageView.class]) {
            NSString *art = !row.selected ? @"column-arrow" : row.emphasized ? @"column-arrow-selected" : @"column-arrow-selected-gray";
            NSImageView *iv = (NSImageView *)v;
            iv.image = [TPSCarousel pixelArt:art];
            iv.imageScaling = NSImageScaleNone;
            iv.frame = NSMakeRect(w - 4 - 7, flip ? 5 : kColRow - 5 - 7, 7, 7);
        } else if (v.class == NSView.class) {
            v.hidden = YES;                                // Sequoia's rounded selection pill
        }
    }
}

@interface TPS_TColumnView : NSBrowser @end
@implementation TPS_TColumnView
- (void)setRowHeight:(CGFloat)h {
    @try { ZKOrig(void, kColRow); } @catch (__unused NSException *e) { ZKOrig(void, h); }   // matrix-delegate browsers refuse
}
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window) return;
    @try { if (self.rowHeight != kColRow) [self setRowHeight:kColRow]; } @catch (__unused NSException *e) {}
    for (NSView *v in self.subviews)                     // the browser's own scroll view: SL's horizontal scroller
        if ([v isKindOfClass:NSScrollView.class]) [TPSCarousel adoptLegacyScrollers:(NSScrollView *)v];
}
@end

// rows: Finder sizes them through the browser's per-row delegate (overriding NSBrowser.rowHeight) → SL's 18.
// Finder's default column width becomes SL's; a width the user dragged to stays
@interface TPS_TColumnViewController : NSObject @end
@implementation TPS_TColumnViewController
static double cv_finderRow;                              // Finder's normal row height (text/icon size dependent)
- (double)rowHeightForVariableIconAndText { cv_finderRow = ZKOrig(double); return kColRow; }
- (double)browser:(NSBrowser *)b heightOfRow:(long long)row inColumn:(long long)col {
    double h = ZKOrig(double, b, row, col);
    return h == cv_finderRow || h == kColRow ? kColRow : h;    // group headers keep theirs
}
- (double)preferredColumnWidth { double w = ZKOrig(double); return w == kFinderWidth ? kWidth : w; }
- (double)browser:(NSBrowser *)b shouldSizeColumn:(long long)c forUserResize:(BOOL)user toWidth:(double)w {
    double r = ZKOrig(double, b, c, user, w);
    return !user && r == kFinderWidth ? kWidth : r;
}
@end

@interface TPS_TBrowserTableView : NSTableView @end
@implementation TPS_TBrowserTableView
- (void)setStyle:(NSTableViewStyle)s { ZKOrig(void, NSTableViewStylePlain); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window) return;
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
// the preview column (SL's pane is its document) has no resize button in Sequoia: lay it out like the list columns —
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

@interface TPS_TColumnRowView : NSTableRowView @end
@implementation TPS_TColumnRowView
- (void)drawSelectionInRect:(NSRect)r {
    [cv_rgb(self.emphasized ? 0x3875d7 : 0xd4d4d4) setFill];
    NSRect b = self.bounds;
    NSRectFill(NSMakeRect(0, self.isFlipped ? 0 : b.size.height - kColBand, b.size.width, kColBand));
}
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
    BOOL flip = self.isFlipped;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    NSView *icon = self.imageView ?: nil;
    for (NSView *v in self.subviews) if (!icon && [v isKindOfClass:NSImageView.class] && NSMinX(v.frame) < 20) icon = v;   // the file's icon only
    if (icon) icon.frame = NSMakeRect(0, flip ? 0 : h - 16, 16, 16);
    for (NSView *v in self.subviews) if ([v isKindOfClass:NSTextField.class]) {
        NSTextField *t = (NSTextField *)v;
        if (t.font != cv_font()) t.font = cv_font();
        t.frame = NSMakeRect(21, flip ? 1 : h - 1 - 16, MAX(0, w - 21 - tps_badge_room(self, t, 21)), 16);
    }
}
@end

// the preview column: SL's pane (columnview.swift) over Finder's, showing the column view's selected item. Only in
// column view — the same controller drives the ⇧⌘P preview pane elsewhere, which SL didn't have.
// the preview column: SL's pane (columnview.swift) becomes the column's document, showing the column view's selected
// item. Only in column view — the same controller drives the ⇧⌘P preview pane elsewhere, which SL didn't have. Once the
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
    struct { const char *name; BOOL ok; } r[7] = {
        {"TColumnView", objc_getClass("TColumnView") && ZKSwizzle(TPS_TColumnView, TColumnView)},
        {"TBrowserTableView", objc_getClass("TBrowserTableView") && ZKSwizzle(TPS_TBrowserTableView, TBrowserTableView)},
        {"TColumnRowView", objc_getClass("TColumnRowView") && ZKSwizzle(TPS_TColumnRowView, TColumnRowView)},
        {"TColumnCellView", objc_getClass("TColumnCellView") && ZKSwizzle(TPS_TColumnCellView, TColumnCellView)},
        {"_NSBrowserColumnView", objc_getClass("_NSBrowserColumnView") && ZKSwizzle(TPS__NSBrowserColumnView, _NSBrowserColumnView)},
        {"TColumnViewController", objc_getClass("TColumnViewController") && ZKSwizzle(TPS_TColumnViewController, TColumnViewController)},
        {"TColumnPreviewController", pc && tm && ZKSwizzle(TPS_TColumnPreviewController, TColumnPreviewController)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: column view"];
    for (int i = 0; i < 7; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    cv_log(m);
}

#pragma mark - infowindow

// TenPointSix: the body of Finder's Get Info window as SL drew it — Lucida Grande, SL's disclosure triangles (with their
// tween frames), separators, the selected section's bar, the Spotlight Comments box up top, the Label row, SL checkboxes,
// SL's value formats (POSIX Where, full dates, "… on disk (… bytes)"). Art: SL CoreUI ArtFile + VM pixels.

static void iw_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static BOOL iw_window(NSWindow *w) {
    static Class c;
    if (!c) c = objc_getClass("TInfoWindow");
    return c && [w isKindOfClass:c];
}
static BOOL iw_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static NSColor *iw_gray(int v) { return [NSColor colorWithSRGBRed:v / 255.0 green:v / 255.0 blue:v / 255.0 alpha:1]; }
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

// ---- disclosure buttons and checkboxes ----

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
static int iw_sl_bezel(NSButtonCell *c, NSView *v) {
    if (!iw_window(v.window)) return 0;
    if (iw_is(v, "TPrivsPopUpButton")) return 3;
    if (c.bezelStyle != NSBezelStyleRounded || iw_checkbox(c)) return 0;
    if ([c isKindOfClass:NSPopUpButtonCell.class]) return ((NSPopUpButtonCell *)c).pullsDown ? 0 : 2;
    return 1;
}
static BOOL iw_cell_drawn(NSButtonCell *c, NSView *v) { return iw_window(v.window) && (iw_disclosure(c) || iw_checkbox(c) || iw_sl_bezel(c, v)); }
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
static BOOL iw_sl_draw_bezel(NSButtonCell *c, NSRect f, NSView *v) {
    switch (iw_sl_bezel(c, v)) {
        case 1: iw_three(@"infopush", NSMakeRect(NSMinX(f) + 4, NSMinY(f) + floor((NSHeight(f) - 21) / 2), NSWidth(f) - 7, 21), 10, 12); return YES;   // the pill 87 of 97
        case 2: iw_three(iw_active(v.window) ? @"infopopup-active" : @"infopopup-inactive", NSMakeRect(NSMinX(f) + 2, NSMinY(f) + floor((NSHeight(f) - 23) / 2), NSWidth(f) - 2, 23), 7, 26); return YES;
        case 3: {
            for (NSView *s in v.subviews) if (iw_is(s, "NSPopUpIndicatorView") && s.alphaValue > 0) s.alphaValue = 0;   // Sequoia's chevron
            iw_art(@"privs-arrows", NSMakeRect(NSMinX(f) + 2, NSMinY(f) + floor((NSHeight(f) - 11) / 2), 5, 11), c.isEnabled ? 1 : 0.5);
            return YES;
        }
    }
    return NO;
}

@interface TPS_NSButtonCell_info : NSButtonCell @end
@implementation TPS_NSButtonCell_info
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return iw_window(self.controlView.window) ? YES : ZKOrig(BOOL); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return iw_cell_drawn(self, v) ? NO : ZKOrig(BOOL, v); }   // the cell draws it all
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v { if (!iw_sl_draw_bezel(self, f, v)) ZKOrig(void, f, v); }
- (NSRect)drawTitle:(NSAttributedString *)title withFrame:(NSRect)f inView:(NSView *)v {   // Change All…: SL's Lucida 11 centred on the pill, caps 6
    NSView *cv = self.controlView ?: v;                                                         // under its top; grey disabled; never underlined
    if (iw_sl_bezel(self, cv) != 1) return ZKOrig(NSRect, title, f, v);
    NSFont *font = iw_lucida(11, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: self.isEnabled ? NSColor.blackColor : iw_gray(129)};
    NSRect b = cv.bounds; CGFloat w = ceil([title.string sizeWithAttributes:at].width);
    CGFloat pillTop = NSMinY(b) + floor((NSHeight(b) - 21) / 2) + 1, base = pillTop + 5 + font.capHeight;
    NSPoint p = NSMakePoint(round(NSMinX(b) + 4 + (NSWidth(b) - 7 - w) / 2), cv.isFlipped ? base - font.ascender : NSMaxY(b) - base + font.descender);
    [title.string drawAtPoint:p withAttributes:at];
    return NSMakeRect(p.x, p.y, w, font.ascender - font.descender);
}
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!iw_window(v.window)) return ZKOrig(void, f, v);
    if (iw_disclosure(self)) {
        NSRect a = NSMakeRect(NSMinX(f) + floor((NSWidth(f) - 13) / 2), NSMinY(f) + floor((NSHeight(f) - 13) / 2), 13, 13);
        return iw_art(iw_triangle(self, v), a, 1);
    }
    if (iw_checkbox(self)) {
        NSRect a = NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - 16) / 2), 14, 16);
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

// ---- the sharing table's header: SL's 17-pt cells, titles centred in Lucida 11 ----
static char kPressedColKey;
static BOOL iw_privs_readonly(NSTableView *t) {                  // SL greys the table when the item isn't yours to change
    id ds = t.dataSource; SEL o = NSSelectorFromString(@"posixOwnerID");
    if (![ds respondsToSelector:o]) return NO;
    uid_t me = getuid(); int owner = ((int (*)(id, SEL))objc_msgSend)(ds, o);
    return me != 0 && owner >= 0 && (uid_t)owner != me;
}
static BOOL iw_privs_header(NSTableHeaderView *h) { return [NSStringFromClass([h.tableView.delegate class]) hasPrefix:@"TPrivs"]; }
@interface TPS_NSTableHeaderView_info : NSTableHeaderView @end
@implementation TPS_NSTableHeaderView_info
- (void)setFrameSize:(NSSize)sz { if (iw_privs_header(self)) sz.height = 17; ZKOrig(void, sz); }
- (void)setFrame:(NSRect)f { if (iw_privs_header(self)) f.size.height = 17; ZKOrig(void, f); }
- (double)_defaultHeight { return iw_privs_header(self) ? 17 : ZKOrig(double); }          // where AppKit takes its 28 from
- (void)mouseDown:(NSEvent *)e {                                 // SL: the clicked title takes the pressed (darker) gradient while held
    if (!iw_privs_header(self)) return ZKOrig(void, e);
    objc_setAssociatedObject(self, &kPressedColKey, @([self columnAtPoint:[self convertPoint:e.locationInWindow fromView:nil]]), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self display];
    ZKOrig(void, e);
    objc_setAssociatedObject(self, &kPressedColKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    self.needsDisplay = YES;
}
@end
@interface TPS_NSTableView_info : NSTableView @end
@implementation TPS_NSTableView_info
- (void)tile {                                                   // the header was made before Finder set the delegate: size it now
    ZKOrig(void);
    NSTableHeaderView *h = self.headerView;
    if (h && iw_privs_header(h) && NSHeight(h.frame) != 17) { [h setFrameSize:NSMakeSize(NSWidth(h.frame), 17)]; [self.enclosingScrollView tile]; }
}
@end
@interface TPS_NSTableHeaderCell_info : NSTableHeaderCell @end
@implementation TPS_NSTableHeaderCell_info
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (![v isKindOfClass:NSTableHeaderView.class] || !iw_privs_header((NSTableHeaderView *)v)) return ZKOrig(void, f, v);
    NSTableHeaderView *hv = (NSTableHeaderView *)v;
    NSNumber *pc = objc_getAssociatedObject(hv, &kPressedColKey);
    BOOL (^here)(NSNumber *) = ^BOOL(NSNumber *c) { return c && c.integerValue >= 0 && NSMinX([hv headerRectOfColumn:c.integerValue]) == NSMinX(f); };
    NSString *piece = here(pc) ? @"info-pressed" : @"clear";        // SL's pressed title (VM: 241→212), only while held; no sort
    [TPSCarousel drawHeaderCell:NSMakeRect(NSMinX(f), v.isFlipped ? NSMinY(f) : NSMaxY(f) - 17, NSWidth(f), 17) piece:piece arrow:nil];
    NSFont *font = iw_lucida(11, NO);
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: iw_privs_readonly(hv.tableView) ? [NSColor colorWithWhite:0 alpha:0.45] : NSColor.blackColor};
    CGFloat w = ceil([self.stringValue sizeWithAttributes:at].width), base = 12.5;     // SL: the baseline 12.5 under the header's top line
    NSPoint p = NSMakePoint(round(NSMidX(f) - w / 2), v.isFlipped ? NSMinY(f) + base - font.ascender : NSMaxY(f) - base + font.descender);
    [self.stringValue drawAtPoint:p withAttributes:at];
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

// ---- the Label row ----

static const int kLabelOrder[8] = {0, 6, 7, 5, 2, 4, 3, 1};      // SL's picker: none, red, orange, yellow, green, blue, purple, gray
static NSString *const kLabelArt[8] = {nil, @"label-red", @"label-orange", @"label-yellow", @"label-green", @"label-blue", @"label-purple", @"label-gray"};

@interface TPSLabelPicker : NSView
@property (nonatomic) int label;     // Finder label number (0 none … 7)
@end
@implementation TPSLabelPicker
- (BOOL)isFlipped { return YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(26 + 18 * 6 + 15, 18); }
- (void)refresh {
    NSURL *u = iw_url(self.window);
    if (self.superview.hidden != !u) self.superview.hidden = !u;     // one item only (SL hides it for multiple)
    if (!u) return;
    [u removeCachedResourceValueForKey:NSURLLabelNumberKey];
    NSNumber *n = nil;
    [u getResourceValue:&n forKey:NSURLLabelNumberKey error:nil];
    if (n.intValue != self.label) { self.label = n.intValue; self.needsDisplay = YES; }
}
- (int)slot { for (int i = 0; i < 8; i++) if (kLabelOrder[i] == self.label) return i; return 0; }
- (void)drawRect:(NSRect)r {
    int sel = self.slot;
    iw_art(sel == 0 ? @"label-none-selected" : @"label-none", NSMakeRect(0, 0, 19, 18), 1);
    for (int i = 1; i < 8; i++) {
        CGFloat x = 26 + 18 * (i - 1);
        if (i == sel) iw_art(@"label-frame", NSMakeRect(x - 4, 0, 19, 18), 1);
        iw_art(kLabelArt[i], NSMakeRect(x, 3, 12, 12), 1);
    }
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    int i = p.x < 22 ? 0 : (int)((p.x - 22) / 18) + 1;
    NSURL *u = iw_url(self.window);
    if (i < 0 || i > 7 || !u) return;
    NSError *err = nil;
    if (![u setResourceValue:@(kLabelOrder[i]) forKey:NSURLLabelNumberKey error:&err]) iw_log([NSString stringWithFormat:@"info: label set failed %@", err]);
    [self refresh];
}
@end

// ---- the body ----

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
    NSString *s = [NSString stringWithFormat:@"%@ %@", [header ? medium : full stringFromDate:d], [time stringFromDate:d]];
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
        s = [[NSString stringWithFormat:@"%@ %@", [NSCalendar.currentCalendar isDateInToday:d] ? @"Today" : @"Yesterday", [hm stringFromDate:d]]
             stringByReplacingOccurrencesOfString:@"\u202F" withString:@" "];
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

// ---- the sharing table and its padlock: SL's images (Finder's User/Group/Everyone icons, SecurityInterface's lock @2x) ----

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

void infowindow_install(void) {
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
    BOOL images = ZKSwizzle(TPS_NSImage_named, NSImage) && objc_getClass("TPrivsTableNameCellView") && ZKSwizzle(TPS_TPrivsTableNameCellView, TPrivsTableNameCellView);
    // SL has no tags field: the plain header (icon, name, size, modified) instead of the tagging one
    Class tag = objc_getClass("TInfoWindowTaggingHeaderViewController"), simple = objc_getClass("TInfoWindowSimpleHeaderViewController");
    Method m = tag ? class_getClassMethod(tag, @selector(controller)) : NULL;
    BOOL header = m && simple && class_getClassMethod(simple, @selector(controller)) != m;
    if (header) method_setImplementation(m, imp_implementationWithBlock(^id(id cls) { return ((id (*)(id, SEL))objc_msgSend)(simple, @selector(controller)); }));
    iw_log([NSString stringWithFormat:@"install: infowindow NSButtonCell %@ TButton %@ TInfoWindowStackView %@ comments %@ header %@ dates %@ rows %@ scroll %@ sl-images %@ sl-controls %@",
            cell ? @"OK" : @"FAILED", button ? @"OK" : @"FAILED", stack ? @"OK" : @"FAILED", comments ? @"OK" : @"FAILED", header ? @"OK" : @"FAILED",
            dates ? @"OK" : @"FAILED", rows ? @"OK" : @"FAILED", scroll ? @"OK" : @"FAILED", images ? @"OK" : @"FAILED", controls ? @"OK" : @"FAILED"]);
}

#pragma mark - bottombar

// TenPointSix: SL's path bar and status bar in Finder's browser windows (VM pixels). Path bar: a 1-px line over the
// source list's tint (#dee4ea key, #ededed otherwise), 16-pt icons, Lucida names, SL's ▸, middle names sharing the room
// and fading out when it runs short. Status bar: SL's gradient under a 1-px line, Lucida text embossed, centred.

static id bb_kv(id o, NSString *k) { @try { return [o valueForKey:k]; } @catch (__unused NSException *e) { return nil; } }   // Finder's ivars, if still there
static BOOL bb_ours(NSWindow *w) { return [tb_kind(w) isEqualToString:@"unified"]; }
static BOOL bb_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }
static NSFont *bb_font(void) { return [NSFont fontWithName:@"LucidaGrande" size:11]; }

// a bar's background: SL's 1-px column art across, its last row below if the bar runs taller
@interface TPSBarBackground : NSView
@property (copy) NSString *art;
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
    NSImage *img = [TPSCarousel pixelArt:[NSString stringWithFormat:@"%@-%@", self.art, bb_active(self.window) ? @"active" : @"inactive"]];
    if (!img) return;
    CGFloat h = img.size.height, W = NSWidth(self.bounds);
    NSDictionary *hints = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [img drawInRect:NSMakeRect(0, 0, W, h) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:hints];
    if (NSHeight(self.bounds) > h)
        [img drawInRect:NSMakeRect(0, h, W, NSHeight(self.bounds) - h) fromRect:NSMakeRect(0, 0, 1, 1) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:hints];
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

// ---- status bar ----

static const CGFloat kStatusBarHeight = 24, kStatusBarTopHeight = 20, kPathBarHeight = 23;
static char kDumpedKey;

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

// ---- icon view: SL's icon-size slider on the status bar (small NSSlider on the textured bar; VM pixels per window state) ----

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
@end

// ---- path bar ----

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

static BOOL bb_path_cell(NSPathCell *c, NSView *v) { return [v isKindOfClass:NSPathControl.class] && bb_ours(v.window); }

// SL's layout: [icon 16][5][name][6][▸ 5][6]…, starting 12 pt in; middle names share what room is left, equally
typedef struct { CGFloat icon, text, textW, sep; BOOL cut; } BBItem;
static NSArray<NSPathComponentCell *> *bb_cells(NSPathCell *c) { return c.pathComponentCells ?: @[]; }
static void bb_layout(NSPathCell *c, NSRect f, NSView *v, BBItem *out, NSUInteger n) {
    NSView *bar = v.superview ?: v;
    CGFloat x = NSMinX(f) + MAX(0, 12 - [v convertPoint:NSZeroPoint toView:bar].x);      // 12 pt from the bar's edge
    NSDictionary *at = @{NSFontAttributeName: bb_font()};
    NSArray *cells = bb_cells(c);
    CGFloat nat[n], total = 0;
    for (NSUInteger i = 0; i < n; i++) {
        nat[i] = ceil([((NSPathComponentCell *)cells[i]).title sizeWithAttributes:at].width);
        total += 16 + 5 + nat[i] + (i + 1 < n ? 6 + 5 + 6 : 0);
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
        out[i].icon = x; out[i].text = x + 16 + 5; out[i].textW = MAX(0, w); out[i].cut = w < nat[i];
        out[i].sep = out[i].text + out[i].textW + 6;
        x = out[i].sep + 5 + 6;
    }
}

@interface TPS_NSPathCell : NSPathCell @end
@implementation TPS_NSPathCell
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!bb_path_cell(self, v)) return ZKOrig(void, f, v);
    NSArray *cells = bb_cells(self);
    NSUInteger n = cells.count;
    if (!n) return;
    BBItem it[n];
    bb_layout(self, f, v, it, n);
    NSView *bar = v.superview ?: v;
    CGFloat top = NSMinY([v convertRect:bar.bounds fromView:bar]);          // the bar's line row, in the control's (flipped) space
    if (!v.isFlipped) top = NSMaxY([v convertRect:bar.bounds fromView:bar]);
    CGFloat iconY = v.isFlipped ? top + 4 : top - 4 - 16, capTop = v.isFlipped ? top + 7 : top - 7;
    NSFont *font = bb_font();
    NSColor *tint = bb_active(v.window) ? [NSColor colorWithSRGBRed:0xde / 255.0 green:0xe4 / 255.0 blue:0xea / 255.0 alpha:1] : [NSColor colorWithWhite:237 / 255.0 alpha:1];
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

void bottombar_install(void) {
    BOOL s = objc_getClass("TStatusBarController") && ZKSwizzle(TPS_TStatusBarController, TStatusBarController);
    BOOL p = objc_getClass("TPathBarController") && ZKSwizzle(TPS_TPathBarController, TPathBarController);
    BOOL c = ZKSwizzle(TPS_NSPathCell, NSPathCell) && ZKSwizzle(TPS_NSPathControl, NSPathControl);
    BOOL l = objc_getClass("TBrowserContentViewController") && ZKSwizzle(TPS_TBrowserContentViewController, TBrowserContentViewController);
    BOOL i = objc_getClass("TSidebarScrollView") && ZKSwizzle(TPS_TSidebarScrollView_bars, TSidebarScrollView);
    BOOL b = objc_getClass("NSBannerView") && ZKSwizzle(TPS_NSBannerView, NSBannerView);
    BOOL t = bb_status_logic();
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: bottombar TStatusBarController %s TPathBarController %s NSPathCell %s statusbar-leading %s sidebar-inset %s banner %s statusbar-with-toolbar %s\n", (long)time(NULL), s ? "OK" : "FAILED", p ? "OK" : "FAILED", c ? "OK" : "FAILED",
                       l ? "OK" : "FAILED", i ? "OK" : "FAILED", b ? "OK" : "FAILED", t ? "OK" : "FAILED"); fclose(log); }
}

#pragma mark - sidebar

// TenPointSix: SL's sidebar in browser windows, on Finder's own outline: SL's sections (DEVICES, PLACES, SEARCH FOR), its metrics (20-pt rows, 20-pt headers with
// 5 pt above every section but the first, icon at x 23, text at x 43), its 16-pt icons (from the SL VM's disk), uppercase
// embossed headers with SL's source-list triangle (it works Finder's own show/hide), the tint (#dee4ea main, #ededed
// behind) and the selected row's band (blue key, pale blue main-not-key, grey behind) with white bold text.

static const CGFloat kRow = 20, kGroupGap = 5, kIconX = 23, kTextX = 41, kHeaderTextX = 18, kLabelTop = 1.5;   // label cells start text 1.5 pt down

static BOOL sb_window(NSWindow *w) { return [tb_kind(w) isEqualToString:@"unified"]; }
static BOOL sb_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static NSColor *sb_rgb(int r, int g, int b) { return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1]; }
static NSString *sb_state(NSWindow *w) {
    if (!NSApp.isActive || !w.isMainWindow) return @"inactive";
    return w.isKeyWindow ? @"active" : @"mainnokey";
}
static NSOutlineView *sb_outline(NSView *v) {
    for (; v; v = v.superview) if (sb_is(v, "TSidebarView")) return (NSOutlineView *)v;
    return nil;
}
static NSShadow *sb_shadow(CGFloat white, CGFloat alpha) {
    NSShadow *s = [NSShadow new];
    s.shadowOffset = NSMakeSize(0, -1); s.shadowBlurRadius = 0; s.shadowColor = [NSColor colorWithWhite:white alpha:alpha];
    return s;
}
static void sb_text(NSTextField *t, NSString *font, NSColor *color, NSShadow *shadow) {
    if (!t) return;
    if (![t.font.fontName isEqualToString:font]) t.font = [NSFont fontWithName:font size:11];
    NSColor *drawn = t.attributedStringValue.length ? [t.attributedStringValue attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] : nil;
    if (![t.textColor isEqual:color] || (drawn && ![drawn isEqual:color])) { t.textColor = color; if (drawn) t.stringValue = t.stringValue; }   // a name set later with its own colour
    if (!(t.shadow == shadow || [t.shadow.shadowColor isEqual:shadow.shadowColor])) t.shadow = shadow;
}

// ---- icons: SL's for Finder's own; Finder's symbol decides names two places share ("ricer": home or this Mac) ----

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
    if (NSHost.currentHost.localizedName) d[NSHost.currentHost.localizedName] = @"com.apple.macbookpro-15-unibody";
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
    if (img && !sb_ours(img) && sb_is(cell, "TSidebarItemCell") && cell.imageView == self) {
        NSString *sym = sb_symbol(img);
        objc_setAssociatedObject(cell, &kSymbolKey, sym, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSString *name = !self.window || sb_window(self.window) ? sb_icon_name(cell.textField.stringValue, sym) : nil;
        NSImage *sl = name ? sb_icon(name) : nil;
        if (sl) { ZKOrig(void, sl); self.contentTintColor = nil; return; }
    }
    ZKOrig(void, img);
}
@end

// ---- rows ----

// SL's source-list triangle at the header's left; it works Finder's own show/hide
// SL's PLACES / SEARCH FOR open or closed (both live in Finder's favourites here)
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
// instead (hidden rows keep their indices — Finder maps nodes to rows by its own count); SEARCH FOR keeps its first row for the header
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
        if (!tri) {
            tri = [[TPSSidebarTriangle alloc] initWithFrame:NSZeroRect];
            tri.bordered = NO; tri.title = @""; tri.target = tri; tri.action = @selector(toggle:);
            [rv addSubview:tri];
        }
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
        sb_text(sh.label, @"LucidaGrande-Bold", main ? sb_rgb(0x73, 0x81, 0x92) : sb_rgb(97, 97, 97), sb_shadow(1, main ? 0.39 : 0.33));
        NSFont *f = sh.label.font;
        CGFloat lh = ceil(f.ascender - f.descender) + 1, ly = kGroupGap + 8 + f.capHeight - f.ascender - kLabelTop;   // caps 8 under the header's top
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
    if (sb_is(cell, "TSidebarItemCell")) sb_cell_geometry(cell);
}

@interface TPS_NSTableRowView_sidebar : NSTableRowView @end
@implementation TPS_NSTableRowView_sidebar
- (void)layout { ZKOrig(void); if (sb_is(self.superview, "TSidebarView")) sb_style_row(self); }
- (void)setSelected:(BOOL)s { ZKOrig(void, s); if (sb_is(self.superview, "TSidebarView")) sb_style_row(self); }
- (void)didAddSubview:(NSView *)v {              // the row's cell arrives after its first layout
    ZKOrig(void, v);
    if (sb_is(self.superview, "TSidebarView") && ![v isKindOfClass:TPSSidebarBand.class] && ![v isKindOfClass:TPSSidebarTriangle.class]) sb_style_row(self);
}
@end

// item cells: SL's columns — icon x 23 two points down a 20-pt row, text x 43 with caps 6 down
static BOOL sb_cell_rects(NSView *cell, NSRect *icon, NSRect *text) {
    NSOutlineView *ov = sb_outline(cell);
    if (!ov || !sb_window(cell.window)) return NO;
    CGFloat x0 = [cell convertPoint:NSZeroPoint toView:ov].x, H = NSHeight(cell.bounds);
    CGFloat pad = H >= sb_head_h() - 0.5 ? H - kRow : floor((H - kRow) / 2);                              // under SEARCH FOR: the bottom 20 pt
    *icon = NSMakeRect(kIconX - x0, cell.isFlipped ? pad + 2 : H - pad - 2 - 16, 16, 16);
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:11];
    CGFloat h = ceil(f.ascender - f.descender) + 1, y = pad + 6 + f.capHeight - f.ascender - kLabelTop;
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
    if ([self.superview isKindOfClass:NSTableRowView.class] && sb_is(self.superview.superview, "TSidebarView")) sb_style_row((NSTableRowView *)self.superview);   // renamed while selected (startup): white again
}
- (void)layout { ZKOrig(void); sb_cell_geometry(self); }
- (void)viewDidMoveToWindow { ZKOrig(void); sb_cell_geometry(self); }
- (void)viewWillDraw { ZKOrig(void); sb_cell_geometry(self); }     // AppKit sizes source-list icons by row size (20 pt) right before drawing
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
    if (sb_window(self.window)) sb_snap_floor(self);
    [self enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *rv, NSInteger row) { sb_style_row(rv); }];
    if (!sb_window(self.window)) return;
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

// SL's sections: DEVICES then PLACES (Finder still keys its zones devices / favorites / tags / icloud_drive and reads their order
// from SidebarZoneOrder1 — answered here, the user's prefs untouched); no Tags or iCloud sections (zoneShowing: isn't what decides)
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
    // Tags and iCloud out of the outline's root (they're last in the order, so every visible row keeps Finder's own index; a
    // node of theirs computes past numberOfRows and isn't found)
    Class vc = objc_getClass("TSidebarViewController");
    SEL ns = @selector(outlineView:numberOfChildrenOfItem:), cs = @selector(outlineView:child:ofItem:);
    Method nm = vc ? class_getInstanceMethod(vc, ns) : NULL, cm = vc ? class_getInstanceMethod(vc, cs) : NULL;
    BOOL z = nm && cm;
    if (z) {
        NSInteger (*on)(id, SEL, id, id) = (void *)method_getImplementation(nm);
        id (*oc)(id, SEL, id, NSInteger, id) = (void *)method_getImplementation(cm);
        BOOL (^hidden)(id) = ^BOOL(id item) { return [item isKindOfClass:NSNumber.class] && ([item intValue] == 3 || [item intValue] == 4); };
        method_setImplementation(nm, imp_implementationWithBlock(^NSInteger(id me, NSOutlineView *ov, id item) {
            NSInteger n = on(me, ns, ov, item), k = 0;
            if (item) return n;
            for (NSInteger i = 0; i < n; i++) if (!hidden(oc(me, cs, ov, i, nil))) k++;
            return k;
        }));
        method_setImplementation(cm, imp_implementationWithBlock(^id(id me, NSOutlineView *ov, NSInteger idx, id item) {
            if (item) return oc(me, cs, ov, idx, item);
            NSInteger n = on(me, ns, ov, nil), left = idx;
            for (NSInteger i = 0; i < n; i++) { id c = oc(me, cs, ov, i, nil); if (hidden(c)) continue; if (left-- == 0) return c; }
            return oc(me, cs, ov, idx, nil);
        }));
    }
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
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
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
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
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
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

void sidebar_install(void) {
    sb_zones();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ sb_seed_searches(); sb_show_startup_disk(); });
    BOOL v = objc_getClass("TSidebarView") && ZKSwizzle(TPS_TSidebarView, TSidebarView);
    BOOL prefs = objc_getClass("TSidebarPaneController") && ZKSwizzle(TPS_TSidebarPaneController, TSidebarPaneController);
    BOOL c = objc_getClass("TSidebarItemCell") && ZKSwizzle(TPS_TSidebarItemCell, TSidebarItemCell);
    BOOL i = objc_getClass("TImageView") && ZKSwizzle(TPS_TImageView_sidebar, TImageView);
    BOOL r = ZKSwizzle(TPS_NSTableRowView_sidebar, NSTableRowView);
    Class vc = objc_getClass("TSidebarViewController");
    SEL hs = @selector(outlineView:heightOfRowByItem:);
    BOOL h = vc && !class_getInstanceMethod(vc, hs) && class_addMethod(vc, hs, (IMP)sb_height, "d32@0:8@16@24");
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
            return !(sb_search_shut && [sb_heads containsObject:item]) && ((BOOL (*)(id, SEL, id, id))o)(me, ss, ov, item); }));
    }
    for (NSString *n in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserverForName:n object:nil queue:nil usingBlock:^(NSNotification *x) { sb_places = nil; sb_devices = nil; }];
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: sidebar TSidebarView %s TSidebarItemCell %s TImageView %s NSTableRowView %s heights %s rows-added %s settings %s\n", (long)time(NULL),
                       v ? "OK" : "FAILED", c ? "OK" : "FAILED", i ? "OK" : "FAILED", r ? "OK" : "FAILED", h ? "OK" : "FAILED", a ? "OK" : "FAILED", prefs ? "OK" : "FAILED"); fclose(log); }
}

#pragma mark - toolbar

// TenPointSix: SL's toolbar in browser windows — no grouping/share/tags items (hidden, so the saved configuration is
// untouched), Finder's own Quick Look item as SL's eye where grouping sat, the action menu as SL's gear, and SL's
// toolbar pill in the titlebar's top-right corner. Art: VM pixels (buttons), CoreUI ArtFile (pill).

static void tl_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL tl_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static BOOL tl_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }

// ---- SL's textured toolbar controls: bezel slices (VM pixels) + SL's vector glyphs (SArtFile), 23 pt tall ----

static NSImage *tl_px(NSString *n) { return [TPSCarousel pixelArt:n]; }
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

// ---- Finder's segmented controls (back/forward, the view switcher): SL's bezel + glyphs on its own segments ----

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

// ---- the search field: SL's white rounded field (magnifier in its left cap), SL's focus ring and cancel button ----

static const CGFloat kSearchTextX = 21.5, kSearchTextY = 4;
static BOOL tl_search_ours(NSView *v) { return [v isKindOfClass:NSSearchField.class] && [tb_kind(v.window) isEqualToString:@"unified"] && tl_toolbar_view(v); }
static BOOL tl_editing(NSControl *c) { id fr = c.window.firstResponder; return [fr isKindOfClass:NSText.class] && [(NSText *)fr delegate] == (id)c; }
static char kSearchStyledKey;
static void tl_search_setup(NSSearchField *f) {
    if (objc_getAssociatedObject(f, &kSearchStyledKey) || !tl_search_ours(f)) return;
    objc_setAssociatedObject(f, &kSearchStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSSearchFieldCell *c = f.cell;
    f.focusRingType = NSFocusRingTypeNone;                    // SL's ring is part of its art
    f.placeholderString = @"";                                // SL shows an empty field
    c.searchButtonCell.image = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];     // SL's magnifier is in the left cap
    c.searchButtonCell.alternateImage = c.searchButtonCell.image;
    NSImage *x = tl_px(@"search-cancel");
    if (x) { c.cancelButtonCell.image = x; c.cancelButtonCell.alternateImage = x; }
    f.font = [NSFont fontWithName:@"LucidaGrande" size:12];
}

@interface TPS_NSSearchField_tl : NSSearchField @end
@implementation TPS_NSSearchField_tl
- (BOOL)wantsUpdateLayer { return tl_search_ours(self) ? NO : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    tl_search_setup(self);
    for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification, NSWindowDidUpdateNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (tl_search_ours(self))
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tps_refresh) name:n object:self.window];
}
- (void)tps_refresh { self.needsDisplay = YES; }
- (BOOL)becomeFirstResponder { BOOL ok = ZKOrig(BOOL); if (tl_search_ours(self)) self.needsDisplay = YES; return ok; }
- (void)textDidEndEditing:(NSNotification *)n { ZKOrig(void, n); if (tl_search_ours(self)) self.needsDisplay = YES; }
@end

@interface TPS_NSSearchFieldCell_tl : NSSearchFieldCell @end
@implementation TPS_NSSearchFieldCell_tl
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!tl_search_ours(v)) return ZKOrig(void, f, v);
    tl_search_setup((NSSearchField *)v);
    if (self.placeholderString.length || self.placeholderAttributedString.length) { self.placeholderString = @""; self.placeholderAttributedString = nil; }   // Finder sets "Search" again later
    NSString *tag = tl_editing((NSControl *)v) && NSApp.isActive && v.window.isKeyWindow ? @"focus" : tl_active(v.window) ? @"active" : @"inactive";   // SL: the ring only in the key window
    NSRect art = NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - 25) / 2), NSWidth(f), 25);
    tl_slice([NSString stringWithFormat:@"search-%@-fill", tag], NSInsetRect(art, 10, 0));
    tl_slice([NSString stringWithFormat:@"search-%@-left", tag], NSMakeRect(NSMinX(art), NSMinY(art), 26, 25));
    tl_slice([NSString stringWithFormat:@"search-%@-right", tag], NSMakeRect(NSMaxX(art) - 10, NSMinY(art), 10, 25));
    [self drawInteriorWithFrame:f inView:v];
}
// SL's insides (art coords: the field's edge is 2 in, its top 1 down): text ink from x 24 on a baseline 17 down, the cancel ⊗ at (W-21, 4)
- (NSRect)searchTextRectForBounds:(NSRect)b {
    if (!tl_search_ours(self.controlView)) return ZKOrig(NSRect, b);
    return NSMakeRect(NSMinX(b) + kSearchTextX, NSMinY(b) + kSearchTextY, NSWidth(b) - kSearchTextX - 22, 17);
}
- (NSRect)cancelButtonRectForBounds:(NSRect)b {
    if (!tl_search_ours(self.controlView)) return ZKOrig(NSRect, b);
    return NSMakeRect(NSMaxX(b) - 21, NSMinY(b) + 4, 16, 16);
}
@end

// Finder's search field is Suggestions' SGTSearchField: its cell answers "Search" from its own getters whatever's set
@interface TPS_SGTSearchFieldCell : NSSearchFieldCell @end
@implementation TPS_SGTSearchFieldCell
- (NSString *)placeholderString { return tl_search_ours(self.controlView) ? @"" : ZKOrig(NSString *); }
- (NSAttributedString *)placeholderAttributedString { return tl_search_ours(self.controlView) ? nil : ZKOrig(NSAttributedString *); }
@end

// SL's toolbar row: 32 pt, controls 2 pt under its top; back/forward at x 8, the rest from the sidebar's edge + 6 (where
// Finder puts back/forward) with SL's gaps, the search field 250 wide 8 from the right edge
static const CGFloat kSearchArt = 256;      // SL's 250-pt field + the art's 2 + 4 outside columns
static char kSegTriesKey, kSearchWidthKey;
// SL's segment widths, measured on the segment views: AppKit pads explicit widths per style and cap, so correct by what it drew
static void tl_seg_widths(NSSegmentedControl *s, NSArray<NSNumber *> *want) {
    NSArray<NSView *> *segs = tl_segments(s);
    if (s.segmentCount != (NSInteger)want.count || segs.count != want.count) return;
    if (s.segmentDistribution != NSSegmentDistributionFit) s.segmentDistribution = NSSegmentDistributionFit;
    NSInteger tries = [objc_getAssociatedObject(s, &kSegTriesKey) integerValue];
    if (tries >= 4) return;                                   // ponytail: gives up after 4 corrections rather than chase a moving target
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
// doesn't fit leaves from the right — search, then the gear — for the » 4 pt from the edge. Items are put or removed, no fades.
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
    BOOL searchOut = search && (gearEnd + 8 + kSLSearchMin + 6 + 4 > W || W <= sw);          // the field's art is 6 wider, 4 from the edge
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
// full width with a flexible space before the views, so its own layout starts at the edge — the sidebar is ours to track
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
        CGFloat limit = searchOut ? W - 4 - kChevronW - 3 : W - 4 - (kSLSearchMin + 6) - 8;   // where the last button may end
        CGFloat vx = MAX(L0, MIN(sbEdge > 0 ? sbEdge + 6 : L0, L0 + limit - last0));   // SL: the sidebar's edge + 6 while there's room
        run(vx, YES);
        afterGear = (hasGear ? gearEnd : eyeEnd) + 8;
    }
    NSSearchField *f = tl_search_in(search);          // the field's art: 2 columns before its edge, 4 after; 1 pt under the top
    NSView *item = f.superview;
    if (f && item != search && NSWidth(item.bounds) > 0 && !objc_getAssociatedObject(item, &kSearchWidthKey)) {
        NSLayoutConstraint *c = [item.widthAnchor constraintLessThanOrEqualToConstant:kSearchArt - (NSWidth(f.frame) - NSWidth(item.bounds))];
        c.active = YES;
        objc_setAssociatedObject(item, &kSearchWidthKey, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSLayoutConstraint *sc = item ? objc_getAssociatedObject(item, &kSearchWidthKey) : nil;   // SL: 250 at most, shrinking to 60 into the room after the gear
    if (sc && afterGear > 0) {
        CGFloat art = MAX(kSLSearchMin + 6, MIN(kSearchArt, NSWidth(self.bounds) - 4 - afterGear));
        CGFloat k = art - (NSWidth(f.frame) - NSWidth(item.bounds));
        if (fabs(sc.constant - k) > 0.5) sc.constant = k;
    }
    if (f) tl_move(self, search, f, NSWidth(self.bounds) - 4 - NSWidth(f.frame), 1);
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

// ---- SL's toolbar pill: top-right of the title row, shows/hides the toolbar ----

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
    NSString *state = self.isHighlighted ? @"pressed" : _hover ? @"rollover" : NSApp.isActive && w.isKeyWindow ? @"active" : NSApp.isActive && w.isMainWindow ? @"activenokey" : @"inactive";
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
// switched at once, photographed again, and an overlay window of layers cut from the two photos plays the change —
// the title/toolbar band stretched (100-pt caps, TCA3PartLayer) and cross-faded, the toolbar items faded, the sidebar
// shrunk to nothing at the window's new left edge (its content pinned left), the file area and status bar moved/faded,
// the window's shadow following — 0.33 s ease-in-out; then the real window comes back. Shared with the harness: apply()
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
        s.width = MIN(s.width, kSLSearchMin + 6);                                   // SL's search item: 60 at its narrowest (Sequoia keeps 166)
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

// TenPointSix: SL list view (⌘2) — Finder's own TListView restyled in place, so sorting, ←/→ disclosure, drag and
// drop, rename and column choices stay Finder's. Geometry and colours measured off the SL VM.

static const CGFloat kListRow = 19, kListBand = 18, kHeader = 16, kFinderRow = 20;   // SL: 19-pt pitch, 18-pt band; Finder: 20
// calibration knobs (AppKit snaps a label's baseline to the pixel grid): SL's caps 5 under the row top, 3 under the header's
static const CGFloat kRowCaps = 5.5, kHeaderCaps = 4;                      // kLabelTop: the sidebar's (label cells start text 1.5 pt down)
static const CGFloat kNameX = 20, kListTextX = 12, kSizeRight = 12;             // names ink at the outline's x 49 (their cell's 23)
static const CGFloat kHeaderNameX = 46, kHeaderX = 12, kHeaderSizeRight = 15;

static void lv_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL lv_is(id o, const char *c) { Class k = objc_getClass(c); return k && [o isKindOfClass:k]; }
static NSColor *lv_rgb(unsigned c) { return [NSColor colorWithSRGBRed:(c >> 16) / 255.0 green:((c >> 8) & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; }
static NSFont *lv_font(CGFloat size) { return [NSFont fontWithName:@"LucidaGrande" size:size] ?: [NSFont systemFontOfSize:size]; }
static id lv_kv(id o, NSString *k) { @try { return [o valueForKey:k]; } @catch (__unused NSException *e) { return nil; } }
static BOOL lv_bool(id o, NSString *k) { return [lv_kv(o, k) boolValue]; }
static BOOL lv_active(NSWindow *w) { return NSApp.isActive && (w.isKeyWindow || w.isMainWindow); }

// a label's frame putting its caps `caps` under `top` (flipped distance from the host's top), from x, `right` short of the end
static void lv_place(NSTextField *t, NSView *host, CGFloat caps, CGFloat x, CGFloat right) {
    if (!t) return;
    NSFont *f = t.font;
    CGFloat h = ceil(f.ascender - f.descender) + 1, y = caps + f.capHeight - f.ascender - kLabelTop;
    NSRect r = NSMakeRect(x, host.isFlipped ? y : NSHeight(host.bounds) - y - h, MAX(0, NSWidth(host.bounds) - x - right), h);
    if (!NSEqualRects(t.frame, r)) t.frame = r;
}

// ---- stripes: SL's alternating colours (white, #edf3fe), Finder-wide as in 10.6 ----

@interface TPS_NSColor_list : NSColor @end
@implementation TPS_NSColor_list
+ (NSArray<NSColor *> *)alternatingContentBackgroundColors { return @[NSColor.whiteColor, lv_rgb(0xedf3fe)]; }
+ (NSArray<NSColor *> *)controlAlternatingRowBackgroundColors { return @[NSColor.whiteColor, lv_rgb(0xedf3fe)]; }
@end

// ---- heights: SL's 19-pt rows (Finder's 20 for small icons; bigger icons keep Finder's) and a 16-pt header (SL's 17
// with its top line under the toolbar's edge) ----

static NSFont *lv_sl_font(NSFont *f) { return !f || [f.fontName isEqualToString:@"LucidaGrande"] ? f : lv_font(f.pointSize == 13 ? 12 : f.pointSize); }   // Finder's default 13 → SL's 12

// Finder keeps its cell fonts in the controller and hands them to every cell it fills: SL's Lucida there, before rows are made
static void lv_fonts(id vc) {
    for (NSString *n in @[@"_nameCellViewFont", @"_cellViewFont", @"_monospacedDigitsCellViewFont"]) {
        Ivar iv = class_getInstanceVariable(object_getClass(vc), n.UTF8String);
        id f = iv ? object_getIvar(vc, iv) : nil;
        if ([f isKindOfClass:NSFont.class] && lv_sl_font(f) != f) object_setIvarWithStrongDefault(vc, iv, lv_sl_font(f));
    }
}

@interface TPS_TListViewController : NSViewController @end
@implementation TPS_TListViewController
- (double)rowHeightForIconAndText { lv_fonts(self); double h = ZKOrig(double); return h == kFinderRow ? kListRow : h; }
- (double)outlineView:(NSOutlineView *)ov heightOfRowByItem:(id)item {
    lv_fonts(self);
    double h = ZKOrig(double, ov, item);
    if ([self respondsToSelector:@selector(outlineView:isGroupItem:)] && [(id<NSOutlineViewDelegate>)self outlineView:ov isGroupItem:item]) return kHeader;
    return h == kFinderRow ? kListRow : h;
}
@end

// ---- the outline: full-width rows, SL's scrollers, SL's triangle (12.5 across, 8.5 down a row), clicked = animated ----

static NSView *lv_list(NSView *v) {             // the floating header isn't under the clip view: enclosingScrollView says nil
    for (; v; v = v.superview) if ([v isKindOfClass:NSScrollView.class]) return lv_is(((NSScrollView *)v).documentView, "TListView") ? ((NSScrollView *)v).documentView : nil;
    return nil;
}

@interface TPS_TListView : NSOutlineView @end
@implementation TPS_TListView
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (!self.window) return;
    if (self.style != NSTableViewStylePlain) self.style = NSTableViewStylePlain;           // no Sequoia inset pills
    if (self.enclosingScrollView) [TPSCarousel adoptLegacyScrollers:self.enclosingScrollView];
}
- (NSRect)frameOfOutlineCellAtRow:(NSInteger)row {            // SL: centred 13.5 left of the row's icon (Finder's name cell starts at it)
    static BOOL busy;
    NSRect f = ZKOrig(NSRect, row);
    NSUInteger oc = [self.tableColumns indexOfObject:self.outlineTableColumn];
    if (busy || NSWidth(f) <= 0 || oc == NSNotFound) return f;
    busy = YES;
    NSRect cell = [self frameOfCellAtColumn:oc row:row];
    busy = NO;
    return NSMakeRect(NSMinX(cell) - 20, NSMinY([self rectOfRow:row]), 13, 17);
}
- (NSView *)makeViewWithIdentifier:(NSUserInterfaceItemIdentifier)ident owner:(id)owner {
    if (![ident isEqualToString:NSOutlineViewDisclosureButtonKey]) return ZKOrig(NSView *, ident, owner);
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

// ---- rows: SL's flat band, 18 of the 19 pt (#3875d7 focused, #d4d4d4 otherwise) ----

@interface TPS_TListRowView : NSTableRowView @end
@implementation TPS_TListRowView
- (void)drawSelectionInRect:(NSRect)r {
    [(self.isEmphasized ? lv_rgb(0x3875d7) : lv_rgb(0xd4d4d4)) setFill];
    CGFloat h = MIN(kListBand, NSHeight(self.bounds));
    NSRectFill(NSMakeRect(0, self.isFlipped ? 0 : NSHeight(self.bounds) - h, NSWidth(self.bounds), h));
}
@end

// ---- the header: SL's cells (blue + arrow for the sorted column in a focused window), Lucida 11 titles ----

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
        BOOL sorted = !lv_bool(c, @"sortTriangleHidden"), pressed = lv_bool(c, @"pressed");
        NSString *press = pressed ? @"-pressed" : @"";
        NSString *arrow = sorted ? [NSString stringWithFormat:@"arrow-blue%@-select%@", press, lv_bool(c, @"sortAscending") ? @"up" : @"down"] : nil;
        [TPSCarousel drawHeaderCell:NSMakeRect(NSMinX(f), -1, NSWidth(f), 17) piece:[(sorted && active ? @"blue" : @"clear") stringByAppendingString:press] arrow:arrow];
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
    return [ov columnAtPoint:NSMakePoint(NSMidX(f), NSMinY(ov.visibleRect) + 1)];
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
            lv_place(t, cell, kHeaderCaps, name ? kHeaderNameX : size ? 0 : kHeaderX, size ? kHeaderSizeRight : 0);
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

// ---- cells: Lucida 12 (Finder's default 13 → SL's 12), icon 2 pt down, names inked at the outline's x 49, other
// columns 11 in, sizes right-aligned 13 short of the edge, caps 5 under the row top ----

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
    NSTextField *t = lv_title(self);
    lv_place(t, self, kRowCaps, kNameX, MAX(2, tps_badge_room(self, t, kNameX)));
}
@end

@interface TPS_TListCellView : NSTableCellView @end
@implementation TPS_TListCellView
- (void)layout { ZKOrig(void); lv_place(lv_title(self), self, kRowCaps, kListTextX, 2); }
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

// ---- the scroller under the header, a blank SL header cell over it ----

@interface TPSListCorner : NSView @end
@implementation TPSListCorner
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)r { [TPSCarousel drawHeaderCell:NSMakeRect(0, -1, NSWidth(self.bounds), 17) piece:@"clear" arrow:nil]; }
@end

static void lv_icon_scrollers(NSScrollView *sv) {           // icon view too: SL's scrollers (browser windows; the desktop keeps none)
    if ([tb_kind(sv.window) isEqualToString:@"unified"] && lv_is(sv.documentView, "TIconCollectionView")) [TPSCarousel adoptLegacyScrollers:sv];
}
// Finder sizes the grid for overlay scrollers (the scroll view's full width): under SL's it'd run a scroller's width past the clip —
// a horizontal scroller, then a vertical with nothing to scroll. A width at most one scroller past the clip is the clip's.
static NSSize lv_icon_width(NSView *doc, NSSize s) {
    NSClipView *clip = [doc.superview isKindOfClass:NSClipView.class] ? (NSClipView *)doc.superview : nil;
    NSScrollView *sv = (NSScrollView *)clip.superview;
    if (![sv isKindOfClass:NSScrollView.class] || sv.scrollerStyle != NSScrollerStyleLegacy || ![sv.verticalScroller isKindOfClass:NSClassFromString(@"TenPointSix.TPSLegacyScroller")]) return s;
    CGFloat cw = NSWidth(clip.bounds), sw = [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScrollerStyleLegacy];
    if (s.width > cw && s.width <= cw + sw + 0.5) s.width = cw;
    return s;
}
@interface TPS_TIconCollectionView : NSCollectionView @end
@implementation TPS_TIconCollectionView
- (void)setFrameSize:(NSSize)s { ZKOrig(void, lv_icon_width(self, s)); }
- (void)setFrame:(NSRect)f { f.size = lv_icon_width(self, f.size); ZKOrig(void, f); }
@end

@interface TPS_TScrollView_list : NSScrollView @end
@implementation TPS_TScrollView_list
- (void)viewDidMoveToWindow { ZKOrig(void); lv_icon_scrollers(self); }
- (void)tile {
    ZKOrig(void);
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

void listview_install(void) {
    struct { const char *name; BOOL ok; } r[] = {
        {"NSColor", ZKSwizzle(TPS_NSColor_list, NSColor)},
        {"TListViewController", objc_getClass("TListViewController") && ZKSwizzle(TPS_TListViewController, TListViewController)},
        {"TListView", objc_getClass("TListView") && ZKSwizzle(TPS_TListView, TListView)},
        {"TListRowView", objc_getClass("TListRowView") && ZKSwizzle(TPS_TListRowView, TListRowView)},
        {"TListHeaderRowView", objc_getClass("TListHeaderRowView") && ZKSwizzle(TPS_TListHeaderRowView, TListHeaderRowView)},
        {"TListHeaderCellView", objc_getClass("TListHeaderCellView") && ZKSwizzle(TPS_TListHeaderCellView, TListHeaderCellView)},
        {"TListBaseCellView", objc_getClass("TListBaseCellView") && ZKSwizzle(TPS_TListBaseCellView, TListBaseCellView)},
        {"TListTextField", objc_getClass("TListTextField") && ZKSwizzle(TPS_TListTextField, TListTextField)},
        {"TListNameCellView", objc_getClass("TListNameCellView") && ZKSwizzle(TPS_TListNameCellView, TListNameCellView)},
        {"TListCellView", objc_getClass("TListCellView") && ZKSwizzle(TPS_TListCellView, TListCellView)},
        {"TListSizeCellView", objc_getClass("TListSizeCellView") && ZKSwizzle(TPS_TListSizeCellView, TListSizeCellView)},
        {"TScrollView", objc_getClass("TScrollView") && ZKSwizzle(TPS_TScrollView_list, TScrollView)},
        {"TIconCollectionView", objc_getClass("TIconCollectionView") && ZKSwizzle(TPS_TIconCollectionView, TIconCollectionView)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: list view"];
    for (size_t i = 0; i < sizeof r / sizeof r[0]; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    lv_log(m);
}

#pragma mark - quicklook

// TenPointSix: SL's Quick Look panel. The HUD is VM pixels (solved over two backdrops: it's translucent), with SL's 19-pt
// title bar (the ×, a centred Lucida 11 title), the fullscreen arrows at the bottom and the grip; Sequoia's top-left
// buttons and its share / Open-with controls are gone. The generic preview (icon + name, kind, size, date) takes SL's
// layout and Lucida. Fullscreen stays Sequoia's for now: everything steps aside while the panel is full screen.

static const CGFloat kTitle = 19, kQLBand = 45;              // SL's title bar; its band under every preview (rows 533..577 over its 578 edge)

static void ql_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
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
    [[TPSCarousel pixelArt:@"qlclose"] drawInRect:NSMakeRect(5, 3, 13, 13) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    NSString *t = ql_title(self.window);
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:11];
    if (!t.length || !f) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.lineBreakMode = NSLineBreakByTruncatingMiddle;
    ps.alignment = NSTextAlignmentCenter;
    NSColor *ink = key ? NSColor.whiteColor : [NSColor colorWithSRGBRed:176 / 255.0 green:176 / 255.0 blue:176 / 255.0 alpha:1];
    NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: ps};
    CGFloat tw = MIN(ceil([t sizeWithAttributes:a].width), W - 2 * 24);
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
static void ql_text(NSScrollView *sv) {
    NSTextView *tv = [sv.documentView isKindOfClass:NSTextView.class] ? sv.documentView : nil;
    NSTextStorage *ts = tv.textStorage;
    NSFont *f = [NSFont fontWithName:@"Monaco" size:10];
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
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.tabStops = @[]; ps.defaultTabInterval = 48; ps.lineHeightMultiple = 1.012695;  // → SL's 14-pt lines (TextKit 2: 13·m + 0.835 for Monaco 10; a lower max height is ignored)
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
static const CGFloat kQLLabelShadow = 0.85;                         // 10.6: black 1.0; 0.85 matches its 1x pixels
static void ql_label(NSView *v, NSString *s, CGFloat midX, CGFloat bottom) {   // bottom: the line box's lower edge in v
    static NSDictionary *a;
    if (!a) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:kQLLabelShadow]; sh.shadowBlurRadius = 3; sh.shadowOffset = NSMakeSize(0, -1);
        a = @{NSFontAttributeName: [NSFont fontWithName:@"LucidaGrande-Bold" size:14] ?: [NSFont boldSystemFontOfSize:14],
              NSForegroundColorAttributeName: NSColor.whiteColor, NSShadowAttributeName: sh};
    }
    NSSize z = [s sizeWithAttributes:a];
    [s drawInRect:NSMakeRect(midX - round(z.width / 2), v.isFlipped ? bottom - z.height : bottom, z.width, z.height) withAttributes:a];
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
    ql_label(self, self.hoverLabel, NSMidX(f), NSMinY(f) - 21);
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
    NSString *seen = [NSString stringWithFormat:@"content %s %@ doc %d framed %d audio %d sl %d clip %d", object_getClassName(content), NSStringFromRect(content.frame), doc, framed,
                      audio, sl, content.layer.masksToBounds];
    if (![objc_getAssociatedObject(bg, &kSeenKey) isEqual:seen]) { objc_setAssociatedObject(bg, &kSeenKey, seen, OBJC_ASSOCIATION_RETAIN_NONATOMIC); ql_log([@"style: " stringByAppendingString:seen]); }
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
        hit = [[NSButton alloc] initWithFrame:NSZeroRect];
        hit.transparent = YES;
        hit.target = close; hit.action = @selector(performClick:);
        objc_setAssociatedObject(hit, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [bar addSubview:hit];
        objc_setAssociatedObject(bg, &kCloseKey, hit, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    hit.hidden = !sl;
    hit.frame = bar.isFlipped ? NSMakeRect(5, 3, 13, 13) : NSMakeRect(5, NSHeight(bar.bounds) - 16, 13, 13);
    NSButton *fs = objc_getAssociatedObject(bg, &kFullKey);
    if (!fs && full) {
        fs = [[NSButton alloc] initWithFrame:NSMakeRect(0, 0, 29, 27)];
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
    SEL cs = NSSelectorFromString(@"currentPreviewItem"), us = NSSelectorFromString(@"previewItemURL");
    id item = [self.window respondsToSelector:cs] ? ((id (*)(id, SEL))objc_msgSend)(self.window, cs) : nil;
    NSURL *u = [item respondsToSelector:us] ? ((id (*)(id, SEL))objc_msgSend)(item, us) : nil;
    CGImageSourceRef src = u.isFileURL ? CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL) : NULL;
    NSDictionary *pr = src ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)) : nil;
    if (src) CFRelease(src);
    CGFloat iw = [pr[(id)kCGImagePropertyPixelWidth] doubleValue], ih = [pr[(id)kCGImagePropertyPixelHeight] doubleValue];
    if ([pr[(id)kCGImagePropertyOrientation] intValue] >= 5) { CGFloat t = iw; iw = ih; ih = t; }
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
    if (self.hover && self.hoverLabel.length) ql_label(self, self.hoverLabel, NSMidX(self.hover.frame), NSMinY(box) - 13);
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
// QL builds the paragraphs itself: with SL's fonts in (the panel's text only), SL's spacing and white
static NSAttributedString *ql_sl_spacing(NSAttributedString *a) {
    NSMutableAttributedString *m = a.mutableCopy;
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
static BOOL ql_audio_own_art(id b) {                             // Sequoia's light stand-in tile arrives as a CGImage too: the asset's metadata says whose it is
    static char kOwnKey;
    NSNumber *n = objc_getAssociatedObject(b, &kOwnKey);
    if (n) return n.boolValue;
    id asset = ql_get(ql_get(ql_get(b, @"player"), @"currentItem"), @"asset");
    if (!asset) return NO;                                       // not loaded yet: SL's tile meanwhile
    BOOL own = NO;
    @try { for (id it in ql_get(asset, @"commonMetadata")) if ([ql_get(it, @"commonKey") isEqual:@"artwork"]) own = YES; } @catch (__unused NSException *e) {}
    objc_setAssociatedObject(b, &kOwnKey, @(own), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return own;
}
static id ql_audio_art(id b) {                                   // the file's own artwork (a CGImage on the bundle's layer), else nil: SL's Generic Artwork
    if (!ql_audio_own_art(b)) return nil;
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
    id art = ql_audio_art(self.bundle), meta = (id)ql_ivar(self.bundle, "_metaData"); BOOL dur = ql_dbl(self.bundle, @"duration") > 0;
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
    BOOL bundle = objc_getClass("QLImageAndTextDisplayBundle") && ZKSwizzle(TPS_QLImageAndTextDisplayBundle, QLImageAndTextDisplayBundle)
               && objc_getClass("QLCustomTextLayer") && ZKSwizzle(TPS_QLCustomTextLayer, QLCustomTextLayer);
    ql_log([NSString stringWithFormat:@"install: QuickLookUI %s, background %@ panel %@ titlebar %@ generic %@ bundle %@ sizing %@ pages %@", h ? "loaded" : dlerror(), bg ? @"OK" : @"FAILED",
            panel ? @"OK" : @"FAILED", bar ? @"OK" : @"FAILED", layer ? @"OK" : @"FAILED", bundle ? @"OK" : @"FAILED", sizing ? @"OK" : @"FAILED", pages ? @"OK" : @"FAILED"]);
}

#pragma mark - scopebar

// TenPointSix: SL's search scope bar. The chosen scope sits in SL's grey pill (VM pixels) in white Lucida Bold 12 over a dark
// shadow, the others in #2d2d2d over a white emboss; after a | come SL's Contents / File Name (Sequoia's nib dropped them, its
// -fieldChanged:nameOnly: ignores the flag): File Name searches names only.

static void sc_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld scopebar: %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL sc_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static NSView *sc_slice(NSView *v) { for (NSView *s = v; s; s = s.superview) if (sc_is(s, "TSearchScopeSlice")) return s; return nil; }
static id sc_ivar(id o, const char *name) { Ivar iv = class_getInstanceVariable(object_getClass(o), name); return iv ? object_getIvar(o, iv) : nil; }
static char kOursKey;
static BOOL sc_scope_button(NSButtonCell *c, NSView *v) {
    NSButton *b = [v isKindOfClass:NSButton.class] ? (NSButton *)v : nil;
    return b && c.bezelStyle == NSBezelStyleRecessed && (objc_getAssociatedObject(c, &kOursKey) || sc_slice(b));   // ours: before they're in the slice too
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
static BOOL sc_draw(NSButtonCell *c, NSRect f, NSView *v) {
    if (sc_round_button(c, v)) {                              // SL's white pill: Save in Lucida 12, or its ⊕ / ⊖
        BOOL flip = v.isFlipped;
        CGFloat top = floor((NSHeight(f) - 17) / 2);
        NSString *t = c.title;
        BOOL minus = [t isEqualToString:@"-"] || [t isEqualToString:@"\u2212"] || [c.image.name isEqualToString:NSImageNameRemoveTemplate];
        if (t.length && !minus) {
            sc_three([TPSCarousel pixelArt:@"scope-save"], NSMakeRect(NSMinX(f), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, NSWidth(f), 17));
            NSFont *font = [NSFont fontWithName:@"LucidaGrande" size:12];
            NSDictionary *a = @{NSFontAttributeName: font, NSForegroundColorAttributeName: c.isEnabled ? NSColor.blackColor : sc_grey(129)};
            CGFloat w = ceil([t sizeWithAttributes:a].width), base = top + 12;
            [t drawAtPoint:NSMakePoint(round(NSMinX(f) + (NSWidth(f) - w) / 2), flip ? NSMinY(f) + base - font.ascender : NSMaxY(f) - base + font.descender) withAttributes:a];
            return YES;
        }
        NSRect r = NSMakeRect(round(NSMidX(f) - 8), flip ? NSMinY(f) + top : NSMaxY(f) - top - 17, 16, 17);
        if (!minus) {
            [[TPSCarousel pixelArt:@"scope-plus"] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:c.isEnabled ? 1 : 0.5 respectFlipped:YES
                                                       hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
            return YES;
        }
        sc_three([TPSCarousel pixelArt:@"scope-save"], r);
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
    CGFloat w = ceil([t sizeWithAttributes:a].width), base = top + 12;
    NSPoint p = NSMakePoint(round(NSMinX(f) + (NSWidth(f) - w) / 2), flip ? NSMinY(f) + base - font.ascender : NSMaxY(f) - base + font.descender);
    [t drawAtPoint:p withAttributes:a];
    return YES;
}

@interface TPS_NSButtonCell_scope : NSButtonCell @end
@implementation TPS_NSButtonCell_scope
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return sc_scope_button(self, v) || sc_round_button(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_wantsSeparatedContentSubviewsInView:(NSView *)v { return sc_scope_button(self, v) || sc_round_button(self, v) ? NO : ZKOrig(BOOL, v); }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { if (!sc_draw(self, f, v)) ZKOrig(void, f, v); }
- (void)drawBezelWithFrame:(NSRect)f inView:(NSView *)v {          // bordered buttons draw bezel + interior separately: all of it here
    if (sc_round_button(self, v) || sc_scope_button(self, v)) { sc_draw(self, v.bounds, v); return; }
    ZKOrig(void, f, v);
}
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { if (!sc_round_button(self, v) && !sc_scope_button(self, v)) ZKOrig(void, f, v); }
@end

@interface TPSScopeSeparator : NSView @end                     // SL's | between the places and Contents / File Name
@implementation TPSScopeSeparator
- (NSSize)intrinsicContentSize { return NSMakeSize(1, 17); }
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
static Class sc_drawing_class(Class base) {                     // base + TPSScopeFieldButton's drawRect / wantsUpdateLayer
    NSString *name = [@"TPSScope_" stringByAppendingString:NSStringFromClass(base)];
    Class c = NSClassFromString(name);
    if (c) return c;
    c = objc_allocateClassPair(base, name.UTF8String, 0);
    if (!c) return nil;
    for (NSString *sel in @[@"drawRect:", @"wantsUpdateLayer"]) {
        Method m = class_getInstanceMethod(TPSScopeFieldButton.class, NSSelectorFromString(sel));
        class_addMethod(c, method_getName(m), method_getImplementation(m), method_getTypeEncoding(m));
    }
    objc_registerClassPair(c);
    return c;
}
static NSButton *sc_field_button(NSString *title, CGFloat width, TPSScopeFieldTarget *t) {
    NSButton *b = [[TPSScopeFieldButton alloc] initWithFrame:NSMakeRect(0, 0, width, 17)];
    objc_setAssociatedObject(b.cell, &kOursKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);    // drawn by the cell from the start (no AppKit subviews)
    b.title = title; b.target = t; b.action = @selector(pick:);
    b.bezelStyle = NSBezelStyleRecessed;
    [b setButtonType:NSButtonTypePushOnPushOff];
    b.font = sc_font();
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b.widthAnchor constraintEqualToConstant:width].active = YES;     // SL's nib: 70 / 75
    [b.heightAnchor constraintEqualToConstant:17].active = YES;
    return b;
}
static void sc_style(NSView *slice) {
    NSTextField *label = sc_ivar(slice, "_searchTextField");
    NSFont *bold = sc_font();
    if ([label isKindOfClass:NSTextField.class] && bold && ![label.font isEqual:bold]) {     // "Search:": SL's grey Lucida Bold, embossed
        label.font = bold; label.textColor = sc_grey(111); label.shadow = sc_shadow(YES, 0.5);
    }
    for (NSString *n in @[@"_saveButton", @"_plusMinusButton"]) {     // Save / +: drawn by their cells (a subclass of their own class)
        NSButton *b = sc_ivar(slice, n.UTF8String);
        if (![b isKindOfClass:NSButton.class] || [NSStringFromClass(object_getClass(b)) hasPrefix:@"TPSScope_"]) continue;
        SEL up = NSSelectorFromString(@"_updateSubviewsInView:includeTitleTextField:");
        if (b.subviews.count && [b.cell respondsToSelector:up]) ((void (*)(id, SEL, id, BOOL))objc_msgSend)(b.cell, up, b, YES);
        Class c = sc_drawing_class(object_getClass(b));
        if (c) { object_setClass(b, c); b.needsDisplay = YES; }
    }
    NSStackView *stack = sc_ivar(slice, "_stackView");
    NSView *group = sc_ivar(slice, "_axScopeRadioGroupView");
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
    TPSScopeSeparator *sep = [[TPSScopeSeparator alloc] initWithFrame:NSMakeRect(0, 0, 1, 17)];
    NSUInteger i = [stack.arrangedSubviews indexOfObject:group] + 1;
    [stack insertArrangedSubview:sep atIndex:i];
    [stack insertArrangedSubview:t.contents atIndex:i + 1];
    [stack insertArrangedSubview:t.name atIndex:i + 2];
    [stack setCustomSpacing:13 afterView:group];                    // SL: the places, 13, |, 10, Contents, 8, File Name
    [stack setCustomSpacing:10 afterView:sep];
    [stack setCustomSpacing:8 afterView:t.contents];
}

@interface TPS_TSearchScopeSlice : NSView @end
@implementation TPS_TSearchScopeSlice
- (void)layout { ZKOrig(void); sc_style(self); }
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
    if (!tb_finder(self.window)) { ZKOrig(void, input, block); return; }
    if (block) dispatch_async(dispatch_get_main_queue(), block);   // the block reposts the text-did-change notification Finder's search starts from
}
@end
@interface TPS_TBrowserContainerController_search : NSObject @end
@implementation TPS_TBrowserContainerController_search
- (BOOL)usesSuggestions { return NO; }
@end

void scopebar_install(void) {
    dlopen("/System/Library/PrivateFrameworks/Suggestions.framework/Suggestions", RTLD_LAZY);      // SGTSearchField's; not loaded yet at install
    BOOL field = objc_getClass("SGTSearchField") && ZKSwizzle(TPS_SGTSearchField, SGTSearchField);
    BOOL uses = objc_getClass("TBrowserContainerController") && ZKSwizzle(TPS_TBrowserContainerController_search, TBrowserContainerController);
    sc_log([NSString stringWithFormat:@"install: suggestions off: field %@ controller %@", field ? @"OK" : @"FAILED", uses ? @"OK" : @"FAILED"]);
    BOOL cell = ZKSwizzle(TPS_NSButtonCell_scope, NSButtonCell);
    BOOL slice = objc_getClass("TSearchScopeSlice") && ZKSwizzle(TPS_TSearchScopeSlice, TSearchScopeSlice);
    BOOL ctrl = objc_getClass("TSearchSliceController") && ZKSwizzle(TPS_TSearchSliceController, TSearchSliceController);
    sc_log([NSString stringWithFormat:@"install: cell %@ slice %@ controller %@", cell ? @"OK" : @"FAILED", slice ? @"OK" : @"FAILED", ctrl ? @"OK" : @"FAILED"]);
}

#pragma mark - connecting

// Finder's "Connecting to Server" window (TProgressWindowController kind 1): SL's 399x68 row under SL's title bar.
// Art: Extras.rsrc pxm# 2329-2331 (small indeterminate bar), SArtFile #156 (stop), CoreTypes GenericNetworkIcon.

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

static void cts_dump(NSWindow *w) {                                                 // ponytail: one-shot layout dump while the row height is being tuned; delete after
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

// Finder's Cmd-K "Connect to Server" (TConnectToWindowController) as SL drew it: SL's nib frames and springs (501x267) on the
// size Finder restored, SL's art (CoreUI ArtFile + VM pixels: connect-*), Lucida. Finder keeps every control, action and datum;
// its +/-/action segmented control stays in the tree hidden (updatePlusMinusButtons still drives it; + and Remove mirror it).

static const void *kCTOKey = &kCTOKey;                  // controller: @[+, Remove]; cell: how we draw it (push help plus recents field)
static BOOL cto_ready;                                  // every hook took; else the dialog stays stock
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
        BOOL def = en && key && [c.keyEquivalent isEqualToString:@"\r"];          // Connect, while there's an address (SL's throb not drawn)
        iw_three(!en ? @"connect-push-disabled" : hi ? (key ? @"connect-push-bluepressed" : @"connect-push-pressed") : def ? @"connect-push-blue" : @"connect-push-clear",
                 cts_r(v, 0, 0, 0, W, 32), 20, 20);                                 // Aqua: any push button turns blue while held
        NSFont *f = iw_lucida(13, NO);
        NSDictionary *a = @{NSFontAttributeName: f, NSForegroundColorAttributeName: en ? NSColor.blackColor : iw_gray(128)};
        CGFloat w = ceil([c.title sizeWithAttributes:a].width);
        [c.title drawAtPoint:NSMakePoint(round((W - w) / 2), v.isFlipped ? 18 - f.ascender : NSHeight(v.bounds) - 18 + f.descender) withAttributes:a];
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

static void cto_focus(NSCell *c, NSView *v, NSText *t) {   // focus in (out: endEditing:): the ring is ours to redraw; SL's black caret
    if (!cto_kind(c)) return;
    if ([t isKindOfClass:NSTextView.class]) ((NSTextView *)t).insertionPointColor = NSColor.blackColor;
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
    for (NSString *n in @[@"connect-push-clear", @"connect-push-blue", @"connect-push-disabled", @"connect-push-pressed", @"connect-push-bluepressed", @"connect-help",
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
    static CTFontRef f12, f13;
    CTFontRef *slot = size == 12 ? &f12 : &f13;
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
    } @catch (NSException *e) { NSLog(@"tpsstacks: install threw %@: %@", e.name, e.reason); return; }
    NSLog(@"tpsstacks: hooked (darkDock scoped to stacks)");
}
