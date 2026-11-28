#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import "dobby.h"

static CTFontRef (*ctOrig)(CTFontDescriptorRef, CGFloat, const CGAffineTransform *);
static CTFontRef mb_ct(CTFontDescriptorRef d, CGFloat size, const CGAffineTransform *m) {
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

static void mb_log(NSString *s) { NSLog(@"tpsmenubar %@", s); }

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

static char kLitKey;
static BOOL mb_lit(id v) { return [objc_getAssociatedObject(v, &kLitKey) boolValue]; }
static const uint8_t kSLTab[22][3] = {{118,145,248},{100,131,248},{97,129,248},{92,126,247},{88,122,247},{85,119,247},{80,116,247},{77,113,247},
    {72,110,247},{68,107,247},{64,105,246},{58,101,246},{54,98,246},{50,96,246},{46,93,245},{44,91,245},{40,88,245},{37,86,245},{34,85,245},
    {36,85,244},{33,84,244},{13,64,216}};
static const uint8_t kSLMenuSel[18][3] = {{90,122,238},{100,131,248},{96,128,248},{91,124,247},{87,121,247},{81,117,247},{77,114,247},{72,110,247},
    {69,107,247},{63,104,246},{58,101,246},{53,97,246},{49,94,246},{44,91,245},{41,89,245},{38,87,245},{34,85,245},{16,71,236}};
static id mb_column(const uint8_t (*rows)[3], int n, CGFloat pt, CGFloat scale) {
    int sc = (int)MAX(1, round(scale)), h = (int)round(MAX(pt, 1) * sc);
    uint8_t *px = malloc((size_t)h * 4);
    for (int y = 0; y < h; y++) { int up = (h - 1 - y) / sc; const uint8_t *t = rows[up < n ? n - 1 - up : 0]; px[y * 4] = t[0]; px[y * 4 + 1] = t[1]; px[y * 4 + 2] = t[2]; px[y * 4 + 3] = 255; }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, 1, h, 8, 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c); CGColorSpaceRelease(cs); free(px);
    return (__bridge_transfer id)img;
}
static void mb_pill(NSView *pill, BOOL menu) {
    pill.wantsLayer = YES;
    CALayer *L = pill.layer;
    L.cornerRadius = 0; L.masksToBounds = YES;
    if ([pill isKindOfClass:NSVisualEffectView.class]) ((NSVisualEffectView *)pill).maskImage = nil;
    CALayer *tab = [CALayer layer];
    tab.name = @"tps-tab"; tab.contentsGravity = kCAGravityResize; tab.zPosition = 1000;
    tab.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    tab.frame = L.bounds; tab.contentsScale = 2;
    tab.contents = menu ? mb_column(kSLMenuSel, 18, 18, 2) : mb_column(kSLTab, 22, 22, 2);
    [L addSublayer:tab];
}
static BOOL mb_hook(Class cls, SEL sel, const char *types, id block, IMP *orig) {
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m), types)) { mb_log([NSString stringWithFormat:@"skip %s %s (%s)", class_getName(cls), sel_getName(sel), m ? method_getTypeEncoding(m) : "missing"]); return NO; }
    if (orig) *orig = method_getImplementation(m);
    if (!class_addMethod(cls, sel, imp_implementationWithBlock(block), types)) method_setImplementation(m, imp_implementationWithBlock(block));
    return YES;
}

