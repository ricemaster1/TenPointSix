#import <Cocoa/Cocoa.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "imagekit.h"
#import <unistd.h>
#import <stdio.h>
#import <time.h>

// TenPointSix — Stage 1 (DISPLAY). Replace Finder's Gallery (Cmd-4) CONTENT with our SL Cover Flow
// carousel, READ-ONLY mirror of the current folder. No interaction / no selection writes to Finder
// (Stage 2). One self-contained arm64e dylib, injected via ammonia, ZKSwizzle-hooked into the REAL
// Finder gallery VC. Crash-proof + a REAL kill-switch.
//
// MECHANISM (probe-confirmed live, 5 dumps):
//   Mount container = [[gvc view] superview] = the PERSISTENT TUpdateLayerView gallery pane, holding
//   EXACTLY two siblings: A = [gvc view] (TScrollView filmstrip) and B = the hero preview
//   ([[gvc _galleryPreviewViewController] viewIfLoaded] = TUpdateLayerView). We add our OPAQUE carousel
//   topmost into that container (frame = container.bounds, autoresize W|H) and hide A + B. The opaque
//   cover is the PRIMARY replacement; the hide is secondary (clean + perf). Everything re-asserts on
//   every layout pass, so a too-early configureView or any Finder relayout self-heals.
//
// SAFETY: layout/selection hooks do ONLY synchronous pure-AppKit view surgery; ALL Finder data reads
// defer to the next main-loop turn (coalesced). Phase A reads Finder's REAL gallery nodes (itemCount +
// nodeAtIndex: + iconImageForNode: + urlForNode:) — these are the SAME node methods that used to crash
// @0x14, now called with the CORRECT x8 struct-return ABI (see tps_node_at / TPSNodeRet). Selection is
// read from the collection's selectionIndexPaths. No synchronous data reads inside Finder's own passes.
//
// KILL-SWITCH: NO ZKSwizzleInterface (its +load swizzles at image-load, before the constructor gate and
// defeats the off-file). We use a PLAIN @interface shim + ZKSwizzle(...) called ONLY from the gated
// imagekit_install(), which the constructor calls AFTER (1) access("/tmp/tenpointsix.off")==0 -> return,
// (2) bundleIdentifier==com.apple.finder. touch /tmp/tenpointsix.off && killall Finder => vanilla Finder.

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

// Hero preview view (B): object_getIvar of _galleryPreviewViewController (plain object ivar, read by
// NAME -> survives offset shifts; no exceptions) -> -viewIfLoaded. viewIfLoaded ONLY: never -view, which
// force-builds the QL preview out of lifecycle and poisons its state. Guarded; nil early (not yet mounted).
static NSView *tps_hero_view(id vc) {
    Class c = objc_getClass("TGalleryCollectionViewController");
    if (!c) return nil;
    Ivar iv = class_getInstanceVariable(c, "_galleryPreviewViewController");
    if (!iv) return nil;
    id hero = object_getIvar(vc, iv);                       // plain object ivar -> raw pointer, no throw
    if (!hero || ![hero respondsToSelector:@selector(viewIfLoaded)]) return nil;
    return [(NSViewController *)hero viewIfLoaded];         // pure accessor; nil if hero not displayed
}

// ---- SYNCHRONOUS view surgery (pure AppKit; NO Finder data calls) ----------------------------------

