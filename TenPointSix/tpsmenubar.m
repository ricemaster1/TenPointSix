// TenPointSix menu bar (separate dylib for now): SL's opaque bar. The bar's backing layers live in each app
// (-[NSMenuBarRepresentation _rootBackingView], schm1dt's route), so no WindowServer injection is needed.
// REQUIRES a 16:10 display mode (1920x1200 on this MacBook): the bar is then SL's 22 pt below the notch; the notch's
// ~37-pt strip is not handled.
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <CoreText/CoreText.h>
#import "dobby.h"

static CTFontRef (*ctOrig)(CTFontDescriptorRef, CGFloat, const CGAffineTransform *);
static CTFontRef mb_ct(CTFontDescriptorRef d, CGFloat size, const CGAffineTransform *m) {   // schm1dt's swap, SL's own Lucida
    NSDictionary *a = CFBridgingRelease(CTFontDescriptorCopyAttributes(d));
    NSString *name = a[(id)kCTFontNameAttribute];
    if (a[@"NSCTFontUIUsageAttribute"] || !name || [name containsString:@"AppleSystemUIFont"]) {
        NSMutableDictionary *n = [a mutableCopy];
        [n removeObjectForKey:@"NSCTFontTraitsAttribute"]; [n removeObjectForKey:@"NSCTFontUIUsageAttribute"];
        BOOL bold = [name containsString:@"Bold"] || [[a[@"NSCTFontUIUsageAttribute"] description] containsString:@"Emph"];
        n[(id)kCTFontNameAttribute] = bold ? @"LucidaGrande-Bold" : @"LucidaGrande";
        CTFontDescriptorRef nd = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)n);
        CTFontRef f = ctOrig(nd, size, m);
        CFRelease(nd);
        return f;
    }
    return ctOrig(d, size, m);
}

static void mb_log(NSString *s) { NSLog(@"tpsmenubar %@", s); }      // the unified log: sandboxed apps can't write /tmp

// SL's bar as SL draws it (VM pixels — SL ships no bar bitmap; CoreUI drew it): white, a 9-row fade 251 → 214 and the 76
// line at the bottom, 1:1; a bar taller than SL's 22 pt (24 here) is more white on top
static const uint8_t kSLFoot[10] = {251, 246, 242, 238, 233, 229, 224, 219, 214, 76};
static id mb_bar(CGFloat pt, CGFloat scale) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%g@%g", pt, scale];
    if (cache[key]) return cache[key];
    int s = (int)MAX(1, round(scale)), h = (int)round(MAX(pt, 10) * s);
    uint8_t *px = malloc((size_t)h * 4);
    for (int y = 0; y < h; y++) { int up = (h - 1 - y) / s; uint8_t v = up < 10 ? kSLFoot[9 - up] : 255; px[y * 4] = px[y * 4 + 1] = px[y * 4 + 2] = v; px[y * 4 + 3] = 255; }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, 1, h, 8, 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c); CGColorSpaceRelease(cs); free(px);
    cache[key] = (__bridge_transfer id)img;
    return cache[key];
}
static NSImage *mb_art(NSString *name) {
    static NSBundle *b;
    if (!b) b = [NSBundle bundleWithPath:@"/private/var/ammonia/core/tweaks/TenPointSix.bundle"];
    return [b imageForResource:name];
}

static char kLitKey;                                                  // set by the bar's own highlight call: the view's isHighlighted stays NO
static BOOL mb_lit(id v) { return [objc_getAssociatedObject(v, &kLitKey) boolValue]; }
// SL's selection tab (VM, the open Apple menu): the item view filled, top to bottom, its dark line under it
static const uint8_t kSLTab[22][3] = {{118,145,248},{100,131,248},{97,129,248},{92,126,247},{88,122,247},{85,119,247},{80,116,247},{77,113,247},
    {72,110,247},{68,107,247},{64,105,246},{58,101,246},{54,98,246},{50,96,246},{46,93,245},{44,91,245},{40,88,245},{37,86,245},{34,85,245},
    {36,85,244},{33,84,244},{13,64,216}};