static void mb_paint_views(NSArray *views) {
    for (NSView *v in views) {
        if (![v isKindOfClass:NSView.class] || NSHeight(v.bounds) < 1) continue;
        CGFloat scale = v.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 2;
        id img = mb_bar(NSHeight(v.bounds), scale);
        if (v.layer.contents == img) continue;
        v.layer.contents = img;
        v.layer.contentsGravity = kCAGravityResize;
        v.layer.contentsScale = scale;
    }
}
static NSHashTable *mb_overlays;
static void mb_overlay(NSView *v, NSView *titles) {
    if (![v isKindOfClass:NSView.class]) return;
    if (!mb_overlays) mb_overlays = [NSHashTable weakObjectsHashTable];
    if (objc_getAssociatedObject(v, "titles") != titles) {
        [mb_overlays addObject:v];
        objc_setAssociatedObject(v, "titles", titles, OBJC_ASSOCIATION_ASSIGN);
        for (NSView *i in titles.subviews) i.needsDisplay = YES;
        for (NSView *i in v.subviews) i.needsDisplay = YES;
    }
    NSView *lit = nil;
    for (NSView *i in titles.subviews) if (mb_lit(i)) lit = i;
    static char kSpanKey;
    NSMutableString *span = [NSMutableString stringWithString:lit ? NSStringFromRect(lit.frame) : @"none"];
    for (NSView *i in titles.subviews) [span appendString:NSStringFromRect(i.frame)];
    if ([objc_getAssociatedObject(v, &kSpanKey) isEqual:span] && v.layer.contents) return;
    objc_setAssociatedObject(v, &kSpanKey, span, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat scale = v.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    int s = (int)MAX(1, round(scale)), w = (int)MAX(1, round(NSWidth(v.bounds) * s)), h = (int)MAX(1, round(NSHeight(v.bounds) * s));
    uint8_t *px = malloc((size_t)w * h * 4);
    for (int y = 0; y < h; y++) {
        int up = (h - 1 - y) / s; uint8_t g = up < 10 ? kSLFoot[9 - up] : 255; const uint8_t *t = kSLTab[up < 22 ? 21 - up : 0];
        int x0 = lit ? (int)(NSMinX(lit.frame) * s) : w, x1 = lit ? (int)(NSMaxX(lit.frame) * s) : w;
        for (int x = 0; x < w; x++) { uint8_t *p = px + ((size_t)y * w + x) * 4; BOOL in = x >= x0 && x < x1;
            p[0] = in ? t[0] : g; p[1] = in ? t[1] : g; p[2] = in ? t[2] : g; p[3] = 255; }
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextScaleCTM(c, s, s);
    CGFloat H = NSHeight(v.bounds), fromTop = H - 22 + 16;
    SEL ia = NSSelectorFromString(@"_isAppleMenu"), ts = NSSelectorFromString(@"_applicableTitle"), fs = NSSelectorFromString(@"_effectiveFont"), rs = NSSelectorFromString(@"_titleFieldFrameRect");
    for (NSView *i in titles.subviews) {
        if (![NSStringFromClass(i.class) containsString:@"ItemView"] || NSWidth(i.frame) < 1) continue;
        BOOL on = i == lit, apple = [i respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(i, ia);
        if (apple) {
            NSImage *a = mb_art(on ? @"menubar-apple-selected" : @"menubar-apple");
            CGImageRef ci = [a CGImageForProposedRect:NULL context:nil hints:nil];
            if (ci) CGContextDrawImage(c, CGRectMake(round(NSMidX(i.frame) - 11), round(H / 2 - 11), 22, 22), ci);
            continue;
        }
        NSString *t = [i respondsToSelector:ts] ? ((id (*)(id, SEL))objc_msgSend)(i, ts) : nil;
        NSFont *f = [i respondsToSelector:fs] ? ((id (*)(id, SEL))objc_msgSend)(i, fs) : nil;
        NSRect tr = [i respondsToSelector:rs] ? ((NSRect (*)(id, SEL))objc_msgSend)(i, rs) : i.bounds;
        if (![t isKindOfClass:NSString.class] || !t.length || !f) continue;
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:t
            attributes:@{NSFontAttributeName: f, NSForegroundColorAttributeName: on ? NSColor.whiteColor : NSColor.blackColor}]);
        CGContextSetTextMatrix(c, CGAffineTransformIdentity);
        CGContextSetTextPosition(c, NSMinX(i.frame) + NSMinX(tr), H - fromTop);
        CTLineDraw(line, c);
        CFRelease(line);
    }
    if (v.layer.zPosition < 100) v.layer.zPosition = 100;
    if (v.layer.contentsAreFlipped) {
        CGImageRef up = CGBitmapContextCreateImage(c);
        CGContextRef f2 = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGContextTranslateCTM(f2, 0, h); CGContextScaleCTM(f2, 1, -1);
        CGContextDrawImage(f2, CGRectMake(0, 0, w, h), up);
        CGImageRelease(up);
        v.layer.contents = (__bridge_transfer id)CGBitmapContextCreateImage(f2);
        CGContextRelease(f2);
        v.layer.contentsGravity = kCAGravityResize; v.layer.contentsScale = scale;
        CGContextRelease(c); CGColorSpaceRelease(cs); free(px);
        return;
    }
    v.layer.contents = (__bridge_transfer id)CGBitmapContextCreateImage(c);
    v.layer.contentsGravity = kCAGravityResize; v.layer.contentsScale = scale;
    CGContextRelease(c); CGColorSpaceRelease(cs); free(px);
}
static void mb_paint(id rep) {
    NSArray *views = nil;
    @try { views = [rep valueForKey:@"_backingViews"]; } @catch (__unused NSException *e) { return; }
    static int logged;
    if (logged < 3 && views.count) { logged++;
        NSMutableString *d = [NSMutableString stringWithString:@"backing views:"];
        for (NSView *v in views) { NSUInteger items = 0; for (NSView *s in v.subviews) if ([NSStringFromClass(s.class) containsString:@"ItemView"]) items++;
            [d appendFormat:@" [%s %@ items %lu hidden %d superlayer %s]", object_getClassName(v), NSStringFromRect(v.frame), (unsigned long)items, v.hidden, object_getClassName(v.layer.superlayer)]; }
        mb_log(d);
    }
    if (views.count) mb_paint_views(@[views.firstObject]);
    for (NSUInteger i = 1; i < views.count; i++) mb_overlay(views[i], views.firstObject);
}

static const CGFloat kSLMenuRow = 18, kSLMenuSeparator = 12, kSLMenuPad = 4, kSLMenuFont = 14;
static void mb_menu_white(NSView *me) {
    if (![me isKindOfClass:NSVisualEffectView.class] || me.window.contentView != me) return;
    NSView *w = me.subviews.firstObject;
    if (![w.identifier isEqualToString:@"tps-menu-white"]) {
        w = [[NSView alloc] initWithFrame:me.bounds]; w.identifier = @"tps-menu-white"; w.wantsLayer = YES;
        w.layer.backgroundColor = [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:0.95].CGColor;
        w.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [me addSubview:w positioned:NSWindowBelow relativeTo:nil];
    }
    if (!NSEqualRects(w.frame, me.bounds)) w.frame = me.bounds;
}
static NSColor *mb_sl_disabled(void) { return [NSColor colorWithSRGBRed:145 / 255.0 green:145 / 255.0 blue:146 / 255.0 alpha:1]; }
static char kKeptLit;
static char kForcedLit;
static BOOL mb_row_lit(NSView *v) { return [objc_getAssociatedObject(v, &kForcedLit) boolValue] || ([v respondsToSelector:@selector(isHighlighted)] && ((BOOL (*)(id, SEL))objc_msgSend)(v, @selector(isHighlighted))); }
static void mb_ink(NSView *v, BOOL lit) {
    NSMenuItem *it = [v respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(v, @selector(menuItem)) : nil;
    NSColor *ink = lit ? NSColor.whiteColor : !it || it.enabled ? NSColor.labelColor : mb_sl_disabled();
    for (NSView *f in v.subviews) {
        if ([f isKindOfClass:NSTextField.class] && ((NSTextField *)f).attributedStringValue.length) {
            NSAttributedString *a = ((NSTextField *)f).attributedStringValue;
            if ([[a attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:ink]) continue;
            NSMutableAttributedString *m = [a mutableCopy];
            [m addAttribute:NSForegroundColorAttributeName value:ink range:NSMakeRange(0, m.length)];
            ((NSTextField *)f).attributedStringValue = m;
        } else if ([f isKindOfClass:NSImageView.class]) ((NSImageView *)f).contentTintColor = lit ? NSColor.whiteColor : nil;
    }
    v.needsDisplay = YES;
}
static void mb_keep_lit(NSView *v, BOOL keep);
static void mb_watch_kept(NSView *v) {
    __weak NSView *wv = v;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSView *k = wv;
        if (![objc_getAssociatedObject(k, &kKeptLit) boolValue]) return;
        SEL pi = NSSelectorFromString(@"_popupMenuImpl");
        id im = [k respondsToSelector:pi] ? ((id (*)(id, SEL))objc_msgSend)(k, pi) : nil;
        id open = [im respondsToSelector:@selector(viewPresentingSubmenu)] ? ((id (*)(id, SEL))objc_msgSend)(im, @selector(viewPresentingSubmenu)) : nil;
        if (k.window && open == k) mb_watch_kept(k); else mb_keep_lit(k, NO);
    });
}
static void mb_keep_lit(NSView *v, BOOL keep) {
    BOOL was = [objc_getAssociatedObject(v, &kKeptLit) boolValue];
    objc_setAssociatedObject(v, &kKeptLit, keep ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    mb_ink(v, keep || mb_row_lit(v));
    if (keep && !was) mb_watch_kept(v);
}
static BOOL mb_menus_install(void) {
    NSColor *slDisabled = mb_sl_disabled();
    Class impl = NSClassFromString(@"NSContextMenuImpl");
    static IMP heightOrig, padOrig, fontOrig;
    double (^slRow)(NSMenu *, NSUInteger, double) = ^double(NSMenu *m, NSUInteger i, double h) {
        NSUInteger n = (NSUInteger)m.numberOfItems;
        BOOL help = n && [[m itemAtIndex:0].view.className isEqualToString:@"SCTMenuView"] && !m.supermenu;
        NSMenu *src = i < n ? m : help && i - n < (NSUInteger)NSApp.helpMenu.numberOfItems ? NSApp.helpMenu : nil;
        NSMenuItem *it = src ? [src itemAtIndex:(NSInteger)(src == m ? i : i - n)] : nil;
        BOOL bar = help;
        for (NSMenu *u = (src ?: m).supermenu; u && !bar; u = u.supermenu) bar = u == NSApp.mainMenu;
        return it.isSeparatorItem ? kSLMenuSeparator : h > 17 && h < 27 && !it.view ? kSLMenuRow + bar : h;
    };
    BOOL rows = mb_hook(impl, NSSelectorFromString(@"preferredViewHeightForMenuItemAtIndex:"), "d24@0:8Q16", ^double(id me, NSUInteger i) {
        double h = ((double (*)(id, SEL, NSUInteger))heightOrig)(me, NSSelectorFromString(@"preferredViewHeightForMenuItemAtIndex:"), i);
        NSMenu *m = [me respondsToSelector:@selector(menu)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menu)) : nil;
        return slRow(m, i, h);
    }, &heightOrig);
    BOOL pad = mb_hook(impl, NSSelectorFromString(@"_paddingOnEdge:"), "d24@0:8Q16", ^double(id me, NSUInteger e) {
        double p = ((double (*)(id, SEL, NSUInteger))padOrig)(me, NSSelectorFromString(@"_paddingOnEdge:"), e);
        return p == 5 ? kSLMenuPad : p;
    }, &padOrig);
    BOOL font = mb_hook(object_getClass(NSFont.class), @selector(menuFontOfSize:), "@24@0:8d16", ^NSFont *(id me, CGFloat s) {
        return (s == 0 || s == 13 ? [NSFont fontWithName:@"LucidaGrande" size:kSLMenuFont] : nil) ?: ((NSFont *(*)(id, SEL, CGFloat))fontOrig)(me, @selector(menuFontOfSize:), s);
    }, &fontOrig);
    static IMP insetOrig, targetOrig;
    BOOL inset = mb_hook(NSClassFromString(@"NSTableViewBackedMenuRepresentation"), NSSelectorFromString(@"_styleInsets"), "{NSEdgeInsets=dddd}16@0:8", ^NSEdgeInsets(id me) {
        NSEdgeInsets e = ((NSEdgeInsets (*)(id, SEL))insetOrig)(me, NSSelectorFromString(@"_styleInsets"));
        if (e.top == 5) e.top = kSLMenuPad;
        if (e.bottom == 5) e.bottom = kSLMenuPad;
        return e;
    }, &insetOrig);
    BOOL target = mb_hook(impl, NSSelectorFromString(@"_targetHeight:"), "d20@0:8B16", ^double(id me, BOOL b) {
        double h = ((double (*)(id, SEL, BOOL))targetOrig)(me, NSSelectorFromString(@"_targetHeight:"), b);
        NSMenu *m = [me respondsToSelector:@selector(menu)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menu)) : nil;
        SEL ph = NSSelectorFromString(@"preferredViewHeightForMenuItemAtIndex:");
        Ivar hv = class_getInstanceVariable(object_getClass(me), "_preferredHeights");
        NSArray *cached = hv ? object_getIvar(me, hv) : nil;
        double off = 0;
        BOOL help = m.numberOfItems && [[m itemAtIndex:0].view.className isEqualToString:@"SCTMenuView"] && !m.supermenu;
        NSInteger rows = m.numberOfItems + (help ? NSApp.helpMenu.numberOfItems : 0);
        for (NSInteger i = 0; i < rows; i++) {
            NSMenuItem *it = i < m.numberOfItems ? [m itemAtIndex:i] : [NSApp.helpMenu itemAtIndex:i - m.numberOfItems];
            BOOL shown = (NSUInteger)i < cached.count ? [cached[i] doubleValue] > 0 : !it.hidden && !it.isAlternate;
            if (!shown) continue;
            double seq = ((double (*)(id, SEL, NSUInteger))heightOrig)(me, ph, (NSUInteger)i);
            off += seq - slRow(m, (NSUInteger)i, seq);
        }
        static int n; if (n++ < 8) mb_log([NSString stringWithFormat:@"target %g, SL %g, cached %@", h, h - off, [cached componentsJoinedByString:@","]]);
        return h - off;
    }, &targetOrig);
    static IMP bgLayoutOrig, maskOrig;
    BOOL bg = mb_hook(NSClassFromString(@"NSRootMenuWindowBackgroundView"), @selector(layout), "v16@0:8", ^(NSVisualEffectView *me) {
        ((void (*)(id, SEL))bgLayoutOrig)(me, @selector(layout));
        mb_menu_white(me);
    }, &bgLayoutOrig);
    BOOL corners = mb_hook(NSClassFromString(@"NSPopupMenuWindow"), NSSelectorFromString(@"_cornerMask"), "@16@0:8", ^NSImage *(NSWindow *me) {
        SEL ai = NSSelectorFromString(@"associatedImpl");
        id im = [me respondsToSelector:ai] ? ((id (*)(id, SEL))objc_msgSend)(me, ai) : nil;
        NSMenu *m = [im respondsToSelector:@selector(menu)] ? ((id (*)(id, SEL))objc_msgSend)(im, @selector(menu)) : nil;
        BOOL bar = m.supermenu && m.supermenu == NSApp.mainMenu;
        static NSImage *roundMask, *flatMask;
        if (!roundMask) {
            const CGFloat r = 5;
            NSImage *(^make)(BOOL) = ^NSImage *(BOOL straightTop) {
                NSImage *img = [NSImage imageWithSize:NSMakeSize(2 * r + 1, 2 * r + 1) flipped:NO drawingHandler:^BOOL(NSRect b) {
                    [NSColor.blackColor set];
                    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:b xRadius:r yRadius:r];
                    if (straightTop) [p appendBezierPathWithRect:NSMakeRect(0, r, NSWidth(b), NSHeight(b) - r)];
                    [p fill];
                    return YES;
                }];
                img.capInsets = NSEdgeInsetsMake(r, r, r, r); img.resizingMode = NSImageResizingModeStretch;
                return img;
            };
            roundMask = make(NO); flatMask = make(YES);
        }
        @try { if (me.contentView) [me.contentView setValue:@(bar ? 0 : 5) forKey:@"_materialCornerRadius"]; } @catch (__unused NSException *e) {}
        mb_menu_white(me.contentView);
        return bar ? flatMask : roundMask;
    }, &maskOrig);
    static IMP makeOrig;
    BOOL lightRows = mb_hook(impl, NSSelectorFromString(@"_makeItemViewForMenuItem:filterQuery:appearanceOverride:"), "@40@0:8@16@24@32", ^id(id me, id item, id q, NSAppearance *a) {
        NSView *v = ((id (*)(id, SEL, id, id, id))makeOrig)(me, NSSelectorFromString(@"_makeItemViewForMenuItem:filterQuery:appearanceOverride:"), item, q, [NSAppearance appearanceNamed:NSAppearanceNameAqua]);
        if ([v isKindOfClass:NSView.class]) v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        return v;
    }, &makeOrig);
    static IMP drawOrig, itemLayoutOrig, hiOrig, selFrameOrig;
    Class iv = NSClassFromString(@"NSContextMenuItemView");
    BOOL rowsDrawn = mb_hook(iv, @selector(drawRect:), "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^(NSView *me, NSRect r) {
        NSMenuItem *it = [me respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menuItem)) : nil;
        NSRect b = me.bounds;
        if (it.isSeparatorItem) {
            [[NSColor colorWithSRGBRed:223 / 255.0 green:223 / 255.0 blue:223 / 255.0 alpha:1] set];
            NSRectFill(NSMakeRect(1, me.isFlipped ? NSMinY(b) + 5 : NSMaxY(b) - 6, NSWidth(b) - 2, 1));
            return;
        }
        ((void (*)(id, SEL, NSRect))drawOrig)(me, @selector(drawRect:), r);
        if (!it.hasSubmenu) return;
        BOOL lit = [objc_getAssociatedObject(me, &kKeptLit) boolValue] || mb_row_lit(me);
        CGFloat x1 = NSWidth(b) - 11, mid = NSMidY(b);
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(x1 - 8, mid - 5)]; [p lineToPoint:NSMakePoint(x1, mid)]; [p lineToPoint:NSMakePoint(x1 - 8, mid + 5)]; [p closePath];
        [(lit ? NSColor.whiteColor : [NSColor colorWithSRGBRed:108 / 255.0 green:108 / 255.0 blue:109 / 255.0 alpha:1]) set];
        [p fill];
    }, &drawOrig);
    BOOL arrowHidden = mb_hook(iv, @selector(layout), "v16@0:8", ^(NSView *me) {
        ((void (*)(id, SEL))itemLayoutOrig)(me, @selector(layout));
        NSMenuItem *it = [me respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menuItem)) : nil;
        if (it && !it.enabled) for (NSTextField *f in me.subviews)
            if ([f isKindOfClass:NSTextField.class] && [f.stringValue isEqualToString:it.title] && f.attributedStringValue.length
                && ![[f.attributedStringValue attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:slDisabled]) {
                NSMutableAttributedString *m = [f.attributedStringValue mutableCopy];
                [m addAttribute:NSForegroundColorAttributeName value:slDisabled range:NSMakeRange(0, m.length)];
                f.attributedStringValue = m;
            }
        if (!it.hasSubmenu) return;
        NSTextField *arrow = nil;
        for (NSTextField *f in me.subviews)
            if ([f isKindOfClass:NSTextField.class] && f.stringValue.length && [[f.stringValue stringByReplacingOccurrencesOfString:@"￼" withString:@""] length] == 0 && (!arrow || NSMinX(f.frame) > NSMinX(arrow.frame))) arrow = f;
        if (arrow && !arrow.hidden) arrow.hidden = YES;
    }, &itemLayoutOrig);
    BOOL relit = mb_hook(NSClassFromString(@"NSMenuItemView"), @selector(setHighlighted:), "v20@0:8B16", ^(NSView *me, BOOL on) {
        SEL pi = NSSelectorFromString(@"_popupMenuImpl");
        id im = [me respondsToSelector:pi] ? ((id (*)(id, SEL))objc_msgSend)(me, pi) : nil;
        id open = [im respondsToSelector:@selector(viewPresentingSubmenu)] ? ((id (*)(id, SEL))objc_msgSend)(im, @selector(viewPresentingSubmenu)) : nil;
        if (on) for (NSView *row in me.superview.superview.subviews) for (NSView *o in row.subviews)
            if (o != me && [objc_getAssociatedObject(o, &kKeptLit) boolValue]) mb_keep_lit(o, NO);
        ((void (*)(id, SEL, BOOL))hiOrig)(me, @selector(setHighlighted:), on);
        mb_keep_lit(me, !on && open == me);
    }, &hiOrig);
    static IMP addHiOrig, rmHiOrig;
    BOOL addHi = mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"_addHighlightForView:"), "B24@0:8@16", ^BOOL(id me, NSView *v) {
        BOOL r = ((BOOL (*)(id, SEL, id))addHiOrig)(me, NSSelectorFromString(@"_addHighlightForView:"), v);
        if ([v isKindOfClass:NSView.class]) { objc_setAssociatedObject(v, &kForcedLit, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); mb_ink(v, YES); }
        return r;
    }, &addHiOrig);
    BOOL rmHi = mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"_removeHighlightForView:"), "v24@0:8@16", ^(id me, NSView *v) {
        ((void (*)(id, SEL, id))rmHiOrig)(me, NSSelectorFromString(@"_removeHighlightForView:"), v);
        if ([v isKindOfClass:NSView.class]) { objc_setAssociatedObject(v, &kForcedLit, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); mb_ink(v, [objc_getAssociatedObject(v, &kKeptLit) boolValue] || mb_row_lit(v)); }
    }, &rmHiOrig);
    static IMP presentOrig;
    BOOL kept = mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"setViewPresentingSubmenu:"), "v24@0:8@16", ^(id me, NSView *v) {
        NSView *old = [me respondsToSelector:@selector(viewPresentingSubmenu)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(viewPresentingSubmenu)) : nil;
        ((void (*)(id, SEL, id))presentOrig)(me, NSSelectorFromString(@"setViewPresentingSubmenu:"), v);
        if (old && old != v) mb_keep_lit(old, NO);
    }, &presentOrig);
    BOOL selWide = mb_hook(impl, NSSelectorFromString(@"_selectionLayerFrameForView:"), "{CGRect={CGPoint=dd}{CGSize=dd}}24@0:8@16", ^NSRect(id me, NSView *v) {
        NSRect f = ((NSRect (*)(id, SEL, id))selFrameOrig)(me, NSSelectorFromString(@"_selectionLayerFrameForView:"), v);
        if (![v isKindOfClass:NSView.class]) return f;
        return NSMakeRect(0, NSMinY(f) - (NSHeight(v.bounds) - NSHeight(f)) / 2, NSWidth(v.bounds), NSHeight(v.bounds));
    }, &selFrameOrig);
    static IMP keyOrig;
    BOOL keys = mb_hook(iv, NSSelectorFromString(@"updateBadgeColor:keyEquivalentColor:highlightingState:"), "v36@0:8@16@24B32", ^(NSView *me, NSColor *badge, NSColor *key, BOOL lit) {
        NSMenuItem *it = [me respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menuItem)) : nil;
        if (key) key = lit ? NSColor.whiteColor : it.enabled ? NSColor.blackColor : slDisabled;
        ((void (*)(id, SEL, id, id, BOOL))keyOrig)(me, NSSelectorFromString(@"updateBadgeColor:keyEquivalentColor:highlightingState:"), badge, key, lit);
    }, &keyOrig);
    return rows && pad && font && inset && target && bg && corners && rowsDrawn && arrowHidden && relit && selWide && keys && kept && lightRows && addHi && rmHi;
}

