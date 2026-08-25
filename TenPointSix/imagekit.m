#import <Cocoa/Cocoa.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "imagekit.h"
#import <unistd.h>
#import <stdio.h>
#import <time.h>

// TenPointSix: replace Finder's Gallery (⌘4) content with an SL Cover Flow mirror. One arm64e dylib,
// ammonia-injected, ZKSwizzle-hooked into the gallery VC. Details: changelog/worklog.

static NSString *const kMountID = @"TPS.imagekit.coverflow";
static const void *kSigKey     = &kSigKey;      // assoc key: last item-set signature (NSNumber)
static const void *kPendingKey = &kPendingKey;  // assoc key: a deferred sync is queued      (BOOL)
static const void *kSelOnlyKey = &kSelOnlyKey;  // assoc key: pending sync is selection-only  (BOOL)
static const void *kSelKey     = &kSelKey;      // assoc key: last Finder selection idx pushed (NSNumber)

// Pure-C file logger (unified log doesn't capture this injected dylib in Finder; dyld-init safe).
#define TPS_LOGPATH "/tmp/tenpointsix-debug.log"
static void tps_log(const char *msg) { FILE *f = fopen(TPS_LOGPATH, "a"); if (!f) return; fprintf(f, "%ld %s\n", (long)time(NULL), msg ? msg : "(null)"); fclose(f); }
static void tps_logf(NSString *s) { @try { tps_log(s ? s.UTF8String : "(null)"); } @catch (__unused NSException *e) {} }

static NSView *tps_find_carousel(NSView *container) {
    for (NSView *s in container.subviews)
        if ([s.identifier isEqualToString:kMountID]) return s;
    return nil;
}

static void tps_select_nodes(id vc, NSIndexSet *sel);
static NSString *tps_selset_sig(NSIndexSet *sel);
static void tps_schedule(id vc, BOOL selectionOnly);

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
    [TPSCarousel setSelectionHandler:carousel handler:^(NSIndexSet *sel) {
        id v = wvc; NSView *car = wcar; if (!v || !car || !sel) return;
        @try {
            tps_select_nodes(v, sel);
            objc_setAssociatedObject(car, kSelKey, tps_selset_sig(sel), OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // echo-suppress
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
    [TPSCarousel setDroppedHandler:carousel handler:^{   // a drop landed in the ⌘4 folder: rebuild once Finder lists it
        id v = wvc; NSView *car = wcar; if (!v || !car) return;
        objc_setAssociatedObject(car, kSigKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);   // force the next sync to rebuild
        __weak id wv2 = v;
        const double delays[] = {0.15, 0.6, 1.5};
        for (int i = 0; i < 3; i++)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                id vv = wv2; if (vv) @try { tps_schedule(vv, NO); } @catch (__unused NSException *e) {}
            });
    }];
    carousel.frame = container.bounds;
    [container addSubview:carousel positioned:NSWindowAbove relativeTo:nil];
    if ([host isKindOfClass:[NSScrollView class]]) {   // pass Finder's toolbar/path-bar insets through
        NSEdgeInsets ins = [(NSScrollView *)host contentInsets];
        [TPSCarousel setContentInsetsTop:ins.top bottom:ins.bottom container:carousel];
    }
    host.hidden = YES;                                     // hide A
    NSView *hero = tps_hero_view(vc);
    if (hero) hero.hidden = YES;                           // hide B
    [TPSCarousel grabFocus:carousel];
    return carousel;
}

static void tps_teardown(id vc) {
    NSView *host = [(NSViewController *)vc view];
    NSView *container = host.superview;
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

static unsigned long long tps_item_count(id vc) {
    if (![vc respondsToSelector:@selector(itemCount)]) return 0;
    return ((unsigned long long (*)(id, SEL))objc_msgSend)(vc, @selector(itemCount));
}
static inline TPSNodeRet tps_node_at(id vc, unsigned long long i) {
    return ((TPSNodeRet (*)(id, SEL, unsigned long long))objc_msgSend)(vc, @selector(nodeAtIndex:), i);
}
static inline NSImage *tps_icon_for(id vc, TPSNodeRet *node) {
    return ((id (*)(id, SEL, const void *))objc_msgSend)(vc, @selector(iconImageForNode:), node);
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

// carousel -> Finder selection. revealNodes:select: (not bare setSelectedNodes:) drives the path bar.
// nodes arg = std::vector<TFENode> {begin,end,cap}, 8-byte elements. ponytail: +1 TFENode leak per node
// (no safe release symbol in the stripped binary).
static void tps_select_nodes(id vc, NSIndexSet *sel) {
    if (!vc || sel.count == 0 || ![vc respondsToSelector:@selector(revealNodes:select:)]) return;
    void **buf = (void **)calloc(sel.count, sizeof(void *));
    if (!buf) return;
    __block NSUInteger k = 0;
    [sel enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        (void)stop;
        TPSNodeRet node; memset(&node, 0, sizeof(node));
        @try { node = tps_node_at(vc, (unsigned long long)i); } @catch (__unused NSException *e) {}
        if (node.ref) buf[k++] = node.ref;
    }];
    if (k == 0) { free(buf); return; }
    struct { void *begin, *end, *cap; } vec = { buf, buf + k, buf + k };
    @try {
        ((void (*)(id, SEL, const void *, BOOL))objc_msgSend)(vc, @selector(revealNodes:select:), &vec, YES);
    } @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"select: revealNodes EXC %@", e.reason]); }
    free(buf);
}

