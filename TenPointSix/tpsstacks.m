#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "ZKSwizzle.h"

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

@interface TPS_StImages : NSObject @end
@implementation TPS_StImages
- (id)imageWithName:(NSString *)n andScaleFactor:(float)s removingOtherScaleFactors:(BOOL)r {
    return st_scrollbar_art(n, s) ?: ZKOrig(id, n, s, r);
}
@end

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
    if (!map) map = @{ @"pileArrow": @"stack-pile-down", @"pileLeftArrow": @"stack-pile-left", @"pileRightArrow": @"stack-pile-right" };
    NSString *n = map[((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("name")) ?: @""];
    CGImageRef sl = n ? st_png(n) : NULL;
    return sl ? (__bridge id)sl : ZKOrig(id);
}
@end

void stacks_install(void) {
    const char *need[] = { "DockGlobals", "Environment", "DOCKStack", "DOCKStackGridLayer", "DOCKStackFanLayer",
                           "DOCKStackExpandedItemLayer", "DOCKStackGridItemLayer", "DOCKStackFanItemLayer", "DOCKStackGoBackButtonLayer",
                           "ECMultiScaleImageCache", "ECMultiScaleImage", "DOCKTileLayer" };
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
    ZKSwizzle(TPS_StMSImage, ECMultiScaleImage);
    ZKSwizzle(TPS_StTile, DOCKTileLayer);
    } @catch (NSException *e) { NSLog(@"tpsstacks: install threw %@: %@", e.name, e.reason); return; }
    NSLog(@"tpsstacks: hooked (darkDock scoped to stacks)");
}