#pragma mark - Help menu: SL's search band, category column and rows on Sequoia's search (Shortcut.framework)

static const CGFloat kHelpColumn = 104, kHelpLabelRight = 101, kHelpFieldX = 109, kHelpFieldGap = 6, kHelpIconX = 113, kHelpTextX = 137, kHelpRow = 20, kHelpGap = 6;
static const uint8_t kSLHelpBand[31][3] = {{100,131,248},{100,131,248},{99,130,248},{98,129,248},{96,128,248},{94,127,248},{92,125,248},{90,124,248},{88,122,247},{86,121,247},
    {84,119,247},{81,117,247},{79,115,247},{76,113,247},{73,111,247},{71,109,247},{68,108,246},{65,106,246},{63,104,246},{59,102,246},{57,100,246},{54,98,246},
    {52,96,246},{49,94,246},{46,92,245},{44,91,245},{41,89,245},{40,88,245},{37,87,245},{36,86,245},{15,70,235}};

static NSSearchField *mb_help_field(NSView *bg) { for (NSView *v in bg.subviews) if ([v isKindOfClass:NSSearchField.class]) return (NSSearchField *)v; return nil; }
static NSTextField *mb_help_categoryText(NSTableCellView *cell) { @try { return [cell valueForKey:@"categoryText"]; } @catch (__unused NSException *e) { return nil; } }