// Idempotent mount + hide, re-asserted every layout pass. Returns the mounted carousel, or nil if the
// container isn't parented yet (too early — the next pass retries). Scoped entirely to [self view] +
// its superview + find-by-identifier: NO process-global carousel pointer, NO global installed flag.
static NSView *tps_reassert(id vc) {
    NSView *host = [(NSViewController *)vc view];           // A: TScrollView (filmstrip)
    NSView *container = host.superview;                    // persistent TUpdateLayerView (gallery pane)
    tps_logf([NSString stringWithFormat:@"reassert: host=%p(%@) container=%p(%@)", (void *)host, host.className, (void *)container, container.className]);
    if (!host || !container) return nil;                   // too early — retry next pass
    NSView *carousel = tps_find_carousel(container);
    if (!carousel) {
        carousel = [TPSCarousel makeView];
        tps_logf([NSString stringWithFormat:@"reassert: makeView=%p", (void *)carousel]);
        if (!carousel) return nil;
        carousel.identifier = kMountID;
        carousel.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        tps_logf([NSString stringWithFormat:@"mounted in %@ bounds=%@", container.className, NSStringFromRect(container.bounds)]);
        // (Phase B will install a carousel->Finder selection handler via setSelectedNodes: so the path bar
        //  follows; the old setSelectionIndexPaths write was ineffective and has been removed.)
    }
    carousel.frame = container.bounds;
    [container addSubview:carousel positioned:NSWindowAbove relativeTo:nil];   // inserts on first mount; re-raises topmost after (never dups)
    // Finder sizes the gallery pane to the FULL window height (behind the toolbar + over the path/status
    // bars); the hidden scroll view (A) carries those as contentInsets. Pass them so our list clears the bars.
    if ([host isKindOfClass:[NSScrollView class]]) {
        NSEdgeInsets ins = [(NSScrollView *)host contentInsets];
        tps_logf([NSString stringWithFormat:@"contentInsets t=%.0f b=%.0f", ins.top, ins.bottom]);
        [TPSCarousel setContentInsetsTop:ins.top bottom:ins.bottom container:carousel];
    }
    // ponytail: the opaque cover is load-bearing; the hide is secondary. Hiding A resigns its
    // first-responder, so native filmstrip KEYBOARD selection stops feeding the mirror (sidebar/
    // programmatic selection still fires selectionChanged). If loadtest flags that, drop this one line
    // and rely on the opaque cover alone — correctness does not depend on the hide.
    host.hidden = YES;                                     // hide A
    NSView *hero = tps_hero_view(vc);
    if (hero) hero.hidden = YES;                           // hide B (pin stays valid on a hidden view)
    return carousel;
}

// Symmetric inverse — run BEFORE ZKOrig in aboutToTearDown, while A/B/container are still valid.
// Un-hide A+B and remove our carousel so the next view inherits a clean container. (Belt-and-suspenders:
// Finder releases A+B in the same teardown; kill-switch revert never hid anything to begin with.)
static void tps_teardown(id vc) {
    NSView *host = [(NSViewController *)vc view];
    NSView *container = host.superview;
    if (host) host.hidden = NO;
    NSView *hero = tps_hero_view(vc);
    if (hero) hero.hidden = NO;
    if (container) [tps_find_carousel(container) removeFromSuperview];
}

// ---- DEFERRED data mirror (next main-loop turn only; coalesced; crash-free SAFE APIs) ---------------

// Current gallery folder as a file:// NSURL. window.representedURL is the sentinel "FilesystemPlaceholder"
// on Finder's gallery (probe-confirmed: 5 dumps, zero file://), so we read -restorableStateRepresentedURL
// off the window's TBrowserWindowController — probe-confirmed to return the REAL folder AND to track
// in-place navigation (/ -> /Applications/). respondsToSelector + @try; nil for virtual/search locations.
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

// ---- Finder NODE access (ABI-correct — probe-confirmed 2026-11-19) -----------------------------------
// TFENode / TString are non-trivial C++ RAII types (retain/release their payload), so ARM64 returns them
// via the x8 INDIRECT-RESULT register regardless of their 8-byte size. We force x8 sret in our C calls
// with a >16-byte return struct; the method writes its 8-byte payload (OpaqueNodeRef* / CFStringRef) into
// the first word. (Casting objc_msgSend as a SCALAR return was the old EXC_BAD_ACCESS @0x14 crash — x8 was
// never set up, so the result was written to garbage.)
typedef struct { void *ref; unsigned char _pad[16]; } TPSNodeRet;   // TFENode  (>16B -> x8 sret)
typedef struct { void *ref; unsigned char _pad[16]; } TPSStrRet;    // TString  (>16B -> x8 sret)

static unsigned long long tps_item_count(id vc) {   // [[self collectionView] numberOfItems] — always safe
    if (![vc respondsToSelector:@selector(itemCount)]) return 0;
    return ((unsigned long long (*)(id, SEL))objc_msgSend)(vc, @selector(itemCount));
}
static inline TPSNodeRet tps_node_at(id vc, unsigned long long i) {
    return ((TPSNodeRet (*)(id, SEL, unsigned long long))objc_msgSend)(vc, @selector(nodeAtIndex:), i);
}
static inline NSImage *tps_icon_for(id vc, TPSNodeRet *node) {       // real Finder icon/thumbnail
    return ((id (*)(id, SEL, const void *))objc_msgSend)(vc, @selector(iconImageForNode:), node);
}
// node -> file URL via +[TGlobalWindowController urlForNode:] (returns the URL as a CFString via sret).
static NSURL *tps_url_for(TPSNodeRet *node) {
    Class gwc = objc_getClass("TGlobalWindowController");
    if (!gwc || ![gwc respondsToSelector:@selector(urlForNode:)]) return nil;
    TPSStrRet r = ((TPSStrRet (*)(Class, SEL, const void *))objc_msgSend)(gwc, @selector(urlForNode:), node);
    if (!r.ref) return nil;
    NSString *s = (__bridge_transfer NSString *)(CFStringRef)r.ref;  // TString ctor retained it -> ARC balances
    if ([s hasPrefix:@"file:"]) return [NSURL URLWithString:s];
    if ([s hasPrefix:@"/"])     return [NSURL fileURLWithPath:s];
    return nil;
}
// Finder's current selection as an item index (lowest selected), via the collection's selectionIndexPaths
// (safe public read). Aligns with our order because we build items from the SAME nodes. -1 = no selection.
static NSInteger tps_finder_selection(id vc) {
    if (![vc respondsToSelector:@selector(collectionView)]) return -1;
    @try {
        id cv = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(collectionView));
        if (![cv isKindOfClass:[NSCollectionView class]]) return -1;
        NSInteger best = -1;
        for (NSIndexPath *ip in [(NSCollectionView *)cv selectionIndexPaths]) {
            NSInteger it = (NSInteger)[ip item];
            if (best < 0 || it < best) best = it;
        }
        return best;
    } @catch (__unused NSException *e) { return -1; }
}

