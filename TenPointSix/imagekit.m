#import <Cocoa/Cocoa.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "imagekit.h"
#import <unistd.h>
#import <stdio.h>
#import <time.h>

static NSString *const kMountID = @"TPS.imagekit.coverflow";
static const void *kSigKey     = &kSigKey;
static const void *kPendingKey = &kPendingKey;
static const void *kSelOnlyKey = &kSelOnlyKey;
static const void *kSelKey     = &kSelKey;

#define TPS_LOGPATH "/tmp/tenpointsix-debug.log"
static void tps_log(const char *msg) { FILE *f = fopen(TPS_LOGPATH, "a"); if (!f) return; fprintf(f, "%ld %s\n", (long)time(NULL), msg ? msg : "(null)"); fclose(f); }
static void tps_logf(NSString *s) { @try { tps_log(s ? s.UTF8String : "(null)"); } @catch (__unused NSException *e) {} }

static NSView *tps_find_carousel(NSView *container) {
    for (NSView *s in container.subviews)
        if ([s.identifier isEqualToString:kMountID]) return s;
    return nil;
}

static NSView *tps_hero_view(id vc) {
    Class c = objc_getClass("TGalleryCollectionViewController");
    if (!c) return nil;
    Ivar iv = class_getInstanceVariable(c, "_galleryPreviewViewController");
    if (!iv) return nil;
    id hero = object_getIvar(vc, iv);
    if (!hero || ![hero respondsToSelector:@selector(viewIfLoaded)]) return nil;
    return [(NSViewController *)hero viewIfLoaded];
}

static NSView *tps_reassert(id vc) {
    NSView *host = [(NSViewController *)vc view];
    NSView *container = host.superview;
    tps_logf([NSString stringWithFormat:@"reassert: host=%p(%@) container=%p(%@)", (void *)host, host.className, (void *)container, container.className]);
    if (!host || !container) return nil;
    NSView *carousel = tps_find_carousel(container);
    if (!carousel) {
        carousel = [TPSCarousel makeView];
        tps_logf([NSString stringWithFormat:@"reassert: makeView=%p", (void *)carousel]);
        if (!carousel) return nil;
        carousel.identifier = kMountID;
        carousel.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        tps_logf([NSString stringWithFormat:@"mounted in %@ bounds=%@", container.className, NSStringFromRect(container.bounds)]);
    }
    carousel.frame = container.bounds;
    [container addSubview:carousel positioned:NSWindowAbove relativeTo:nil];
    if ([host isKindOfClass:[NSScrollView class]]) {
        NSEdgeInsets ins = [(NSScrollView *)host contentInsets];
        tps_logf([NSString stringWithFormat:@"contentInsets t=%.0f b=%.0f", ins.top, ins.bottom]);
        [TPSCarousel setContentInsetsTop:ins.top bottom:ins.bottom container:carousel];
    }
    host.hidden = YES;
    NSView *hero = tps_hero_view(vc);
    if (hero) hero.hidden = YES;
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

typedef struct { void *ref; unsigned char _pad[16]; } TPSNodeRet;
typedef struct { void *ref; unsigned char _pad[16]; } TPSStrRet;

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

static void tps_sync(id vc, NSView *carousel, BOOL selectionOnly) {
    unsigned long long count = 0;
    @try { count = tps_item_count(vc); } @catch (__unused NSException *e) {}

    BOOL rebuilt = NO;
    if (!selectionOnly) {
        NSURL *folder = tps_current_folder(carousel.window);
        unsigned long sig = ((unsigned long)(folder ? folder.path.hash : 0)) ^ ((unsigned long)count << 1);
        NSNumber *lastSig = objc_getAssociatedObject(carousel, kSigKey);
        if (!lastSig || lastSig.unsignedLongValue != sig) {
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
    NSInteger fidx = tps_finder_selection(vc);
    NSNumber *lastF = objc_getAssociatedObject(carousel, kSelKey);
    if (rebuilt || !lastF || lastF.integerValue != fidx) {
        objc_setAssociatedObject(carousel, kSelKey, @(fidx), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSInteger n = [TPSCarousel imageCount:carousel];
        NSInteger idx = (fidx >= 0 && fidx < n) ? fidx : 0;
        [TPSCarousel setSelected:carousel index:idx];
    }
}

static void tps_schedule(id vc, BOOL selectionOnly) {
    if ([objc_getAssociatedObject(vc, kPendingKey) boolValue]) {
        if (!selectionOnly) objc_setAssociatedObject(vc, kSelOnlyKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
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

@interface TPS_TGalleryCollectionViewController : NSObject @end
@implementation TPS_TGalleryCollectionViewController

- (void)configureView {
    ZKOrig(void);
    tps_log("configureView FIRED");
    @try { tps_schedule(self, NO); }
    @catch (NSException *e) { tps_logf([NSString stringWithFormat:@"configureView EXC %@ — %@", e.name, e.reason]); }
}

- (void)updateLayoutController {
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

void imagekit_install(void) {
    tps_log("install: enter");
    Class cls = objc_getClass("TGalleryCollectionViewController");
    tps_log(cls ? "install: gallery class FOUND" : "install: gallery class NIL (too early?)");
    if (!cls) return;
    BOOL ok = ZKSwizzle(TPS_TGalleryCollectionViewController, TGalleryCollectionViewController);
    tps_log(ok ? "install: ZKSwizzle OK" : "install: ZKSwizzle FAILED");
}