static void mb_help_band_layout(NSView *bg) {
    NSSearchField *f = mb_help_field(bg);
    if (!f) return;
    CGFloat dl = kHelpFieldX - NSMinX(f.frame), dr = NSMaxX(f.frame) - (NSWidth(bg.bounds) - kHelpFieldGap);
    for (NSLayoutConstraint *c in bg.constraints) {
        BOOL first = c.firstItem == f, second = c.secondItem == f;
        if (!first && !second) continue;
        NSLayoutAttribute a = first ? c.firstAttribute : c.secondAttribute;
        if (a == NSLayoutAttributeLeading || a == NSLayoutAttributeLeft) { if (fabs(dl) > 0.5) { c.constant += c.constant < 0 ? -dl : dl; bg.needsLayout = YES; } if (c.priority < 999) c.priority = 999; }
        else if (a == NSLayoutAttributeTrailing || a == NSLayoutAttributeRight) { if (fabs(dr) > 0.5) { c.constant += c.constant < 0 ? -dr : dr; bg.needsLayout = YES; } }
    }
    NSFont *lf = [NSFont fontWithName:@"LucidaGrande" size:12];
    if (lf && ![f.font isEqual:lf]) f.font = lf;
    if (f.placeholderString.length) f.placeholderString = @"";
    if (f.focusRingType != NSFocusRingTypeNone) f.focusRingType = NSFocusRingTypeNone;
    NSTextField *l = nil;
    for (NSView *v in bg.subviews) if ([v.identifier isEqualToString:@"tps-help-search"]) l = (NSTextField *)v;
    if (!l) {
        l = [NSTextField labelWithString:@"Search"];
        l.identifier = @"tps-help-search"; l.font = [NSFont fontWithName:@"LucidaGrande-Bold" size:12]; l.textColor = NSColor.whiteColor; l.alignment = NSTextAlignmentRight;
        NSShadow *sh = [NSShadow new]; sh.shadowOffset = NSMakeSize(0, -1); sh.shadowBlurRadius = 0; sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.5]; l.shadow = sh;
        [bg addSubview:l];
    }
    NSRect want = NSMakeRect(kHelpLabelRight - 70, NSMinY(f.frame) + floor((NSHeight(f.frame) - 17) / 2), 70, 17);
    if (!NSEqualRects(l.frame, want)) l.frame = want;
}
static void mb_help_band_draw(NSView *bg) {
    NSRect b = bg.bounds; CGFloat H = NSHeight(b);
    for (int i = 0; i < 31; i++) {
        const uint8_t *c = kSLHelpBand[i];
        [[NSColor colorWithSRGBRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1] setFill];
        NSRectFill(NSMakeRect(0, H - 1 - i, NSWidth(b), 1));
    }
    NSSearchField *f = mb_help_field(bg);
    if (!f) return;
    NSRect r = f.frame; CGFloat rad = NSHeight(r) / 2;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
    [NSColor.whiteColor setFill]; [p fill];
    [NSGraphicsContext saveGraphicsState]; [p addClip];
    [[NSColor colorWithWhite:132 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(r) - 1, NSWidth(r), 1));
    [[NSColor colorWithWhite:216 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(r) - 2, NSWidth(r), 1));
    [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithSRGBRed:182 / 255.0 green:183 / 255.0 blue:186 / 255.0 alpha:1] setStroke];
    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:rad - 0.5 yRadius:rad - 0.5]; rim.lineWidth = 1; [rim stroke];
}