// MIRROR Finder's ACTUAL gallery (Phase A). Items come straight from Finder's nodes — itemCount +
// nodeAtIndex: + iconImageForNode: + urlForNode: — so the carousel shows EXACTLY what Finder shows:
// correct order, sort, and the live hidden-files toggle (Shift-Cmd-.), with Finder's real icons.
// Selection is read from the collection's selectionIndexPaths (aligns, same nodes). A folder^count
// signature detects navigation / hidden-toggle so we rebuild only when the item set changes.
static void tps_sync(id vc, NSView *carousel, BOOL selectionOnly) {
    unsigned long long count = 0;
    @try { count = tps_item_count(vc); } @catch (__unused NSException *e) {}

    BOOL rebuilt = NO;
    if (!selectionOnly) {
        NSURL *folder = tps_current_folder(carousel.window);          // for change-detection only
        unsigned long sig = ((unsigned long)(folder ? folder.path.hash : 0)) ^ ((unsigned long)count << 1);
        NSNumber *lastSig = objc_getAssociatedObject(carousel, kSigKey);
        if (!lastSig || lastSig.unsignedLongValue != sig) {          // nav or hidden-toggle changed the set
            tps_logf([NSString stringWithFormat:@"sync: folder=%@ count=%llu (rebuild from Finder nodes)", folder.path, count]);
            NSArray<NSURLResourceKey> *keys = @[NSURLContentModificationDateKey, NSURLFileSizeKey,
                                                NSURLLocalizedTypeDescriptionKey, NSURLIsDirectoryKey];
            NSDateFormatter *df = [NSDateFormatter new];
            df.dateStyle = NSDateFormatterMediumStyle; df.timeStyle = NSDateFormatterShortStyle;
            NSMutableArray<TPSItem *> *items = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
            for (unsigned long long i = 0; i < count; i++) {
                TPSNodeRet node; memset(&node, 0, sizeof(node));
                @try { node = tps_node_at(vc, i); } @catch (__unused NSException *e) {}
                NSImage *icon = nil; NSURL *u = nil;
                if (node.ref) {
                    @try { icon = tps_icon_for(vc, &node); } @catch (__unused NSException *e) {}
                    @try { u = tps_url_for(&node); }         @catch (__unused NSException *e) {}
                }
                // NOTE(leak, Phase A v1): nodeAtIndex: returns a +1-retained TFENode and no safe release
                // symbol was found (stripped binary). Accepted for now — releasing the wrong way crashes.
                NSString *name = u.lastPathComponent ?: @"?";
                NSString *mod = @"", *sz = @"", *kind = @"";
                if (u) { @try {
                    NSDictionary *rv = [u resourceValuesForKeys:keys error:NULL];
                    NSDate *d = rv[NSURLContentModificationDateKey]; if (d) mod = [df stringFromDate:d];
                    BOOL isDir = [rv[NSURLIsDirectoryKey] boolValue];
                    NSNumber *fsz = rv[NSURLFileSizeKey];
                    sz = isDir ? @"--" : (fsz ? [NSByteCountFormatter stringFromByteCount:fsz.longLongValue countStyle:NSByteCountFormatterCountStyleFile] : @"");
                    kind = rv[NSURLLocalizedTypeDescriptionKey] ?: (isDir ? @"Folder" : @"");
                } @catch (__unused NSException *e) {} }
                [items addObject:[[TPSItem alloc] initWithIcon:(icon ?: [NSImage new]) name:name modified:mod size:sz kind:kind]];
            }
            [TPSCarousel update:carousel items:items];
            objc_setAssociatedObject(carousel, kSigKey, @(sig), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            rebuilt = YES;
        }
    }
    // Finder -> carousel selection, read via selectionIndexPaths (aligns since we use the SAME nodes).
    // Push only on change or rebuild so layout-pass syncs don't clobber the user's own scroll (Stage 2a).
    NSInteger fidx = tps_finder_selection(vc);
    NSNumber *lastF = objc_getAssociatedObject(carousel, kSelKey);
    if (rebuilt || !lastF || lastF.integerValue != fidx) {
        objc_setAssociatedObject(carousel, kSelKey, @(fidx), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSInteger n = [TPSCarousel imageCount:carousel];
        NSInteger idx = (fidx >= 0 && fidx < n) ? fidx : 0;          // default to TOP (matches Finder's auto-select)
        [TPSCarousel setSelected:carousel index:idx];
    }
}

// Schedule ONE deferred mount+sync per runloop turn, coalesced per VC. CRITICAL (diag-confirmed): the
// gallery VC's view is NOT parented into its container synchronously inside configureView/
// updateLayoutController — [self view].superview == nil at that instant; it IS parented by the next
// main-loop turn (probe-confirmed). So we defer the WHOLE mount (tps_reassert: addSubview+hide) AND the
// data sync to the next turn, where the container exists. A dispatch_async(main) block also lands AFTER
// Finder's current layout pass, so the view surgery never runs inside a constraint/layout critical section.
// Coalesced per VC (the carousel may not exist yet); a full request downgrades a pending selection-only one.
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
            NSView *carousel = tps_reassert(v);                // mount+hide NOW (container parented this turn)
            if (carousel) tps_sync(v, carousel, selOnly);
        } @catch (__unused NSException *e) {}
    });
}