// mirror Finder's gallery nodes -> carousel; rebuild only when the folder^count signature changes
static void tps_sync(id vc, NSView *carousel, BOOL selectionOnly) {
    unsigned long long count = 0;
    @try { count = tps_item_count(vc); } @catch (__unused NSException *e) {}

    BOOL rebuilt = NO;
    if (!selectionOnly) {
        NSURL *folder = tps_current_folder(carousel.window);
        [TPSCarousel setCurrentFolder:carousel url:folder];
        unsigned long sig = ((unsigned long)(folder ? folder.path.hash : 0)) ^ ((unsigned long)count << 1);
        NSNumber *lastSig = objc_getAssociatedObject(carousel, kSigKey);
        if (!lastSig || lastSig.unsignedLongValue != sig) {
            NSArray<NSURLResourceKey> *keys = @[NSURLContentModificationDateKey, NSURLFileSizeKey,
                                                NSURLLocalizedTypeDescriptionKey, NSURLIsDirectoryKey];
            NSDateFormatter *df = [NSDateFormatter new];
            df.dateStyle = NSDateFormatterMediumStyle; df.timeStyle = NSDateFormatterShortStyle;
            NSMutableArray<TPSItem *> *items = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
            for (unsigned long long i = 0; i < count; i++) {
                TPSNodeRet node; memset(&node, 0, sizeof(node));
                @try { node = tps_node_at(vc, i); } @catch (__unused NSException *e) {}
                NSImage *icon = nil; NSURL *u = nil;
                @try { u = tps_url_for(&node); } @catch (__unused NSException *e) {}
                // the file itself as the icon (thumbnail for images, workspace icon otherwise) — NOT
                // NSWorkspace.iconForFile: (blank gray glyph for PNGs) and NOT Finder's iconImageForNode: (dies on
                // a cancelled drag). imagekit.m can't reach Swift's tpsFileIcon, so draw the file directly here.
                if (u) {
                    icon = [[NSImage alloc] initWithContentsOfFile:u.path];
                    if (!icon || icon.representations.count == 0) icon = [NSWorkspace.sharedWorkspace iconForFile:u.path];
                }
                NSString *name = u.lastPathComponent ?: @"?";
                NSString *mod = @"", *sz = @"", *kind = @"";
                BOOL isDir = NO;
                if (u) { @try {
                    NSDictionary *rv = [u resourceValuesForKeys:keys error:NULL];
                    NSDate *d = rv[NSURLContentModificationDateKey]; if (d) mod = [df stringFromDate:d];
                    isDir = [rv[NSURLIsDirectoryKey] boolValue];
                    NSNumber *fsz = rv[NSURLFileSizeKey];
                    sz = isDir ? @"--" : (fsz ? [NSByteCountFormatter stringFromByteCount:fsz.longLongValue countStyle:NSByteCountFormatterCountStyleFile] : @"");
                    kind = rv[NSURLLocalizedTypeDescriptionKey] ?: (isDir ? @"Folder" : @"");
                } @catch (__unused NSException *e) {} }
                [items addObject:[[TPSItem alloc] initWithIcon:(icon ?: [NSImage new]) name:name modified:mod size:sz kind:kind url:u isDir:isDir]];
            }
            [TPSCarousel update:carousel items:items];
            objc_setAssociatedObject(carousel, kSigKey, @(sig), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            rebuilt = YES;
        }
    }
    // Finder -> carousel selection; push only on change (signature) or rebuild, which also skips our own echo
    NSIndexSet *fsel = tps_finder_selection_set(vc);
    NSString *sig = tps_selset_sig(fsel);
    NSString *lastSig = objc_getAssociatedObject(carousel, kSelKey);
    if (rebuilt || ![lastSig isEqualToString:sig]) {
        objc_setAssociatedObject(carousel, kSelKey, sig, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSInteger n = [TPSCarousel rootCount:carousel];
        if (n > 0) {
            NSIndexSet *applySet = (fsel.count > 0) ? fsel : [NSIndexSet indexSetWithIndex:0];   // default top
            NSInteger active = (applySet.firstIndex < (NSUInteger)n) ? (NSInteger)applySet.firstIndex : 0;
            [TPSCarousel setSelectedIndices:carousel indices:applySet active:active];
        }
    }
}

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
    dispatch_async(dispatch_get_main_queue(), ^{
        id v = wvc;
        if (!v) return;
        BOOL selOnly = [objc_getAssociatedObject(v, kSelOnlyKey) boolValue];
        objc_setAssociatedObject(v, kPendingKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        @try {
            NSView *carousel = tps_reassert(v);
            if (carousel) tps_sync(v, carousel, selOnly);
        } @catch (__unused NSException *e) {}
    });
}

// Hooks: ZKSwizzle'd onto the base TGalleryCollectionViewController (KVO subclass inherits).
@interface TPS_TGalleryCollectionViewController : NSObject @end
@implementation TPS_TGalleryCollectionViewController

- (void)configureView {
    ZKOrig(void);
    @try { tps_schedule(self, NO); }
    @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"configureView EXC %@ — %@", e.name, e.reason]); }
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

// gated install (constructor calls this after the kill-switch + bundle gate)
void imagekit_install(void) {
    Class cls = objc_getClass("TGalleryCollectionViewController");
    if (!cls) return;
    BOOL ok = ZKSwizzle(TPS_TGalleryCollectionViewController, TGalleryCollectionViewController);
    tps_log(ok ? "install: ZKSwizzle OK" : "install: ZKSwizzle FAILED");
}