static BOOL mb_help_cat(id mgr, NSInteger row) {
    return row >= 0 && [mgr respondsToSelector:@selector(isCategoryItem:)] && ((BOOL (*)(id, SEL, NSInteger))objc_msgSend)(mgr, @selector(isCategoryItem:), row);
}
static BOOL mb_help_header_cell(NSTableCellView *cell) {
    NSTextField *cat = mb_help_categoryText(cell);
    return cat && !cat.hidden && cat.stringValue.length && cell.textField.stringValue.length == 0;
}
static NSString *mb_help_label_for(NSTableView *tv, NSInteger row) {
    if (row <= 0) return nil;
    NSTableRowView *prev = [tv rowViewAtRow:row - 1 makeIfNecessary:NO];
    NSTableCellView *pc = [prev isKindOfClass:NSTableRowView.class] && prev.numberOfColumns ? [prev viewAtColumn:0] : nil;
    return [pc isKindOfClass:NSTableCellView.class] && mb_help_header_cell(pc) ? mb_help_categoryText(pc).stringValue : nil;
}
static void mb_help_relabel(NSTableCellView *cell) {
    NSTableView *tv = (NSTableView *)cell.superview.superview;
    if (![tv isKindOfClass:NSTableView.class]) return;
    NSInteger row = [tv rowForView:cell];
    if (row < 0) return;
    BOOL header = mb_help_header_cell(cell);
    if (cell.hidden != header) cell.hidden = header;
    if (header) return;
    NSTextField *cat = mb_help_categoryText(cell);
    NSString *label = mb_help_label_for(tv, row);
    if (!cat) return;
    if (cat.hidden != !label) cat.hidden = !label;
    if (label && ![cat.stringValue isEqualToString:label]) { cat.stringValue = label; cat.font = [NSFont fontWithName:@"LucidaGrande" size:11]; cat.textColor = [NSColor colorWithWhite:0 alpha:0.7]; cat.alignment = NSTextAlignmentRight; cat.lineBreakMode = NSLineBreakByClipping; }
}
static void mb_help_free(NSTableCellView *cell) {
    NSArray *subs = @[cell.imageView ?: NSNull.null, cell.textField ?: NSNull.null, mb_help_categoryText(cell) ?: NSNull.null];
    NSMutableArray *gone = [NSMutableArray array];
    for (NSLayoutConstraint *c in cell.constraints) if ([subs containsObject:c.firstItem ?: NSNull.null] || [subs containsObject:c.secondItem ?: NSNull.null]) [gone addObject:c];
    if (gone.count) [cell removeConstraints:gone];
    for (NSView *v in subs) if ([v isKindOfClass:NSView.class]) {
        if (v.constraints.count) [v removeConstraints:v.constraints];
        if (!v.translatesAutoresizingMaskIntoConstraints) v.translatesAutoresizingMaskIntoConstraints = YES;
        if (v.autoresizingMask != NSViewNotSizable) v.autoresizingMask = NSViewNotSizable;
    }
}
static void mb_help_cell(NSTableCellView *cell, id mgr, NSInteger row) {
    if (![cell isKindOfClass:NSTableCellView.class]) return;
    mb_help_free(cell);
    BOOL header = mb_help_header_cell(cell);
    if (cell.hidden != header) cell.hidden = header;
    if (header) return;
    NSTextField *t = cell.textField;
    NSFont *tf = [NSFont fontWithName:@"LucidaGrande" size:13];
    if (t && tf && ![t.font isEqual:tf]) t.font = tf;
    NSImage *img = cell.imageView.image;
    BOOL menuItem = img && fabs(img.size.width - 18) < 0.5 && fabs(img.size.height - 14) < 0.5;
    NSImage *sl = mb_art(menuItem ? @"help-menu-item" : @"help-topic");
    if (sl) {
        cell.imageView.image = sl; cell.imageView.imageScaling = NSImageScaleNone;
        if ([cell respondsToSelector:@selector(setImageNormal:)]) ((void (*)(id, SEL, id))objc_msgSend)(cell, @selector(setImageNormal:), sl);
        if ([cell respondsToSelector:@selector(setImageSelected:)]) ((void (*)(id, SEL, id))objc_msgSend)(cell, @selector(setImageSelected:), sl);
    }
    cell.needsLayout = YES;
}
static void mb_help_cell_layout(NSTableCellView *cell) {
    if (cell.hidden || ![cell.superview.superview isKindOfClass:NSTableView.class]) return;
    mb_help_free(cell);
    CGFloat x0 = NSMinX(cell.frame), rowW = NSWidth(cell.superview.bounds);
    NSImageView *iv = cell.imageView; NSTextField *t = cell.textField, *cat = mb_help_categoryText(cell);
    NSRect want = NSMakeRect(kHelpIconX - x0, (kHelpRow - 16) / 2, 16, 16);
    if (iv && !NSEqualRects(iv.frame, want)) iv.frame = want;
    want = NSMakeRect(kHelpTextX - x0, 1, MAX(10, rowW - 10 - kHelpTextX), 17);
    if (t && !NSEqualRects(t.frame, want)) t.frame = want;
    want = NSMakeRect(-x0, 1, kHelpLabelRight, 17);
    if (cat && !NSEqualRects(cat.frame, want)) cat.frame = want;
    mb_help_relabel(cell);
}
static void mb_help_row_selection(NSTableRowView *row) {
    if (!row.selected) return;
    NSRect b = row.bounds; int H = (int)NSHeight(b);
    for (int i = 0; i < H; i++) {
        const uint8_t *c = kSLMenuSel[MIN(17, (int)round(i * 17.0 / MAX(1, H - 1)))];
        [[NSColor colorWithSRGBRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1] setFill];
        NSRectFill(NSMakeRect(0, NSHeight(b) - 1 - i, NSWidth(b), 1));
    }
}
static void mb_help_table_bg(NSTableView *tv, NSRect clip) {
    NSRect b = tv.bounds;
    [[NSColor colorWithWhite:0 alpha:0.02] setFill];
    NSRectFillUsingOperation(NSMakeRect(kHelpColumn + 1, NSMinY(clip), NSWidth(b) - kHelpColumn - 1, NSHeight(clip)), NSCompositingOperationSourceOver);
    [[NSColor colorWithWhite:0 alpha:0.1] setFill];
    NSRectFillUsingOperation(NSMakeRect(kHelpColumn, NSMinY(clip), 1, NSHeight(clip)), NSCompositingOperationSourceOver);
}