// ---- The hooks (plain NSObject shim; ZKSwizzle'd onto the gallery VC from the gated install) --------
// All five are verified 0-arg void overrides on TGalleryCollectionViewController; ZKOrig(void) chains
// Finder's original IMP through the ObjC runtime (PAC-correct — never a raw IMP write). Swizzle the BASE
// class; the live NSKVONotifying_TGalleryCollectionViewController subclass inherits the hooks.

@interface TPS_TGalleryCollectionViewController : NSObject @end
@implementation TPS_TGalleryCollectionViewController

// Gallery entry (fresh VC per list<->gallery switch). Finder builds the tree first, then we mount+hide.
- (void)configureView {
    ZKOrig(void);
    tps_log("configureView FIRED");                                   // [diag] hook is live
    @try { tps_schedule(self, NO); }
    @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"configureView EXC %@ — %@", e.name, e.reason]); }
}

// Primary guarantee pass (configureView's deferred mount can precede parenting): re-mount if gone,
// re-raise topmost, re-hide A+B. Also the in-place-navigation trigger (fires on nav; signature rebuilds).
- (void)updateLayoutController {
    ZKOrig(void);
    @try { tps_schedule(self, NO); } @catch (__unused NSException *e) {}
}

// NOTE: we deliberately do NOT hook updateLayoutGuideRelatedConstraintsIfNeeded. It runs INSIDE Finder's
// deactivateConstraints->activateConstraints critical section; mutating the view tree there risks an
// uncatchable Auto Layout re-entrancy exception deep in Finder (adversarial-verify finding). configureView
// + updateLayoutController — whose reassert runs AFTER the constraint pass — already cover mount+hide.

// Destruction funnel (no custom -dealloc on this class). Un-hide + remove BEFORE ZKOrig, while valid.
- (void)aboutToTearDown {
    @try { tps_teardown(self); } @catch (__unused NSException *e) {}
    ZKOrig(void);
}

// Selection funnel. ZKOrig first (Finder completes its own handling + hero retarget), then a deferred
// selection-only mirror — never read -selectedIndexes synchronously inside Finder's own pass.
- (void)selectionChanged {
    ZKOrig(void);
    @try { tps_schedule(self, YES); } @catch (__unused NSException *e) {}
}

@end

// ---- Gated install (called from the constructor AFTER the kill-switch + bundle gate) ----------------
void imagekit_install(void) {
    tps_log("install: enter");                                        // [diag] constructor reached install
    Class cls = objc_getClass("TGalleryCollectionViewController");
    tps_log(cls ? "install: gallery class FOUND" : "install: gallery class NIL (too early?)");
    if (!cls) return;                                                 // not Finder / class gone -> no-op
    BOOL ok = ZKSwizzle(TPS_TGalleryCollectionViewController, TGalleryCollectionViewController);
    tps_log(ok ? "install: ZKSwizzle OK" : "install: ZKSwizzle FAILED");
}