static BOOL mb_hook(Class cls, SEL sel, const char *types, id block, IMP *orig) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m), types)) { mb_log([NSString stringWithFormat:@"skip %s %s (%s)", class_getName(cls), sel_getName(sel), m ? method_getTypeEncoding(m) : "missing"]); return NO; }
    if (orig) *orig = method_getImplementation(m);
    if (!class_addMethod(cls, sel, imp_implementationWithBlock(block), types)) method_setImplementation(m, imp_implementationWithBlock(block));
    return YES;
}

// the bar's backing image with SL's tab across [x0, x1) (an open menu's title): the bar is composited from these layers only
static id mb_bar_tab(NSView *backing, CGFloat x0, CGFloat x1) {
    CGFloat scale = backing.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    int s = (int)MAX(1, round(scale)), w = (int)round(NSWidth(backing.bounds) * s), h = (int)round(NSHeight(backing.bounds) * s);
    if (w < 1 || h < 1) return nil;
    uint8_t *px = malloc((size_t)w * h * 4);
    for (int y = 0; y < h; y++) {
        int up = (h - 1 - y) / s;                                       // points up from the bar's bottom
        uint8_t g = up < 10 ? kSLFoot[9 - up] : 255;
        const uint8_t *t = kSLTab[up < 22 ? 21 - up : 0];
        for (int x = 0; x < w; x++) {
            uint8_t *p = px + ((size_t)y * w + x) * 4;
            BOOL in = x >= x0 * s && x < x1 * s;
            p[0] = in ? t[0] : g; p[1] = in ? t[1] : g; p[2] = in ? t[2] : g; p[3] = 255;
        }
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c); CGColorSpaceRelease(cs); free(px);
    return (__bridge_transfer id)img;
}
static void mb_paint_views(NSArray *views) {
    for (NSView *v in views) {
        if (![v isKindOfClass:NSView.class] || NSHeight(v.bounds) < 1) continue;
        CGFloat scale = v.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 2;
        NSView *lit = nil;                                        // an open menu's title: its tab stays (this runs constantly)
        for (NSView *i in v.subviews) if (mb_lit(i)) lit = i;
        static char kTabKey;
        NSString *span = lit ? NSStringFromRect(lit.frame) : nil;
        if (span && [objc_getAssociatedObject(v, &kTabKey) isEqual:span]) continue;
        objc_setAssociatedObject(v, &kTabKey, span, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        id img = lit ? mb_bar_tab(v, NSMinX(lit.frame), NSMaxX(lit.frame)) : mb_bar(NSHeight(v.bounds), scale);
        if (!img || v.layer.contents == img) continue;
        v.layer.contents = img;
        v.layer.contentsGravity = kCAGravityResize;          // 1 px wide: stretched across only
        v.layer.contentsScale = scale;
    }
}
static void mb_paint(id rep) {
    NSArray *views = nil;
    @try { views = [rep valueForKey:@"_backingViews"]; } @catch (__unused NSException *e) { return; }
    mb_paint_views(views);
}

__attribute__((constructor)) static void tpsmenubar_load(void) {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 15) return;
    BOOL font = DobbyHook(DobbySymbolResolver(NULL, "CTFontCreateWithFontDescriptor"), (void *)mb_ct, (void **)&ctOrig) == 0;   // before anything is laid out
    dispatch_async(dispatch_get_main_queue(), ^{
        static IMP rootOrig;
        BOOL root = mb_hook(NSClassFromString(@"NSMenuBarRepresentation"), NSSelectorFromString(@"_rootBackingView"), "@16@0:8", ^id(id me) {
            id r = ((id (*)(id, SEL))rootOrig)(me, NSSelectorFromString(@"_rootBackingView"));
            mb_paint(me);
            return r;
        }, &rootOrig);
        Class pres = NSClassFromString(@"NSMenuBarPresentationInstance");
        BOOL opaque = pres && mb_hook(object_getClass(pres), NSSelectorFromString(@"_isMenuBarTransparencyEnabled"), "B16@0:8", ^BOOL(id me) { return NO; }, NULL);
        BOOL titles = mb_hook(NSClassFromString(@"NSMenuBarItemView"), @selector(appearance), "@16@0:8", ^id(id me) {   // white on SL's tab
            return [NSAppearance appearanceNamed:mb_lit(me) ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        }, NULL);
        // the Apple menu's title is the Apple character Sequoia draws as its glyph: no title, and the item's image (SL's) shows
        static IMP titleOrig;
        BOOL untitled = mb_hook(NSClassFromString(@"NSMenuBarItemView"), NSSelectorFromString(@"_applicableTitle"), "@16@0:8", ^id(id me) {
            SEL ia = NSSelectorFromString(@"_isAppleMenu");
            if ([me respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(me, ia)) return nil;
            return ((id (*)(id, SEL))titleOrig)(me, NSSelectorFromString(@"_applicableTitle"));
        }, &titleOrig);
        // SL's menu bar font: Lucida Grande 14 (bold for the app's own menu), for drawing and for the bar's measuring
        NSFont *(^slFont)(BOOL) = ^NSFont *(BOOL bold) { return [NSFont fontWithName:bold ? @"LucidaGrande-Bold" : @"LucidaGrande" size:14]; };
        static IMP viewFontOrig, itemFontOrig, sizeOrig;
        BOOL drawFont = mb_hook(NSClassFromString(@"NSMenuBarItemView"), NSSelectorFromString(@"_effectiveFont"), "@16@0:8", ^id(id me) {
            NSFont *f = ((id (*)(id, SEL))viewFontOrig)(me, NSSelectorFromString(@"_effectiveFont"));
            return slFont((f.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0) ?: f;
        }, &viewFontOrig);
        BOOL measureFont = mb_hook(NSMenuItem.class, NSSelectorFromString(@"_effectiveFont"), "@16@0:8", ^id(NSMenuItem *me) {
            NSFont *f = ((id (*)(id, SEL))itemFontOrig)(me, NSSelectorFromString(@"_effectiveFont"));
            if (!me.menu || me.menu != NSApp.mainMenu) return f;
            return slFont(me == me.menu.itemArray.firstObject) ?: f;
        }, &itemFontOrig);
        BOOL sized = mb_hook(NSMenuItem.class, NSSelectorFromString(@"_cachedTitleSizeForMeasuring:"), "{CGSize=dd}20@0:8B16", ^NSSize(NSMenuItem *me, BOOL m) {
            NSSize sz = ((NSSize (*)(id, SEL, BOOL))sizeOrig)(me, NSSelectorFromString(@"_cachedTitleSizeForMeasuring:"), m);
            if (!me.menu || me.menu != NSApp.mainMenu || !me.title.length) return sz;
            NSSize lu = [me.title sizeWithAttributes:@{NSFontAttributeName: slFont(me == me.menu.itemArray.firstObject)}];
            return NSMakeSize(ceil(lu.width), MAX(sz.height, ceil(lu.height)));
        }, &sizeOrig);
        // the Apple: the bar tints any image it's given, so SL's glyph is drawn here, in the Apple's own item view
        static IMP drawOrig;
        BOOL appleDraw = mb_hook(NSClassFromString(@"NSMenuBarItemView"), @selector(drawRect:), "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^(NSView *me, NSRect r) {
            SEL ia = NSSelectorFromString(@"_isAppleMenu");
            BOOL isApple = [me respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(me, ia), lit = mb_lit(me);
            NSImage *sl = isApple ? mb_art(lit ? @"menubar-apple-selected" : @"menubar-apple") : nil;
            if (!sl) return ((void (*)(id, SEL, NSRect))drawOrig)(me, @selector(drawRect:), r);
            static BOOL once; if (!once) { once = YES; mb_log([NSString stringWithFormat:@"apple drawn in %@", NSStringFromRect(me.bounds)]); }
            NSRect b = me.bounds;
            [sl drawInRect:NSMakeRect(round(NSMidX(b) - 11), round(NSMidY(b) - 11), 22, 22) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        }, &drawOrig);
        // a menu opening or closing: Sequoia's pill (the selection rect's effect view) out, the item redrawn with SL's tab
        static IMP hiOrig;
        BOOL hi = mb_hook(NSClassFromString(@"NSMenuBarImpl"), NSSelectorFromString(@"_setHighlighted:menuItemView:"), "v28@0:8B16@20", ^(id me, BOOL on, NSView *item) {
            ((void (*)(id, SEL, BOOL, id))hiOrig)(me, NSSelectorFromString(@"_setHighlighted:menuItemView:"), on, item);
            SEL ms = NSSelectorFromString(@"selectionMaterialView");
            id rect = [me respondsToSelector:ms] ? ((id (*)(id, SEL))objc_msgSend)(me, ms) : nil;
            Ivar bv = rect ? class_getInstanceVariable(object_getClass(rect), "_backingView") : NULL;
            NSView *pill = bv ? object_getIvar(rect, bv) : nil;
            if ([pill isKindOfClass:NSView.class] && pill.alphaValue > 0) pill.alphaValue = 0;
            if ([item isKindOfClass:NSView.class]) {
                objc_setAssociatedObject(item, &kLitKey, @(on), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                NSView *backing = item.superview;
                for (NSView *i in backing.subviews) if (i != item && mb_lit(i)) objc_setAssociatedObject(i, &kLitKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                mb_paint_views(@[backing]);
                SEL ua = NSSelectorFromString(@"_updateAttributesFromItemIncludingFont:includingColor:");   // its title white on the tab
                if ([item respondsToSelector:ua]) ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(item, ua, NO, YES);
                item.needsDisplay = YES;
            }
        }, &hiOrig);
        // SL's Apple (SArtFile), at SL's size
        static IMP imageOrig;
        BOOL apple = mb_hook(NSMenuItem.class, @selector(image), "@16@0:8", ^id(NSMenuItem *me) {
            id img = ((id (*)(id, SEL))imageOrig)(me, @selector(image));
            SEL is = NSSelectorFromString(@"_isAppleMenuItem");
            if (![me respondsToSelector:is] || !((BOOL (*)(id, SEL))objc_msgSend)(me, is)) return img;
            NSImage *sl = mb_art(@"menubar-apple");
            if (!sl) return img;
            NSImage *out = [sl copy];
            out.size = NSMakeSize(22, 22);                               // SL's size
            out.template = NO;                                           // SL's grey glossy pixels, not a tinted template
            return out;
        }, &imageOrig);
        mb_log([NSString stringWithFormat:@"install: bar %d opaque %d titles %d ctfont %d font %d/%d/%d apple %d/%d untitled %d highlight %d", root, opaque, titles, font, drawFont, measureFont, sized, apple, appleDraw, untitled, hi]);
        SEL is = NSSelectorFromString(@"_menuBarImpl"), es = NSSelectorFromString(@"forEachRepresentationViewDo:");
        id impl = [NSApp.mainMenu respondsToSelector:is] ? ((id (*)(id, SEL))objc_msgSend)(NSApp.mainMenu, is) : nil;
        if ([impl respondsToSelector:es]) ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(impl, es, ^(id r) { mb_paint(r); });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{   // one-shot: what the bar holds
            if ([impl respondsToSelector:es]) ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(impl, es, ^(id r) {
                NSArray *views = nil; @try { views = [r valueForKey:@"_backingViews"]; } @catch (__unused NSException *e) {}
                for (NSView *v in views) {
                    NSMutableString *out = [NSMutableString stringWithFormat:@"backing %s %@", object_getClassName(v), NSStringFromRect(v.frame)];
                    NSMutableArray *q = [NSMutableArray arrayWithObject:@[v, @0]]; int n = 0;
                    while (q.count && n++ < 40) { NSArray *e = q.firstObject; [q removeObjectAtIndex:0]; NSView *x = e[0]; int d = [e[1] intValue];
                        NSString *extra = [x isKindOfClass:NSTextField.class] ? [NSString stringWithFormat:@" '%@' %@", ((NSTextField *)x).stringValue, ((NSTextField *)x).font.fontName]
                                        : [x isKindOfClass:NSImageView.class] ? [NSString stringWithFormat:@" image %@", NSStringFromSize(((NSImageView *)x).image.size)] : @"";
                        [out appendFormat:@" | %d %s %@%@", d, object_getClassName(x), NSStringFromRect(x.frame), extra];
                        NSInteger i = 0; for (NSView *c in x.subviews) [q insertObject:@[c, @(d + 1)] atIndex:i++]; }
                    mb_log(out);
                }
            });
        });
    });
}