static BOOL mb_help_install(void) {
    if (!dlopen("/System/Library/PrivateFrameworks/Shortcut.framework/Shortcut", RTLD_NOW)) { mb_log(@"help: Shortcut.framework did not load"); return NO; }
    Class bgC = NSClassFromString(@"SCTBackgroundView"), mgrC = NSClassFromString(@"SCTSearchManager"), cellC = NSClassFromString(@"SCTTableCellView"),
          rowC = NSClassFromString(@"SCTTableRowView"), tvC = NSClassFromString(@"SCTTableView"), mvC = NSClassFromString(@"SCTMenuView");
    static IMP bgLayout, hRow, vRow, cellLayout, cellStyle, tvAwake;
    const char *rectArg = "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16";
    BOOL ok = mb_hook(bgC, @selector(layout), "v16@0:8", ^(NSView *me) { ((void (*)(id, SEL))bgLayout)(me, @selector(layout)); mb_help_band_layout(me); }, &bgLayout);
    ok &= mb_hook(bgC, @selector(drawRect:), rectArg, ^(NSView *me, NSRect r) { mb_help_band_draw(me); }, NULL);
    ok &= mb_hook(mgrC, @selector(tableView:heightOfRow:), "d32@0:8@16q24", ^double(id me, NSTableView *tv, NSInteger row) {
        return mb_help_cat(me, row) ? (row == 0 ? 1 : kHelpGap) : kHelpRow;
    }, &hRow);
    ok &= mb_hook(mgrC, @selector(tableView:viewForTableColumn:row:), "@40@0:8@16@24q32", ^id(id me, NSTableView *tv, NSTableColumn *col, NSInteger row) {
        id v = ((id (*)(id, SEL, id, id, NSInteger))vRow)(me, @selector(tableView:viewForTableColumn:row:), tv, col, row);
        mb_help_cell(v, me, row);
        return v;
    }, &vRow);
    ok &= mb_hook(cellC, @selector(layout), "v16@0:8", ^(NSTableCellView *me) { ((void (*)(id, SEL))cellLayout)(me, @selector(layout)); mb_help_cell_layout(me); }, &cellLayout);
    ok &= mb_hook(cellC, @selector(setBackgroundStyle:), "v24@0:8q16", ^(NSTableCellView *me, NSInteger st) {
        ((void (*)(id, SEL, NSInteger))cellStyle)(me, @selector(setBackgroundStyle:), st);
        me.textField.textColor = st == NSBackgroundStyleEmphasized ? NSColor.whiteColor : NSColor.blackColor;
        mb_help_relabel(me);
    }, &cellStyle);
    Class fcC = NSClassFromString(@"SCTSearchFieldCell");
    static IMP textRect;
    ok &= mb_hook(fcC, @selector(drawWithFrame:inView:), "v56@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16@48", ^(NSCell *me, NSRect f, NSView *v) { [me drawInteriorWithFrame:f inView:v]; }, NULL);
    ok &= mb_hook(fcC, @selector(drawingRectForBounds:), "{CGRect={CGPoint=dd}{CGSize=dd}}48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^NSRect(NSCell *me, NSRect b) {
        NSRect r = ((NSRect (*)(id, SEL, NSRect))textRect)(me, @selector(drawingRectForBounds:), b);
        CGFloat dx = (NSMinX(b) + 13) - NSMinX(r);
        if (dx > 0) { r.origin.x += dx; r.size.width -= dx; }
        return r;
    }, &textRect);
    ok &= mb_hook(tvC, @selector(awakeFromNib), "v16@0:8", ^(NSTableView *me) {
        ((void (*)(id, SEL))tvAwake)(me, @selector(awakeFromNib)); me.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular; }, &tvAwake);
    ok &= mb_hook(rowC, @selector(drawSelectionInRect:), rectArg, ^(NSTableRowView *me, NSRect r) { mb_help_row_selection(me); }, NULL);
    ok &= mb_hook(tvC, @selector(drawBackgroundInClipRect:), rectArg, ^(NSTableView *me, NSRect clip) { mb_help_table_bg(me, clip); }, NULL);
    Class flat[] = { mvC, tvC, rowC };
    for (int i = 0; i < 3; i++) ok &= mb_hook(flat[i], @selector(allowsVibrancy), "B16@0:8", ^BOOL(id me) { return NO; }, NULL);
    return ok;
}

