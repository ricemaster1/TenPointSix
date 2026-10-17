#import <Cocoa/Cocoa.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "tpsfinder.h"
#import <unistd.h>
#import <stdio.h>
#import <time.h>
#import <dlfcn.h>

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