__attribute__((constructor)) static void tpsmenubar_load(void) {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 15) return;
    Dl_info self_info = {0}; dladdr((void *)tpsmenubar_load, &self_info);
    BOOL deployed = self_info.dli_fname && strstr(self_info.dli_fname, "/ammonia/");
    if ((deployed && access("/tmp/tenpointsix.off", F_OK) == 0) || ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) return;
    BOOL font = DobbyHook(DobbySymbolResolver(NULL, "CTFontCreateWithFontDescriptor"), (void *)mb_ct, (void **)&ctOrig) == 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        static IMP rootOrig;
        BOOL root = mb_hook(NSClassFromString(@"NSMenuBarRepresentation"), NSSelectorFromString(@"_rootBackingView"), "@16@0:8", ^id(id me) {
            id r = ((id (*)(id, SEL))rootOrig)(me, NSSelectorFromString(@"_rootBackingView"));
            mb_paint(me);
            return r;
        }, &rootOrig);
        Class pres = NSClassFromString(@"NSMenuBarPresentationInstance");
        BOOL opaque = pres && mb_hook(object_getClass(pres), NSSelectorFromString(@"_isMenuBarTransparencyEnabled"), "B16@0:8", ^BOOL(id me) { return NO; }, NULL);
        BOOL titles = mb_hook(NSClassFromString(@"NSMenuBarItemView"), @selector(appearance), "@16@0:8", ^id(id me) {
            return [NSAppearance appearanceNamed:mb_lit(me) ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
        }, NULL);
        static IMP titleOrig;
        BOOL untitled = mb_hook(NSClassFromString(@"NSMenuBarItemView"), NSSelectorFromString(@"_applicableTitle"), "@16@0:8", ^id(id me) {
            SEL ia = NSSelectorFromString(@"_isAppleMenu");
            if ([me respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(me, ia)) return nil;
            return ((id (*)(id, SEL))titleOrig)(me, NSSelectorFromString(@"_applicableTitle"));
        }, &titleOrig);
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
        static IMP drawOrig;
        BOOL appleDraw = mb_hook(NSClassFromString(@"NSMenuBarItemView"), @selector(drawRect:), "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^(NSView *me, NSRect r) {
            for (NSView *o in mb_overlays.allObjects) if (o == me.superview || objc_getAssociatedObject(o, "titles") == me.superview) return;
            SEL ia = NSSelectorFromString(@"_isAppleMenu");
            BOOL isApple = [me respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(me, ia), lit = mb_lit(me);
            NSImage *sl = isApple ? mb_art(lit ? @"menubar-apple-selected" : @"menubar-apple") : nil;
            if (!sl) {
                ((void (*)(id, SEL, NSRect))drawOrig)(me, @selector(drawRect:), r);
                return;
            }
            static BOOL once; if (!once) { once = YES; mb_log([NSString stringWithFormat:@"apple drawn in %@", NSStringFromRect(me.bounds)]); }
            NSRect b = me.bounds;
            [sl drawInRect:NSMakeRect(round(NSMidX(b) - 11), round(NSMidY(b) - 11), 22, 22) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        }, &drawOrig);
        static IMP hiOrig;
        BOOL hi = mb_hook(NSClassFromString(@"NSMenuBarImpl"), NSSelectorFromString(@"_setHighlighted:menuItemView:"), "v28@0:8B16@20", ^(id me, BOOL on, NSView *item) {
            ((void (*)(id, SEL, BOOL, id))hiOrig)(me, NSSelectorFromString(@"_setHighlighted:menuItemView:"), on, item);
            SEL ms = NSSelectorFromString(@"selectionMaterialView");
            id rect = [me respondsToSelector:ms] ? ((id (*)(id, SEL))objc_msgSend)(me, ms) : nil;
            Ivar bv = rect ? class_getInstanceVariable(object_getClass(rect), "_backingView") : NULL;
            NSView *pill = bv ? object_getIvar(rect, bv) : nil;
            if ([item isKindOfClass:NSView.class]) {
                objc_setAssociatedObject(item, &kLitKey, @(on), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                for (NSView *i in item.superview.subviews) if (i != item && mb_lit(i)) objc_setAssociatedObject(i, &kLitKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                SEL ua = NSSelectorFromString(@"_updateAttributesFromItemIncludingFont:includingColor:");
                if ([item respondsToSelector:ua]) ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(item, ua, NO, YES);
                item.needsDisplay = YES;
                SEL ia = NSSelectorFromString(@"_isAppleMenu");
                static int logged; if (logged++ < 16) mb_log([NSString stringWithFormat:@"highlight %d %s %@ apple %d", on, object_getClassName(item), NSStringFromRect(item.frame),
                                                                [item respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(item, ia)]);
                for (NSView *o in mb_overlays.allObjects) {
                    NSView *t = objc_getAssociatedObject(o, "titles");
                    if (t != item.superview) for (NSView *i in t.subviews)
                        if ([NSStringFromClass(i.class) containsString:@"ItemView"]) objc_setAssociatedObject(i, &kLitKey, @(on && NSEqualRects(i.frame, item.frame)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    mb_overlay(o, t);
                }
            }
        }, &hiOrig);
        static IMP selOrig;
        BOOL pillHook = mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"_newSelectionRect"), "@16@0:8", ^id(id me) {
            id rect = ((id (*)(id, SEL))selOrig)(me, NSSelectorFromString(@"_newSelectionRect"));
            Class bar = NSClassFromString(@"NSMenuBarImpl");
            Ivar bv = rect ? class_getInstanceVariable(object_getClass(rect), "_backingView") : NULL;
            NSView *pill = bv ? object_getIvar(rect, bv) : nil;
            static int n; if (n++ < 3) mb_log([NSString stringWithFormat:@"new selection rect for %s: pill %s %@", object_getClassName(me), object_getClassName(pill), pill ? NSStringFromRect(pill.frame) : @"-"]);
            if ([pill isKindOfClass:NSView.class]) mb_pill(pill, !(bar && [me isKindOfClass:bar]));
            return rect;
        }, &selOrig);
        static IMP imageOrig;
        BOOL apple = mb_hook(NSMenuItem.class, @selector(image), "@16@0:8", ^id(NSMenuItem *me) {
            id img = ((id (*)(id, SEL))imageOrig)(me, @selector(image));
            SEL is = NSSelectorFromString(@"_isAppleMenuItem");
            if (![me respondsToSelector:is] || !((BOOL (*)(id, SEL))objc_msgSend)(me, is)) return img;
            static NSImage *blank;
            if (!blank) { blank = [NSImage imageWithSize:NSMakeSize(22, 22) flipped:NO drawingHandler:^BOOL(NSRect r) { return YES; }]; blank.template = NO; }
            return blank;
        }, &imageOrig);
        BOOL menus = mb_menus_install(), help = mb_help_install();
        mb_log([NSString stringWithFormat:@"install: bar %d opaque %d titles %d ctfont %d font %d/%d/%d apple %d/%d untitled %d highlight %d pill %d menus %d help %d", root, opaque, titles, font, drawFont, measureFont, sized, apple, appleDraw, untitled, hi, pillHook, menus, help]);
        SEL is = NSSelectorFromString(@"_menuBarImpl"), es = NSSelectorFromString(@"forEachRepresentationViewDo:");
        id impl = [NSApp.mainMenu respondsToSelector:is] ? ((id (*)(id, SEL))objc_msgSend)(NSApp.mainMenu, is) : nil;
        void (^repaint)(NSString *) = ^(NSString *why) {
            __block int reps = 0;
            id im = [NSApp.mainMenu respondsToSelector:is] ? ((id (*)(id, SEL))objc_msgSend)(NSApp.mainMenu, is) : nil;
            if ([im respondsToSelector:es]) ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(im, es, ^(id r) { reps++; mb_paint(r); });
            static int logged; if (logged++ < 12) mb_log([NSString stringWithFormat:@"repaint (%@): %d bar(s)", why, reps]);
        };
        repaint(@"load");
        for (int k = 0; k < 8; k++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((k + 1) * 0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ repaint([NSString stringWithFormat:@"%.1fs", (k + 1) * 0.5]); });
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) { repaint(@"active"); }];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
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
