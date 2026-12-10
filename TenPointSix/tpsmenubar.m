// TenPointSix menu bar (separate dylib for now): SL's opaque bar. The bar's backing layers live in each app
// (-[NSMenuBarRepresentation _rootBackingView], schm1dt's route), so no WindowServer injection is needed.
// A 16:10 mode puts the bar (24 pt) below the notch. A notched display's native modes make the bar the strip beside the camera:
// black on top (bezel round the notch), SL's 22-pt bar along its bottom, the Apple, titles and every status item on SL's line.
#import <Cocoa/Cocoa.h>
#import <unistd.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <CoreText/CoreText.h>
#import <CoreWLAN/CoreWLAN.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#import <QuartzCore/QuartzCore.h>
#import <CoreServices/CoreServices.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "dobby.h"
#import "ZKSwizzle.h"
const char *tps_file(const char *name);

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

// SL's bar as SL draws it (VM pixels - SL ships no bar bitmap; CoreUI drew it): white, a 9-row fade 251 → 214 and the 76
// line at the bottom, 1:1; a bar taller than SL's 22 pt (24 here) is more white on top
static const uint8_t kSLFoot[10] = {251, 246, 242, 238, 233, 229, 224, 219, 214, 76};
// a notched display's native modes: the bar is the strip beside the camera (25–44 pt, by model and mode), bezel-black over SL's 22-pt bar
static const CGFloat kSLBar = 22;
static CGFloat mb_headroom(CGFloat bar) {                             // the black over SL's bar; 0 = a 24-pt bar (16:10 modes, other displays)
    if (bar <= 24.5) return 0;
    for (NSScreen *s in NSScreen.screens) if (s.safeAreaInsets.top > 0) return bar - kSLBar;
    return 0;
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
// SL's menu selection (VM, the » menu's Action row and its submenu's Clean Up): 18 rows, a light top line, a dark bottom one
static const uint8_t kSLMenuSel[18][3] = {{90,122,238},{100,131,248},{96,128,248},{91,124,247},{87,121,247},{81,117,247},{77,114,247},{72,110,247},
    {69,107,247},{63,104,246},{58,101,246},{53,97,246},{49,94,246},{44,91,245},{41,89,245},{38,87,245},{34,85,245},{16,71,236}};
// a gradient as a 1-px column image, its rows on the bottom (a taller pill repeats the top row)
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
// Sequoia's selection pill, made by -[NSCocoaMenuImpl _newSelectionRect] (an effect view): squared, SL's tab gradient over it
static void mb_pill(NSView *pill, BOOL menu) {
    pill.wantsLayer = YES;
    CALayer *L = pill.layer;
    L.cornerRadius = 0; L.masksToBounds = YES;
    if ([pill isKindOfClass:NSVisualEffectView.class]) ((NSVisualEffectView *)pill).maskImage = nil;
    CALayer *tab = [CALayer layer];
    tab.name = @"tps-tab"; tab.contentsGravity = kCAGravityResize; tab.zPosition = 1000;
    tab.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    tab.frame = L.bounds; tab.contentsScale = 2;
    tab.contents = menu ? mb_column(kSLMenuSel, 18, 18, 2) : mb_column(kSLTab, 22, 22, 2);   // SL's rows, stretched to the pill's height
    [L addSublayer:tab];
}
BOOL tps_skip(const char *module);                                                       // TenPointSix.m: /tmp/tenpointsix.skip
static BOOL mb_off;                                                                      // set while a skipped group installs
static BOOL mb_hook(Class cls, SEL sel, const char *types, id block, IMP *orig) {
    if (mb_off) return NO;
    Method m = cls ? class_getInstanceMethod(cls, sel) : NULL;
    if (!m || strcmp(method_getTypeEncoding(m), types)) { mb_log([NSString stringWithFormat:@"skip %s %s (%s)", class_getName(cls), sel_getName(sel), m ? method_getTypeEncoding(m) : "missing"]); return NO; }
    if (orig) *orig = method_getImplementation(m);
    if (!class_addMethod(cls, sel, imp_implementationWithBlock(block), types)) method_setImplementation(m, imp_implementationWithBlock(block));
    return YES;
}

// a backing view (over Sequoia's grey selection, under the titles): SL's opaque bar, its tab across the open title
static NSHashTable *mb_overlays;
static void mb_overlay(NSView *v, NSView *titles) {
    if (![v isKindOfClass:NSView.class]) return;
    if (!mb_overlays) mb_overlays = [NSHashTable weakObjectsHashTable];
    if (objc_getAssociatedObject(v, "titles") != titles) {
        [mb_overlays addObject:v];
        objc_setAssociatedObject(v, "titles", titles, OBJC_ASSOCIATION_ASSIGN);
        for (NSView *i in titles.subviews) i.needsDisplay = YES;        // Sequoia's titles drawn before this: gone
        for (NSView *i in v.subviews) i.needsDisplay = YES;
    }
    NSView *lit = nil;
    for (NSView *i in titles.subviews) if (mb_lit(i)) lit = i;
    static char kSpanKey;
    CGFloat top = mb_headroom(NSHeight(v.bounds));
    NSMutableString *span = [NSMutableString stringWithFormat:@"%g %@", top, lit ? NSStringFromRect(lit.frame) : @"none"];
    for (NSView *i in titles.subviews) [span appendString:NSStringFromRect(i.frame)];
    if ([objc_getAssociatedObject(v, &kSpanKey) isEqual:span] && v.layer.contents) return;
    objc_setAssociatedObject(v, &kSpanKey, span, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat scale = v.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    int s = (int)MAX(1, round(scale)), w = (int)MAX(1, round(NSWidth(v.bounds) * s)), h = (int)MAX(1, round(NSHeight(v.bounds) * s));
    uint8_t *px = malloc((size_t)w * h * 4);
    for (int y = 0; y < h; y++) {                                       // SL's opaque bar (covers Sequoia's grey selection), its tab
        int up = (h - 1 - y) / s; BOOL bezel = top > 0 && up >= kSLBar;
        uint8_t g = bezel ? 0 : up < 10 ? kSLFoot[9 - up] : 255; const uint8_t *t = kSLTab[up < 22 ? 21 - up : 0];
        int x0 = lit && !bezel ? (int)(NSMinX(lit.frame) * s) : w, x1 = lit && !bezel ? (int)(NSMaxX(lit.frame) * s) : w;
        for (int x = 0; x < w; x++) { uint8_t *p = px + ((size_t)y * w + x) * 4; BOOL in = x >= x0 && x < x1;
            p[0] = in ? t[0] : g; p[1] = in ? t[1] : g; p[2] = in ? t[2] : g; p[3] = 255; }
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    // every title drawn here, over Sequoia's (this layer is raised above them; the titles' own views don't update mid-menu):
    // black, the open one white on its tab; SL's Apple black or white. SL's baseline: 16 pt under its 22-pt bar's top
    CGContextScaleCTM(c, s, s);
    CGFloat H = NSHeight(v.bounds), fromTop = H - 22 + 16;
    SEL ia = NSSelectorFromString(@"_isAppleMenu"), ts = NSSelectorFromString(@"_applicableTitle"), fs = NSSelectorFromString(@"_effectiveFont"), rs = NSSelectorFromString(@"_titleFieldFrameRect");
    for (NSView *i in titles.subviews) {
        if (![NSStringFromClass(i.class) containsString:@"ItemView"] || NSWidth(i.frame) < 1) continue;
        BOOL on = i == lit, apple = [i respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(i, ia);
        if (apple) {
            NSImage *a = mb_art(on ? @"menubar-apple-selected" : @"menubar-apple");
            CGImageRef ci = [a CGImageForProposedRect:NULL context:nil hints:nil];
            if (ci) CGContextDrawImage(c, CGRectMake(round(NSMidX(i.frame) - 11), round((H - top) / 2 - 11), 22, 22), ci);   // a strip's: on SL's bar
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
    if (v.layer.zPosition < 100) v.layer.zPosition = 100;                  // above the title views
    if (v.layer.contentsAreFlipped) {                                       // a flipped view's layer shows its contents upside down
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
    for (NSView *v in views) mb_overlay(v, views.firstObject);           // all four: the server shows the root (light-ink image) on a dark bar, view 1 on a light one
}
static void mb_apple_image(id rep) {                                  // an Apple view made before the image hook: the blank now, else a relayout sizes it to 0
    static char kImaged;
    SEL ia = NSSelectorFromString(@"_isAppleMenu"), ui = NSSelectorFromString(@"_updateImage"), lm = NSSelectorFromString(@"layoutMenuBar");
    NSArray *views = nil;
    @try { views = [rep valueForKey:@"_backingViews"]; } @catch (__unused NSException *e) { return; }
    BOOL changed = NO;
    for (NSView *v in views) for (NSView *i in v.subviews) {
        if (objc_getAssociatedObject(i, &kImaged) || ![i respondsToSelector:ia] || ![i respondsToSelector:ui] || !((BOOL (*)(id, SEL))objc_msgSend)(i, ia)) continue;
        objc_setAssociatedObject(i, &kImaged, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ((void (*)(id, SEL))objc_msgSend)(i, ui);
        changed = YES;
    }
    if (changed && [rep respondsToSelector:lm]) { ((void (*)(id, SEL))objc_msgSend)(rep, lm); static int n; if (n++ < 2) mb_log(@"apple image refreshed"); }
}
// a strip's status items (every process's): AppKit centres the item in its window (the strip's height); on SL's bar instead. The window
// keeps its height and -[NSStatusBarWindow _retargetEventIfNeeded:] clamps a click anywhere in it into the item: the bezel over it still opens it
static CGFloat mb_window_headroom(NSWindow *w) {
    SEL mh = NSSelectorFromString(@"menuBarHeight");
    return [w respondsToSelector:mh] ? mb_headroom(((CGFloat (*)(id, SEL))objc_msgSend)(w, mh)) : 0;
}
static void mb_item_band(NSWindow *w) {
    SEL ic = NSSelectorFromString(@"itemContentView");
    NSView *icv = [w respondsToSelector:ic] ? ((id (*)(id, SEL))objc_msgSend)(w, ic) : nil;
    for (NSLayoutConstraint *c in w.contentView.constraints)          // -initForStatusItem:'s item.centerY == content.centerY
        if (icv && c.firstItem == icv && c.secondItem == w.contentView && c.firstAttribute == NSLayoutAttributeCenterY && c.secondAttribute == NSLayoutAttributeCenterY) {
            CGFloat dy = mb_window_headroom(w) / 2;                       // down: Auto Layout's y runs down
            if (c.constant != dy) c.constant = dy;
        }
}

// ---- SL's menus (VM, raw 1x: the Finder » menu + its Action submenu, the File menu): 4 pt of padding top and bottom, 18-pt rows
// (19 under the menu bar, in context menus and status items: Finder's, 5 rows at 19; the clock's), 12-pt separators, Lucida Grande 14
// (13 in the 18-pt pop-ups: gear, », File Format); the baseline 5 above the row's bottom (14 / 13 under its top) ----
static const CGFloat kSLMenuRow = 18, kSLMenuSeparator = 12, kSLMenuPad = 4, kSLMenuFont = 14, kSLPopUpFont = 13, kSLBaselineUp = 5;
// SL's text column: ink 22 from the edge in every menu, ✓ or not (VM: context, File, » menus) = a title field at 19, "Label:"'s x.
// The width is per row (VM context/Action/View/File menus): 20 past a plain title (Sequoia: 14); a keyed one 27.5 + the modifiers'
// column short of the edge (View 207, File 212); ▶ sits in the key column (its ink centred on the keys'): 28.5 assumed, no VM menu
// is bound by a ▶ row
static const CGFloat kSLMenuText = 19, kSLMenuRight = 20, kSLMenuKeyGap = 27.5, kSLMenuRightSub = 28.5;
static const CGFloat kSLLabelWidth = 202;                                // SL's Label row (VM: the gear 202 where its rows need 189; context 206, File 212)
static BOOL mb_ctx(NSMenu *m) {                                         // a context menu or a submenu of one
    SEL s = NSSelectorFromString(@"_isContextualMenu");
    for (NSMenu *u = m; u; u = u.supermenu) if ([u respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(u, s)) return YES;
    return NO;
}
static BOOL mb_dark;
static BOOL mb_tall(NSMenu *m) {                                        // SL's 19-pt rows: the menu bar's, the Dock's, a context menu's, a status item's
    if (mb_dark || mb_ctx(m)) return YES;
    NSMenu *top = m;
    for (NSMenu *u = m; u; u = u.supermenu) { if (u == NSApp.mainMenu) return YES; top = u; }
    if (top.numberOfItems && [[top itemAtIndex:0].view.className isEqualToString:@"SCTMenuView"]) return YES;   // Help's composite
    SEL pv = NSSelectorFromString(@"_presentingView");
    NSView *v = [top respondsToSelector:pv] ? ((id (*)(id, SEL))objc_msgSend)(top, pv) : nil;
    return [v isKindOfClass:NSView.class] && [v.window isKindOfClass:NSClassFromString(@"NSStatusBarWindow")];
}
static BOOL mb_label_row(NSView *v) {                                   // tpsfinder's Label row
    for (NSView *s in v.subviews) if ([s.identifier isEqualToString:@"tps-label-title"]) return YES;
    return NO;
}
// the Dock's menus (DockHelper; SL VM, raw 1x, over list rows and the purple Desktop): 19-pt rows, Lucida Grande 14 white; outside in a 2-px
// rim of white at 0.2, a 1-px #111 border at 0.9, the body #1f1f1f at 0.85 - each straight over the backdrop, never over one another - on
// 7-pt outer corners; the rows 4 pt inside the border, the selection and the etched separators (black 0.13 over white 0.2) within it; the
// callout's 26x13 pointer on the tile ringed alike; the submenus the same. Text 24 in from the rim's outer edge, the widest title's
// end 22.8 short of it (28.5 with a submenu row), 137 at least (New Window/Options/Hide/Quit 139, Options/Open 137, its submenu 176).
// The rim reads as SL's only over SL's shadow: a 1-px 0.56 line under it fading over ~10 px (Sequoia's menu shadow: 0.72, then 0.84)
static const CGFloat kDockRing = 3, kDockCorner = 7;                    // rim + border, inside the window's shape
static const CGFloat kDockText = 24, kDockRight = 22.8, kDockRightSub = 28.5, kDockMinWidth = 137;
static CGColorRef mb_dark_body(void) { return [NSColor colorWithSRGBRed:0x1f / 255.0 green:0x1f / 255.0 blue:0x1f / 255.0 alpha:0.85].CGColor; }
static CGColorRef mb_dark_border(void) { return [NSColor colorWithSRGBRed:0x11 / 255.0 green:0x11 / 255.0 blue:0x11 / 255.0 alpha:0.9].CGColor; }
static BOOL mb_rings(CALayer *L, CGPathRef shape) {                     // rim, border, body as fills of disjoint rings of the shape; YES if made now
    CGPathRef in2 = CGPathCreateCopyByStrokingPath(shape, NULL, 4, kCGLineCapButt, kCGLineJoinRound, 10);
    CGPathRef in3 = CGPathCreateCopyByStrokingPath(shape, NULL, 2 * kDockRing, kCGLineCapButt, kCGLineJoinRound, 10);
    CGPathRef ring3 = CGPathCreateCopyByIntersectingPath(shape, in3, false);
    CGPathRef paths[3] = {CGPathCreateCopyByIntersectingPath(shape, in2, false), CGPathCreateCopyBySubtractingPath(ring3, in2, false), CGPathCreateCopyBySubtractingPath(shape, in3, false)};
    NSString *names[3] = {@"tps-dock-rim", @"tps-dock-border", @"tps-dock-body"};
    CGColorRef fills[3] = {[NSColor colorWithWhite:1 alpha:0.2].CGColor, mb_dark_border(), mb_dark_body()};
    BOOL made = NO;
    for (int i = 0; i < 3; i++) {
        CAShapeLayer *k = nil;
        for (CALayer *x in L.sublayers) if ([x.name isEqualToString:names[i]]) k = (CAShapeLayer *)x;
        if (!k) { k = [CAShapeLayer layer]; k.name = names[i]; k.fillColor = fills[i]; [L insertSublayer:k atIndex:(unsigned)i]; made = YES; }   // under the rows
        k.frame = L.bounds;
        k.path = paths[i];
        CGPathRelease(paths[i]);
    }
    CGPathRelease(in2); CGPathRelease(in3); CGPathRelease(ring3);
    return made;
}
static void mb_menu_white(NSView *me) {                                  // the menu's own backdrop (its window's content), not the selection's
    if (![me isKindOfClass:NSVisualEffectView.class] || me.window.contentView != me) return;
    if (mb_dark && [NSStringFromClass(me.superview.class) containsString:@"PopoverFrame"]) return;   // the Dock's callout: its frame paints (mb_callout_paint)
    for (CALayer *l in me.layer.sublayers) if ([l.name hasPrefix:@"kCUIVariant"] && !l.hidden) l.hidden = YES;   // Sequoia's blurred material and its frame's
    me.superview.layer.backgroundColor = NULL;                           // opaque grey: SL's body is our fill alone, the backdrop unblurred through it
    me.window.backgroundColor = NSColor.clearColor;
    me.window.opaque = NO;
    NSView *w = me.subviews.firstObject;
    if (![w.identifier isEqualToString:@"tps-menu-white"]) {
        w = [[NSView alloc] initWithFrame:me.bounds]; w.identifier = @"tps-menu-white"; w.wantsLayer = YES;
        if (!mb_dark) w.layer.backgroundColor = [NSColor colorWithSRGBRed:1 green:1 blue:1 alpha:0.95].CGColor;
        w.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [me addSubview:w positioned:NSWindowBelow relativeTo:nil];
    }
    if (!NSEqualRects(w.frame, me.bounds)) w.frame = me.bounds;
    if (mb_dark && NSWidth(w.bounds) > 2 * kDockCorner && NSHeight(w.bounds) > 2 * kDockCorner) {   // a Dock submenu: SL's rings
        CGPathRef r = CGPathCreateWithRoundedRect(w.bounds, kDockCorner, kDockCorner, NULL);
        mb_rings(w.layer, r);
        CGPathRelease(r);
    }
}
static NSColor *mb_sl_disabled(void) { return [NSColor colorWithSRGBRed:145 / 255.0 green:145 / 255.0 blue:146 / 255.0 alpha:1]; }   // SL's disabled grey
static NSColor *mb_disabled(void) { return mb_dark ? [NSColor colorWithWhite:1 alpha:0.5] : mb_sl_disabled(); }
static char kKeptLit;                                                   // drawn white for its open submenu (Sequoia has it un-highlighted)
static char kForcedLit;                                                 // lit by the impl itself (the Help pointer's showcase): isHighlighted stays NO
static BOOL mb_row_lit(NSView *v) { return [objc_getAssociatedObject(v, &kForcedLit) boolValue] || ([v respondsToSelector:@selector(isHighlighted)] && ((BOOL (*)(id, SEL))objc_msgSend)(v, @selector(isHighlighted))); }
static void mb_ink(NSView *v, BOOL lit) {                               // SL's ink, set outright: white on the selection, else the row's own
    NSMenuItem *it = [v respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(v, @selector(menuItem)) : nil;
    NSColor *ink = lit ? NSColor.whiteColor : !it || it.enabled ? (mb_dark ? NSColor.whiteColor : NSColor.blackColor) : mb_disabled();   // SL: pure black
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
static void mb_watch_kept(NSView *v) {                                  // its submenu can close unannounced (Services; the pointer on a disabled row)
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
static void mb_keep_lit(NSView *v, BOOL keep) {                         // drawn selected for its open submenu (Sequoia has it un-highlighted)
    BOOL was = [objc_getAssociatedObject(v, &kKeptLit) boolValue];
    objc_setAssociatedObject(v, &kKeptLit, keep ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    mb_ink(v, keep || mb_row_lit(v));
    if (keep && !was) mb_watch_kept(v);
}
static BOOL mb_menus_install(void) {
    Class impl = NSClassFromString(@"NSContextMenuImpl");
    static IMP heightOrig, padOrig, fontOrig;
    // SL's row for Sequoia's: 19 under the menu bar (the File menu), 18 in a pop-up (the » menu). The Help menu is a composite:
    // the impl's menu holds only Shortcut's search row; the app's Help items follow it (row i → help item i − 1)
    double (^slRow)(NSMenu *, NSUInteger, double) = ^double(NSMenu *m, NSUInteger i, double h) {
        NSUInteger n = (NSUInteger)m.numberOfItems;
        BOOL help = n && [[m itemAtIndex:0].view.className isEqualToString:@"SCTMenuView"] && !m.supermenu;
        NSMenu *src = i < n ? m : help && i - n < (NSUInteger)NSApp.helpMenu.numberOfItems ? NSApp.helpMenu : nil;
        NSMenuItem *it = src ? [src itemAtIndex:(NSInteger)(src == m ? i : i - n)] : nil;
        BOOL tall = help || mb_tall(src ?: m);
        if (it.view) return h + (tall && mb_label_row(it.view));         // SL's Label row: 36 + the row (VM: 55 in the File and context menus, 54 in the gear's)
        return it.isSeparatorItem ? kSLMenuSeparator : h > 17 && h < 27 ? kSLMenuRow + tall : h;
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
    BOOL font = mb_hook(object_getClass(NSFont.class), @selector(menuFontOfSize:), "@24@0:8d16", ^NSFont *(id me, CGFloat s) {   // measured and drawn alike
        return (s == 0 || s == 13 ? [NSFont fontWithName:@"LucidaGrande" size:kSLMenuFont] : nil) ?: ((NSFont *(*)(id, SEL, CGFloat))fontOrig)(me, @selector(menuFontOfSize:), s);
    }, &fontOrig);
    static IMP popFontOrig;                                              // a pop-up's default: SL's 13 (an app's own font stays)
    BOOL popFont = mb_hook(NSMenu.class, @selector(font), "@16@0:8", ^NSFont *(NSMenu *me) {
        NSFont *f = ((NSFont *(*)(id, SEL))popFontOrig)(me, @selector(font));
        SEL own = NSSelectorFromString(@"_fontOrNilIfDefault");
        if (![me respondsToSelector:own] || ((id (*)(id, SEL))objc_msgSend)(me, own) || mb_tall(me)) return f;
        return [NSFont fontWithName:@"LucidaGrande" size:kSLPopUpFont] ?: f;
    }, &popFontOrig);
    static IMP insetOrig, targetOrig;
    BOOL inset = mb_hook(NSClassFromString(@"NSTableViewBackedMenuRepresentation"), NSSelectorFromString(@"_styleInsets"), "{NSEdgeInsets=dddd}16@0:8", ^NSEdgeInsets(id me) {
        NSEdgeInsets e = ((NSEdgeInsets (*)(id, SEL))insetOrig)(me, NSSelectorFromString(@"_styleInsets"));
        if (e.top == 5) e.top = kSLMenuPad;
        if (e.bottom == 5) e.bottom = kSLMenuPad;
        if (mb_dark) { e.top += kDockRing; e.bottom += kDockRing; }      // the Dock's: the rows inside the rim and border (mb_rings)
        return e;
    }, &insetOrig);
    // the menu's height: Sequoia's own, less what SL's rows take off each shown row (Sequoia's sum keeps its 22s). Never re-summed
    // from the NSMenu's items: Help's search row is a row Sequoia shows but no item of the menu counts (the menu clipped)
    BOOL target = mb_hook(impl, NSSelectorFromString(@"_targetHeight:"), "d20@0:8B16", ^double(id me, BOOL b) {
        double h = ((double (*)(id, SEL, BOOL))targetOrig)(me, NSSelectorFromString(@"_targetHeight:"), b);
        NSMenu *m = [me respondsToSelector:@selector(menu)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menu)) : nil;
        SEL ph = NSSelectorFromString(@"preferredViewHeightForMenuItemAtIndex:");
        Ivar hv = class_getInstanceVariable(object_getClass(me), "_preferredHeights");
        NSArray *cached = hv ? object_getIvar(me, hv) : nil;             // Sequoia's own: 0 for what it doesn't show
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
        return h - off + (mb_dark ? 2 * kDockRing : 0);                 // Sequoia's sum keeps its own insets: the Dock's rings on top
    }, &targetOrig);
    // SL's text column: Sequoia's title sits 6 past the mark column, ✓ or not (images and indents follow it)
    static IMP markOrig, sizeOrig;
    BOOL marks = mb_hook(impl, NSSelectorFromString(@"markWidthsForItem:"), "d24@0:8@16", ^double(id me, NSMenuItem *it) {
        double w = ((double (*)(id, SEL, id))markOrig)(me, NSSelectorFromString(@"markWidthsForItem:"), it);
        return w ? (mb_dark ? kDockText - 2 : kSLMenuText) - 6 : w;     // the Dock's: 2 = the field's inset
    }, &markOrig);
    // the width: SL's from the titles where it can be (custom views, Finder's Label row, bound it unshifted); a pop-up button's
    // ▶/keyed menu Sequoia's, which counts rows without a ✓ column from 12
    BOOL wide = mb_hook(impl, NSSelectorFromString(@"_preferredMenuSize"), "{CGSize=dd}16@0:8", ^NSSize(id me) {
        NSSize z = ((NSSize (*)(id, SEL))sizeOrig)(me, NSSelectorFromString(@"_preferredMenuSize"));
        NSMenu *m = [me respondsToSelector:@selector(menu)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menu)) : nil;
        BOOL sub = NO, keys = NO;
        for (NSMenuItem *it in m.itemArray) if (!it.hidden) { sub |= it.hasSubmenu; keys |= it.keyEquivalent.length > 0; }
        SEL op = NSSelectorFromString(@"_isOwnedByPopUp");
        BOOL popup = [m respondsToSelector:op] && ((BOOL (*)(id, SEL))objc_msgSend)(m, op);
        Ivar modv = class_getInstanceVariable(object_getClass(me), "_maxModifiersWidth");
        double mods = modv && !strcmp(ivar_getTypeEncoding(modv), "d") ? *(double *)((char *)(__bridge void *)me + ivar_getOffset(modv)) : 0;   // Sequoia's: 15 a glyph, as SL's
        double t = 0, row = m.minimumWidth;
        BOOL label = NO;
        NSFont *f = m.font ?: [NSFont menuFontOfSize:0];
        Ivar hv = class_getInstanceVariable(object_getClass(me), "_preferredHeights");
        NSArray *cached = hv ? object_getIvar(me, hv) : nil;             // Sequoia's: 0 for what it doesn't show (an alternate)
        NSArray<NSMenuItem *> *items = m.itemArray;
        for (NSUInteger i = 0; i < items.count; i++) {
            NSMenuItem *it = items[i];
            BOOL shown = cached.count == items.count ? [cached[i] doubleValue] > 0 : !it.hidden && !it.isAlternate;
            if (it.hidden || it.isSeparatorItem) continue;
            if (it.view) { if (shown) row = MAX(row, NSWidth(it.view.frame)); label |= shown && mb_label_row(it.view); continue; }
            double w = (it.image ? 20 : 0) + (it.attributedTitle ? it.attributedTitle.size.width : [it.title sizeWithAttributes:@{NSFontAttributeName: f}].width);   // the image: 16 + 4
            t = MAX(t, w);                                                    // alternates too, as before
            if (shown) row = MAX(row, kSLMenuText + 2 + w + (it.keyEquivalent.length ? kSLMenuKeyGap + mods : it.hasSubmenu ? kSLMenuRightSub : kSLMenuRight));   // 2 = the field's inset
            if (shown && [it respondsToSelector:@selector(badge)] && ((id (*)(id, SEL))objc_msgSend)(it, @selector(badge))) row = MAX(row, z.width);   // a badge ("1 update"): Sequoia's width, SL had none
        }
        if (mb_dark) z.width = MAX(kDockMinWidth, round(kDockText + t + (sub ? kDockRightSub : kDockRight)));
        else if (!sub && !keys) z.width = MAX(z.width, round(kSLMenuText + 2 + t + kSLMenuRight));
        else if (!popup) z.width = round(row);
        else {
            Ivar mv = class_getInstanceVariable(object_getClass(me), "_maxMarkWidth");
            BOOL plainRows = mv && !strcmp(ivar_getTypeEncoding(mv), "d") && *(double *)((char *)(__bridge void *)me + ivar_getOffset(mv)) == 0;
            if (plainRows && z.width > m.minimumWidth + 0.5) z.width += kSLMenuText - 12;
        }
        if (label) z.width = MAX(z.width, kSLLabelWidth);
        return z;
    }, &sizeOrig);
    // the window: SL's white at 0.95 (VM: 242 over black, 255 over white, unblurred), 5-pt corners - a menu-bar menu's top straight under the bar
    static IMP bgLayoutOrig, maskOrig, materialOrig;
    BOOL bg = mb_hook(NSClassFromString(@"NSRootMenuWindowBackgroundView"), @selector(layout), "v16@0:8", ^(NSVisualEffectView *me) {
        ((void (*)(id, SEL))bgLayoutOrig)(me, @selector(layout));
        mb_menu_white(me);
    }, &bgLayoutOrig);
    BOOL bare = mb_hook(NSClassFromString(@"NSRootMenuWindowBackgroundView"), NSSelectorFromString(@"_updateMaterialLayer"), "v16@0:8", ^(NSView *me) {   // a top menu's material, re-shown after our layout
        ((void (*)(id, SEL))materialOrig)(me, NSSelectorFromString(@"_updateMaterialLayer"));
        if ([me.subviews.firstObject.identifier isEqualToString:@"tps-menu-white"]) mb_menu_white(me);
    }, &materialOrig);
    BOOL corners = mb_hook(NSClassFromString(@"NSPopupMenuWindow"), NSSelectorFromString(@"_cornerMask"), "@16@0:8", ^NSImage *(NSWindow *me) {
        if (mb_dark && [NSStringFromClass(me.contentView.superview.class) containsString:@"PopoverFrame"]) return ((NSImage *(*)(id, SEL))maskOrig)(me, NSSelectorFromString(@"_cornerMask"));   // the Dock's callout: Sequoia's shape, pointer and all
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
    // SL's menus are light whatever the app's appearance (dark mode: Sequoia's white ink on SL's white): the rows made Aqua
    static IMP makeOrig;
    BOOL lightRows = mb_hook(impl, NSSelectorFromString(@"_makeItemViewForMenuItem:filterQuery:appearanceOverride:"), "@40@0:8@16@24@32", ^id(id me, id item, id q, NSAppearance *a) {
        NSAppearance *ap = [NSAppearance appearanceNamed:mb_dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];   // the Dock's: white ink
        NSView *v = ((id (*)(id, SEL, id, id, id))makeOrig)(me, NSSelectorFromString(@"_makeItemViewForMenuItem:filterQuery:appearanceOverride:"), item, q, ap);
        if ([v isKindOfClass:NSView.class]) v.appearance = ap;
        return v;
    }, &makeOrig);
    // rows: SL's separator (a 1-pt 223 line 5 under the row's top, 1 in from each side) and its solid ▶
    static IMP drawOrig, itemLayoutOrig, hiOrig, selFrameOrig;
    Class iv = NSClassFromString(@"NSContextMenuItemView");
    BOOL rowsDrawn = mb_hook(iv, @selector(drawRect:), "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^(NSView *me, NSRect r) {
        NSMenuItem *it = [me respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menuItem)) : nil;
        NSRect b = me.bounds;
        if (it.isSeparatorItem) {
            CGFloat y = me.isFlipped ? NSMinY(b) + 5 : NSMaxY(b) - 6;
            if (mb_dark) {                                                   // SL's Dock menus: etched, a dark line over a light one
                CGFloat x = 1 + kDockRing;                                   // 1 inside the border
                [[NSColor colorWithWhite:0 alpha:0.13] set]; NSRectFillUsingOperation(NSMakeRect(x, y, NSWidth(b) - 2 * x, 1), NSCompositingOperationSourceOver);
                [[NSColor colorWithWhite:1 alpha:0.2] set]; NSRectFillUsingOperation(NSMakeRect(x, me.isFlipped ? y + 1 : y - 1, NSWidth(b) - 2 * x, 1), NSCompositingOperationSourceOver);
                return;
            }
            [[NSColor colorWithWhite:0 alpha:1 - 227 / 255.0] set];          // SL's translucent line: 215 over black, 227 over white (body x 0.89)
            NSRectFillUsingOperation(NSMakeRect(1, y, NSWidth(b) - 2, 1), NSCompositingOperationSourceOver);
            return;
        }
        ((void (*)(id, SEL, NSRect))drawOrig)(me, @selector(drawRect:), r);
        if (!it.hasSubmenu) return;
        BOOL lit = [objc_getAssociatedObject(me, &kKeptLit) boolValue] || mb_row_lit(me);
        CGFloat x1 = NSWidth(b) - (mb_dark ? 13 : 11), w = mb_dark ? 7 : 8, mid = me.isFlipped ? NSMinY(b) + 9 : NSMaxY(b) - 9;   // the Dock's: 7 wide, 13 from the rim's edge; ink 4–13 under the top (VM, 18- and 19-pt rows)
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(x1 - w, mid - 5)]; [p lineToPoint:NSMakePoint(x1, mid)]; [p lineToPoint:NSMakePoint(x1 - w, mid + 5)]; [p closePath];
        [(lit || mb_dark ? NSColor.whiteColor : [NSColor colorWithSRGBRed:108 / 255.0 green:108 / 255.0 blue:109 / 255.0 alpha:1]) set];
        [p fill];
    }, &drawOrig);
    BOOL arrowHidden = mb_hook(iv, @selector(layout), "v16@0:8", ^(NSView *me) {
        ((void (*)(id, SEL))itemLayoutOrig)(me, @selector(layout));
        NSMenuItem *it = [me respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menuItem)) : nil;
        if (it && !it.isSeparatorItem && !it.view) mb_ink(me, [objc_getAssociatedObject(me, &kKeptLit) boolValue] || mb_row_lit(me));   // every row's ink, from the start
        if (it && !it.isSeparatorItem && !it.view) {                    // SL's width can be under Sequoia's: the title whole, not clipped
            NSTextField *title = nil;
            for (NSTextField *f in me.subviews) if ([f isKindOfClass:NSTextField.class] && !f.hidden && (!title || NSMinX(f.frame) < NSMinX(title.frame))) title = f;
            CGFloat w = ceil(MAX(title.intrinsicContentSize.width, title.cell.cellSize.width));   // the cell's: the text and its insets
            if (title && NSWidth(title.frame) < w) title.frameSize = NSMakeSize(w, NSHeight(title.frame));
        }
        if (!it.hasSubmenu) return;
        NSTextField *arrow = nil;                                        // Sequoia's chevron: an attachment-only field, the rightmost
        for (NSTextField *f in me.subviews)
            if ([f isKindOfClass:NSTextField.class] && f.stringValue.length && [[f.stringValue stringByReplacingOccurrencesOfString:@"￼" withString:@""] length] == 0 && (!arrow || NSMinX(f.frame) > NSMinX(arrow.frame))) arrow = f;
        if (arrow && !arrow.hidden) arrow.hidden = YES;
    }, &itemLayoutOrig);
    BOOL relit = mb_hook(NSClassFromString(@"NSMenuItemView"), @selector(setHighlighted:), "v20@0:8B16", ^(NSView *me, BOOL on) {
        SEL pi = NSSelectorFromString(@"_popupMenuImpl");                // SL keeps the row whose submenu is open white on blue: ink only,
        id im = [me respondsToSelector:pi] ? ((id (*)(id, SEL))objc_msgSend)(me, pi) : nil;   // Sequoia's highlight state untouched
        id open = [im respondsToSelector:@selector(viewPresentingSubmenu)] ? ((id (*)(id, SEL))objc_msgSend)(im, @selector(viewPresentingSubmenu)) : nil;
        if (on) for (NSView *row in me.superview.superview.subviews) for (NSView *o in row.subviews)   // another row of this menu lit: a kept one lets go
            if (o != me && [objc_getAssociatedObject(o, &kKeptLit) boolValue]) mb_keep_lit(o, NO);    // at once (its submenu closes a beat later)
        ((void (*)(id, SEL, BOOL))hiOrig)(me, @selector(setHighlighted:), on);
        mb_keep_lit(me, !on && open == me);                              // white while selected or kept, the ▶ too
    }, &hiOrig);
    static IMP addHiOrig, rmHiOrig;                                      // the impl's own highlight (the Help pointer's showcase goes this way, never through setHighlighted:)
    BOOL addHi = mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"_addHighlightForView:"), "B24@0:8@16", ^BOOL(id me, NSView *v) {
        BOOL r = ((BOOL (*)(id, SEL, id))addHiOrig)(me, NSSelectorFromString(@"_addHighlightForView:"), v);
        if (r && [v isKindOfClass:NSView.class]) { objc_setAssociatedObject(v, &kForcedLit, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); mb_ink(v, YES); }   // NO = it would not light (disabled)
        return r;
    }, &addHiOrig);
    BOOL rmHi = mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"_removeHighlightForView:"), "v24@0:8@16", ^(id me, NSView *v) {
        ((void (*)(id, SEL, id))rmHiOrig)(me, NSSelectorFromString(@"_removeHighlightForView:"), v);
        if ([v isKindOfClass:NSView.class]) { objc_setAssociatedObject(v, &kForcedLit, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC); mb_ink(v, [objc_getAssociatedObject(v, &kKeptLit) boolValue] || mb_row_lit(v)); }
    }, &rmHiOrig);
    static IMP setHiOrig[2]; Class impls[2] = { NSClassFromString(@"NSCocoaMenuImpl"), NSClassFromString(@"NSContextMenuImpl") };   // the un-highlight of a popped-up menu's row comes this way only
    BOOL setHi = YES;
    for (int k = 0; k < 2; k++) {
        IMP *slot = &setHiOrig[k];
        setHi &= mb_hook(impls[k], NSSelectorFromString(@"_setHighlighted:menuItemView:"), "v28@0:8B16@20", ^(id me, BOOL on, NSView *v) {
            ((void (*)(id, SEL, BOOL, id))*slot)(me, NSSelectorFromString(@"_setHighlighted:menuItemView:"), on, v);
            if (![v isKindOfClass:NSView.class]) return;
            objc_setAssociatedObject(v, &kForcedLit, on ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            mb_ink(v, on || [objc_getAssociatedObject(v, &kKeptLit) boolValue]);
        }, slot);
    }
    static IMP presentOrig;
    BOOL kept = mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"setViewPresentingSubmenu:"), "v24@0:8@16", ^(id me, NSView *v) {
        NSView *old = [me respondsToSelector:@selector(viewPresentingSubmenu)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(viewPresentingSubmenu)) : nil;
        ((void (*)(id, SEL, id))presentOrig)(me, NSSelectorFromString(@"setViewPresentingSubmenu:"), v);
        if (old && old != v) mb_keep_lit(old, NO);                       // its submenu closed: Sequoia's own ink back
    }, &presentOrig);
    // the selection: SL's blue across the whole row
    BOOL selWide = mb_hook(impl, NSSelectorFromString(@"_selectionLayerFrameForView:"), "{CGRect={CGPoint=dd}{CGSize=dd}}24@0:8@16", ^NSRect(id me, NSView *v) {
        NSRect f = ((NSRect (*)(id, SEL, id))selFrameOrig)(me, NSSelectorFromString(@"_selectionLayerFrameForView:"), v);
        if (![v isKindOfClass:NSView.class]) return f;
        NSRect s = NSMakeRect(0, NSMinY(f) - (NSHeight(v.bounds) - NSHeight(f)) / 2, NSWidth(v.bounds), NSHeight(v.bounds));
        return mb_dark ? NSInsetRect(s, kDockRing, 0) : s;               // the Dock's: border to border
    }, &selFrameOrig);
    // ink: SL's black key equivalents (white on the selection)
    static IMP keyOrig;
    BOOL keys = mb_hook(iv, NSSelectorFromString(@"updateBadgeColor:keyEquivalentColor:highlightingState:"), "v36@0:8@16@24B32", ^(NSView *me, NSColor *badge, NSColor *key, BOOL lit) {
        NSMenuItem *it = [me respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(menuItem)) : nil;
        if (key) key = lit || mb_dark ? NSColor.whiteColor : it.enabled ? NSColor.blackColor : mb_disabled();
        ((void (*)(id, SEL, id, id, BOOL))keyOrig)(me, NSSelectorFromString(@"updateBadgeColor:keyEquivalentColor:highlightingState:"), badge, key, lit);
    }, &keyOrig);
    // keys: SL's column is fixed (VM: ⌘ ink 36–25 short of the edge, ⌫ or not); Sequoia's widens with the widest key (⌫: 15), back to 10
    static IMP trailOrig;
    BOOL keyCol = mb_hook(iv, NSSelectorFromString(@"layoutTrailingContents"), "v16@0:8", ^(NSView *me) {
        ((void (*)(id, SEL))trailOrig)(me, NSSelectorFromString(@"layoutTrailingContents"));
        SEL pi = NSSelectorFromString(@"_popupMenuImpl");
        id im = mb_dark || ![me respondsToSelector:pi] ? nil : ((id (*)(id, SEL))objc_msgSend)(me, pi);
        Ivar kv = im ? class_getInstanceVariable(object_getClass(im), "_maxCommandKeyWidth") : NULL;
        double d = kv && !strcmp(ivar_getTypeEncoding(kv), "d") ? *(double *)((char *)(__bridge void *)im + ivar_getOffset(kv)) - 10 : 0;
        if (d <= 0) return;
        const char *names[2] = {"_keyEquivalentTextField", "_modifierTextField"};
        for (int i = 0; i < 2; i++) {
            Ivar fv = class_getInstanceVariable(object_getClass(me), names[i]);
            NSView *f = fv && ivar_getTypeEncoding(fv)[0] == '@' ? object_getIvar(me, fv) : nil;
            if ([f isKindOfClass:NSView.class]) f.frameOrigin = NSMakePoint(NSMinX(f.frame) + d, NSMinY(f.frame));
        }
    }, &trailOrig);
    // the title band (title, key, modifiers): SL's baseline kSLBaselineUp over the row's bottom, the text's ceil(ascender) under the band's top
    static IMP bandOrig;
    BOOL baseline = mb_hook(iv, NSSelectorFromString(@"_verticalTitleAlignment"), "{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8", ^NSRect(NSView *me) {
        NSRect r = ((NSRect (*)(id, SEL))bandOrig)(me, NSSelectorFromString(@"_verticalTitleAlignment"));
        CGFloat H = NSHeight(me.bounds);
        SEL ef = NSSelectorFromString(@"_effectiveFont");
        NSFont *f = [me respondsToSelector:ef] ? ((id (*)(id, SEL))objc_msgSend)(me, ef) : nil;
        if (NSHeight(r) <= 0 || (H != kSLMenuRow && H != kSLMenuRow + 1) || ![f isKindOfClass:NSFont.class]) return r;
        CGFloat top = me.isFlipped ? NSMinY(r) : H - NSMaxY(r), want = H - kSLBaselineUp - ceil(f.ascender);
        r.origin.y += me.isFlipped ? want - top : top - want;
        return r;
    }, &bandOrig);
    static int n; if (n++ < 2) mb_log([NSString stringWithFormat:@"menus: text column %d width %d key column %d baseline %d pop-up font %d", marks, wide, keyCol, baseline, popFont]);
    return baseline && popFont && rows && pad && font && inset && target && marks && wide && bg && bare && corners && rowsDrawn && arrowHidden && relit && selWide && keys && kept && lightRows && addHi && rmHi && setHi && keyCol;
}
static BOOL mb_pill_install(void) {                                     // the selection: SL's gradient over Sequoia's pill
    static IMP selOrig;
    return mb_hook(NSClassFromString(@"NSCocoaMenuImpl"), NSSelectorFromString(@"_newSelectionRect"), "@16@0:8", ^id(id me) {
        id rect = ((id (*)(id, SEL))selOrig)(me, NSSelectorFromString(@"_newSelectionRect"));
        Class bar = NSClassFromString(@"NSMenuBarImpl");
        Ivar bv = rect ? class_getInstanceVariable(object_getClass(rect), "_backingView") : NULL;
        NSView *pill = bv ? object_getIvar(rect, bv) : nil;
        static int n; if (n++ < 3) mb_log([NSString stringWithFormat:@"new selection rect for %s: pill %s %@", object_getClassName(me), object_getClassName(pill), pill ? NSStringFromRect(pill.frame) : @"-"]);
        if ([pill isKindOfClass:NSView.class]) mb_pill(pill, !(bar && [me isKindOfClass:bar]));
        return rect;
    }, &selOrig);
}

#pragma mark - Dock menus (DockHelper only)

// The Dock's menu is a callout: DockHelper pops it on a popover-framed NSPopupMenuWindow whose frame view (_NSPopupMenuWindowPopoverFrame,
// an NSVisualEffectView) draws Sequoia's light material in the callout's shape - body plus the pointer on the tile, the anchor's 13 pt
// inset on every side. SL's black: the material hidden, mb_rings in the frame's own path - it is the window's shape too, so a stroke
// along it was half clipped and half under the body - on SL's corners.
static void mb_callout_paint(NSView *me) {
    CALayer *L = me.layer;
    SEL cp = NSSelectorFromString(@"_copyFrameMaskPathInRect:");
    NSRect b = me.window.contentView.frame;                            // the body: the path hugs the content, the pointer outside it
    if (!L || ![me respondsToSelector:cp] || NSWidth(b) <= 2 * kDockCorner || NSHeight(b) <= 2 * kDockCorner) return;
    CGPathRef p = ((CGPathRef (*)(id, SEL, NSRect))objc_msgSend)(me, cp, me.bounds);
    if (!p) return;
    CGPathRef box = CGPathCreateWithRect(b, NULL), round = CGPathCreateWithRoundedRect(b, kDockCorner, kDockCorner, NULL), corners = CGPathCreateCopyBySubtractingPath(box, round, false);
    CGPathRef shape = CGPathCreateCopyBySubtractingPath(p, corners, false);   // SL's corners, Sequoia's pointer
    BOOL made = mb_rings(L, shape);
    for (CALayer *s in L.sublayers) if ([s.name hasPrefix:@"kCUIVariant"] && !s.hidden) s.hidden = YES;   // Sequoia's material
    static int n; if (made && n++ < 3) { NSMutableString *d = [NSMutableString new]; for (CALayer *s in L.sublayers) [d appendFormat:@" %@(%@)", s.className, s.name ?: @"-"];
        mb_log([NSString stringWithFormat:@"callout %@ body %@ layers:%@", NSStringFromRect(me.bounds), NSStringFromRect(b), d]); }
    CGPathRelease(p); CGPathRelease(box); CGPathRelease(round); CGPathRelease(corners); CGPathRelease(shape);
}
static BOOL mb_callout_install(void) {
    Class pf = NSClassFromString(@"_NSPopupMenuWindowPopoverFrame");
    static IMP initOrig, layoutOrig;
    BOOL arrow = mb_hook(pf, @selector(initWithFrame:), "@48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^id(id me, NSRect f) {
        id r = ((id (*)(id, SEL, NSRect))initOrig)(me, @selector(initWithFrame:), f);
        SEL as = NSSelectorFromString(@"setAnchorSize:");                   // SL's pointer: 26 wide, 13 tall (Sequoia's 21.5x13)
        if ([r respondsToSelector:as]) ((void (*)(id, SEL, NSSize))objc_msgSend)(r, as, NSMakeSize(26, 13));
        return r;
    }, &initOrig);
    BOOL fill = mb_hook(pf, @selector(layout), "v16@0:8", ^(NSView *me) {
        ((void (*)(id, SEL))layoutOrig)(me, @selector(layout));
        mb_callout_paint(me);
    }, &layoutOrig);
    // SL's shadow (fitted over white: 0x7b a1 bf ce d5 db.. vs SL's 90 90 bf bf cc cc..), no inner rim (Sequoia's white 0.1 on the outermost pixel: 0x48 over black, SL's rim 0x33)
    static IMP shadowOrig;
    BOOL shadow = mb_hook(NSClassFromString(@"NSPopupMenuWindow"), NSSelectorFromString(@"shadowParameters"), "@16@0:8", ^id(NSWindow *me) {
        NSMutableDictionary *d = [((id (*)(id, SEL))shadowOrig)(me, NSSelectorFromString(@"shadowParameters")) mutableCopy];
        NSDictionary *sl = @{@"RimDensity": @1, @"RimRadius": @5, @"Density": @0.45, @"Radius": @6, @"InnerRimDensity": @0};
        for (NSString *k in sl) for (NSString *st in @[@"Active", @"Inactive"]) d[[NSString stringWithFormat:@"com.apple.WindowShadow%@%@", k, st]] = sl[k];
        return d;
    }, &shadowOrig);
    return arrow && fill && shadow;
}
void dockmenu_install(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        mb_dark = YES; mb_off = NO;
        BOOL menus = mb_menus_install(), pill = mb_pill_install(), callout = mb_callout_install();
        mb_log([NSString stringWithFormat:@"dock menus: menus %d pill %d callout %d", menus, pill, callout]);
    });
}

#pragma mark - Help menu: SL's search band, category column and rows on Sequoia's search (Shortcut.framework)

// SL (VM, 1x): the menu's first 31 rows are the band - its blue gradient and bottom line straight under the menu bar - with
// "Search" (Lucida Bold 12, white, shadow) right-aligned to 101 and the capsule field from 109 to 6 short of the right edge.
// Results: a 104-wide category column (its label Lucida 11 grey on the group's first row, ink ending at 97, a line at 104), 20-pt
// rows, the icon at 113, the title (Lucida 12: "Open With" inks 60 wide, 13 would be 64) from 137, "No Results Found" from 112;
// 4 under the band and under the last row, 7 between groups, 9 over Show All Help Topics;
// the selection its own 20-row gradient across the whole row, title and group label white on it.
// Sequoia keeps the same bones (Shortcut's nib still has the label and a per-cell categoryText): header rows shrink to the gap.
static const CGFloat kHelpColumn = 104, kHelpSearchRight = 101, kHelpLabelRight = 100, kHelpFieldX = 109, kHelpFieldGap = 6, kHelpIconX = 113, kHelpTextX = 137, kHelpStatusX = 112, kHelpRow = 20,
                     kHelpTop = 4, kHelpGap = 7, kHelpAllGap = 9, kHelpBottom = 4;       // under the band, between groups, over Show All Help Topics, under the last row
static const uint8_t kSLHelpBand[31][3] = {{100,131,248},{100,131,248},{99,130,248},{98,129,248},{96,128,248},{94,127,248},{92,125,248},{90,124,248},{88,122,247},{86,121,247},
    {84,119,247},{81,117,247},{79,115,247},{76,113,247},{73,111,247},{71,109,247},{68,108,246},{65,106,246},{63,104,246},{59,102,246},{57,100,246},{54,98,246},
    {52,96,246},{49,94,246},{46,92,245},{44,91,245},{41,89,245},{40,88,245},{37,87,245},{36,86,245},{15,70,235}};
// the selected row (VM, 1x): 20 rows, no light top line, the 222 column line through it
static const uint8_t kSLHelpSel[20][3] = {{92,125,247},{88,123,247},{86,120,247},{81,117,247},{78,114,247},{73,112,247},{71,108,247},{68,107,246},{64,105,246},{62,103,246},
    {57,100,246},{53,97,246},{49,95,246},{46,92,245},{44,91,245},{41,89,245},{39,87,245},{37,86,245},{32,84,244},{15,70,235}};

static void mb_sl_cancel(NSSearchField *f) {                                            // SL's ⊗ (s057 / s059 pressed) as Finder's field, not Sequoia's template (black in a menu)
    Class car = NSClassFromString(@"TenPointSix.TPSCarousel");
    NSImage *(*px)(id, SEL, id) = (NSImage *(*)(id, SEL, id))objc_msgSend;
    NSImage *x = car ? px(car, @selector(pixelArt:), @"searchfield-cancel") : nil;
    NSButtonCell *cb = [f.cell isKindOfClass:NSSearchFieldCell.class] ? ((NSSearchFieldCell *)f.cell).cancelButtonCell : nil;
    if (!x || !cb || cb.image == x) return;
    cb.image = x; cb.alternateImage = px(car, @selector(pixelArt:), @"searchfield-cancel-pressed"); cb.imageScaling = NSImageScaleNone;
}
static NSSearchField *mb_help_field(NSView *bg) { for (NSView *v in bg.subviews) if ([v isKindOfClass:NSSearchField.class]) return (NSSearchField *)v; return nil; }
static NSTextField *mb_help_categoryText(NSTableCellView *cell) { @try { return [cell valueForKey:@"categoryText"]; } @catch (__unused NSException *e) { return nil; } }

static void mb_help_band_layout(NSView *bg) {
    NSSearchField *f = mb_help_field(bg);
    if (!f) return;
    CGFloat dl = kHelpFieldX - NSMinX(f.frame), dr = NSMaxX(f.frame) - (NSWidth(bg.bounds) - kHelpFieldGap);   // the nib's |-4-[field]-4-| → SL's 109 … 6,
    for (NSLayoutConstraint *c in bg.constraints) {                                      // by the frame Auto Layout just produced (its alignment insets included)
        BOOL first = c.firstItem == f, second = c.secondItem == f;
        if (!first && !second) continue;
        NSLayoutAttribute a = first ? c.firstAttribute : c.secondAttribute;
        if (a == NSLayoutAttributeLeading || a == NSLayoutAttributeLeft) { if (fabs(dl) > 0.5) { c.constant += c.constant < 0 ? -dl : dl; bg.needsLayout = YES; } if (c.priority < 999) c.priority = 999; }
        else if (a == NSLayoutAttributeTrailing || a == NSLayoutAttributeRight) { if (fabs(dr) > 0.5) { c.constant += c.constant < 0 ? -dr : dr; bg.needsLayout = YES; } }
    }
    NSFont *lf = [NSFont fontWithName:@"LucidaGrande" size:12];
    if (lf && ![f.font isEqual:lf]) f.font = lf;
    if (f.placeholderString.length) f.placeholderString = @"";                           // SL's field is plain; the band says Search
    if (f.focusRingType != NSFocusRingTypeNone) f.focusRingType = NSFocusRingTypeNone;
    mb_sl_cancel(f);
    NSTextField *l = nil;
    for (NSView *v in bg.subviews) if ([v.identifier isEqualToString:@"tps-help-search"]) l = (NSTextField *)v;
    if (!l) {
        l = [NSTextField labelWithString:@"Search"];
        l.identifier = @"tps-help-search"; l.font = [NSFont fontWithName:@"LucidaGrande-Bold" size:12]; l.textColor = NSColor.whiteColor; l.alignment = NSTextAlignmentRight;
        NSShadow *sh = [NSShadow new]; sh.shadowOffset = NSMakeSize(0, -1); sh.shadowBlurRadius = 0; sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.5]; l.shadow = sh;
        [bg addSubview:l];
    }
    NSRect want = NSMakeRect(kHelpSearchRight - 70, NSMinY(f.frame) + floor((NSHeight(f.frame) - 17) / 2), 70, 17);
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
    NSRect r = f.frame; CGFloat rad = NSHeight(r) / 2;                                   // SL's capsule: white, grey rim, darker top edge + inner shadow
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad];
    [NSColor.whiteColor setFill]; [p fill];
    [NSGraphicsContext saveGraphicsState]; [p addClip];
    [[NSColor colorWithWhite:132 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(r) - 1, NSWidth(r), 1));
    [[NSColor colorWithWhite:216 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(r) - 2, NSWidth(r), 1));
    [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithSRGBRed:182 / 255.0 green:183 / 255.0 blue:186 / 255.0 alpha:1] setStroke];
    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:rad - 0.5 yRadius:rad - 0.5]; rim.lineWidth = 1; [rim stroke];
}

static BOOL mb_help_cat(id mgr, NSInteger row) {                                         // no titled result there: Shortcut's header rows (and any row past its model)
    return row >= 0 && [mgr respondsToSelector:@selector(isCategoryItem:)] && ((BOOL (*)(id, SEL, NSInteger))objc_msgSend)(mgr, @selector(isCategoryItem:), row);
}
static id mb_help_result(id mgr, NSInteger row) {
    return row >= 0 && [mgr respondsToSelector:@selector(searchResultAtIndex:)] ? ((id (*)(id, SEL, NSInteger))objc_msgSend)(mgr, @selector(searchResultAtIndex:), row) : nil;
}
static NSInteger mb_help_count(id mgr) {
    return [mgr respondsToSelector:@selector(searchResultCount)] ? ((NSInteger (*)(id, SEL))objc_msgSend)(mgr, @selector(searchResultCount)) : 0;
}
static BOOL mb_help_flag(id o, SEL s) { return [o respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(o, s); }
// what a row carries around its 20-pt band: SL's 4 over the first row and under the last one, 9 over Show All Help Topics
static void mb_help_insets(id mgr, NSInteger row, CGFloat *top, CGFloat *bottom) {
    NSInteger n = mb_help_count(mgr);
    *top = *bottom = 0;
    if (n == 0) { if (row == 0) { *top = kHelpTop; *bottom = kHelpBottom; } return; }   // "No Results Found" / "Searching...": the only row
    if (row >= n) return;                                                                // the model already reset, the table not reloaded yet
    if (row == 0) *top = kHelpTop;                                                       // one group: Shortcut makes no header row for it
    else if (!mb_help_cat(mgr, row - 1)) {
        id r = mb_help_result(mgr, row);
        if (mb_help_flag(r, @selector(isShowAllItem)) || mb_help_flag(r, @selector(isShowAllHelpTopicsItem))) *top = kHelpAllGap;
    }
    if (row == n - 1) *bottom = kHelpBottom;
}
static CGFloat mb_help_height(id mgr, NSInteger row) {
    if (row < mb_help_count(mgr) && mb_help_cat(mgr, row)) return row == 0 ? kHelpTop : kHelpGap;   // Shortcut's header rows are SL's gaps
    CGFloat top, bottom;
    mb_help_insets(mgr, row, &top, &bottom);
    return top + kHelpRow + bottom;
}

// Per cell, set when Shortcut hands it out (tableView:viewForTableColumn:row:) and kept on the cell: a reload reuses cells
// across kinds and AppKit doesn't lay a reused cell out again, so nothing here waits for -layout or reads a neighbour row.
static char kHelpKindKey, kHelpBottomKey;
enum { kHelpItem = 1, kHelpStatus, kHelpHeader };
static NSTextField *mb_help_group(NSTableCellView *cell, BOOL make) {                    // SL's group label, beside the group's first row: our own field (categoryText stays Shortcut's)
    for (NSView *v in cell.subviews) if ([v.identifier isEqualToString:@"tps-help-group"]) return (NSTextField *)v;
    if (!make) return nil;
    NSTextField *l = [NSTextField labelWithString:@""];
    l.identifier = @"tps-help-group"; l.font = [NSFont fontWithName:@"LucidaGrande" size:11]; l.alignment = NSTextAlignmentRight; l.lineBreakMode = NSLineBreakByClipping;
    [cell addSubview:l];
    return l;
}
static void mb_help_ink(NSTableCellView *cell, BOOL lit) {                               // SL: the selected row's title and group label go white
    int kind = [objc_getAssociatedObject(cell, &kHelpKindKey) intValue];
    if (kind != kHelpItem && kind != kHelpStatus) return;
    cell.textField.textColor = lit ? NSColor.whiteColor : NSColor.blackColor;
    mb_help_group(cell, NO).textColor = lit ? NSColor.whiteColor : [NSColor colorWithWhite:0 alpha:0.7];
}
static void mb_help_free(NSTableCellView *cell) {                                        // Sequoia's constraints re-place the cell's views after any layout: drop them (again, if a reuse brought some back)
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
// SL's columns, from the row's left edge (x0 = where the cell starts in it), inside the row's 20-pt band
static void mb_help_place(NSTableCellView *cell, CGFloat x0, CGFloat rowW) {
    int kind = [objc_getAssociatedObject(cell, &kHelpKindKey) intValue];
    if (kind != kHelpItem && kind != kHelpStatus) return;
    mb_help_free(cell);
    CGFloat y = [objc_getAssociatedObject(cell, &kHelpBottomKey) doubleValue];           // the band's bottom in the cell (the row's height, gaps included)
    CGFloat tx = (kind == kHelpStatus ? kHelpStatusX : kHelpTextX) - 2;                  // SL's pen positions; a text field starts its text 2 in
    NSImageView *iv = cell.imageView; NSTextField *t = cell.textField, *g = mb_help_group(cell, NO);
    NSRect want = NSMakeRect(kHelpIconX - x0, y + (kHelpRow - 16) / 2, 16, 16);
    if (iv && !NSEqualRects(iv.frame, want)) iv.frame = want;
    want = NSMakeRect(tx - x0, y + 1, MAX(10, rowW - 10 - tx), 17);
    if (t && !NSEqualRects(t.frame, want)) t.frame = want;
    want = NSMakeRect(-x0, y, kHelpLabelRight, 17);                                      // its baseline 1 above the title's
    if (g && !NSEqualRects(g.frame, want)) g.frame = want;
}
static void mb_help_cell(NSTableCellView *cell, id mgr, NSTableView *tv, NSInteger row) {
    if (![cell isKindOfClass:NSTableCellView.class]) return;
    NSTextField *cat = mb_help_categoryText(cell), *t = cell.textField;
    id res = mb_help_result(mgr, row);
    BOOL titled = row < mb_help_count(mgr) && !mb_help_cat(mgr, row);
    int kind = (cat && !cat.hidden) || !t.stringValue.length ? kHelpHeader : titled ? kHelpItem : kHelpStatus;   // Shortcut hides categoryText on every hand-out and shows it on its header rows only
    objc_setAssociatedObject(cell, &kHelpKindKey, @(kind), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (cell.hidden != (kind == kHelpHeader)) cell.hidden = kind == kHelpHeader;         // SL has no header rows: the label sits beside the group's first row
    if (kind == kHelpHeader) return;
    CGFloat top, bottom;
    mb_help_insets(mgr, row, &top, &bottom);
    objc_setAssociatedObject(cell, &kHelpBottomKey, @(bottom), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSFont *tf = [NSFont fontWithName:@"LucidaGrande" size:12];
    if (t && tf && ![t.font isEqual:tf]) t.font = tf;
    NSString *group = kind == kHelpItem && (row == 0 || mb_help_cat(mgr, row - 1)) && [res respondsToSelector:@selector(localizedCategory)]
        ? ((id (*)(id, SEL))objc_msgSend)(res, @selector(localizedCategory)) : nil;      // from Shortcut's model: with one group there is no header row to read it off
    NSTextField *g = mb_help_group(cell, group.length > 0);
    if (g) { g.stringValue = group ?: @""; g.hidden = !group.length; }
    if (kind == kHelpItem) {
        NSImage *img = cell.imageView.image;                                             // Sequoia's menu glyph is 18x14, its topic one 15x15
        BOOL menuItem = [NSStringFromClass([res class]) containsString:@"MenuItem"] || (img && fabs(img.size.width - 18) < 0.5 && fabs(img.size.height - 14) < 0.5);
        NSImage *sl = mb_art(menuItem ? @"help-menu-item" : @"help-topic");
        if (sl) {
            cell.imageView.image = sl; cell.imageView.imageScaling = NSImageScaleNone;
            if ([cell respondsToSelector:@selector(setImageNormal:)]) ((void (*)(id, SEL, id))objc_msgSend)(cell, @selector(setImageNormal:), sl);
            if ([cell respondsToSelector:@selector(setImageSelected:)]) ((void (*)(id, SEL, id))objc_msgSend)(cell, @selector(setImageSelected:), sl);
        }
    }
    mb_help_ink(cell, tv.selectedRow == row);
    NSRect f = row < tv.numberOfRows && tv.numberOfColumns ? [tv frameOfCellAtColumn:0 row:row] : NSZeroRect;   // where the row will put it: the cell isn't in its row yet
    mb_help_place(cell, NSIsEmptyRect(f) ? NSMinX(cell.frame) : NSMinX(f), NSWidth(tv.bounds));
}
static void mb_help_row_selection(NSTableRowView *row) {
    if (!row.selected) return;
    NSTableCellView *cell = row.numberOfColumns ? [row viewAtColumn:0] : nil;
    CGFloat W = NSWidth(row.bounds), y = [cell isKindOfClass:NSTableCellView.class] ? [objc_getAssociatedObject(cell, &kHelpBottomKey) doubleValue] : 0;   // the 20-pt band, not the gap the row carries
    BOOL flipped = row.isFlipped;
    if (flipped) y = NSHeight(row.bounds) - y - kHelpRow;
    for (int i = 0; i < 20; i++) {
        const uint8_t *c = kSLHelpSel[i];
        [[NSColor colorWithSRGBRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1] setFill];
        NSRectFill(NSMakeRect(0, flipped ? y + i : y + kHelpRow - 1 - i, W, 1));
    }
    [[NSColor colorWithWhite:222 / 255.0 alpha:1] setFill];                              // SL's column line runs through the selection
    NSRectFill(NSMakeRect(kHelpColumn, y, 1, kHelpRow));
}
static void mb_help_row_bg(NSTableRowView *row) {                                        // the rows tile the whole table: each draws its stretch of the two columns
    NSRect b = row.bounds;
    [[NSColor colorWithWhite:0 alpha:0.02] setFill];                                     // SL's item column sits a shade darker than the category column
    NSRectFillUsingOperation(NSMakeRect(kHelpColumn + 1, 0, NSWidth(b) - kHelpColumn - 1, NSHeight(b)), NSCompositingOperationSourceOver);
    [[NSColor colorWithWhite:222 / 255.0 alpha:1] setFill];
    NSRectFill(NSMakeRect(kHelpColumn, 0, 1, NSHeight(b)));
}

static BOOL mb_help_install(void) {
    if (!dlopen("/System/Library/PrivateFrameworks/Shortcut.framework/Shortcut", RTLD_NOW)) { mb_log(@"help: Shortcut.framework did not load"); return NO; }
    Class bgC = NSClassFromString(@"SCTBackgroundView"), mgrC = NSClassFromString(@"SCTSearchManager"), cellC = NSClassFromString(@"SCTTableCellView"),
          rowC = NSClassFromString(@"SCTTableRowView"), tvC = NSClassFromString(@"SCTTableView"), mvC = NSClassFromString(@"SCTMenuView");
    static IMP bgLayout, hRow, vRow, cellLayout, cellStyle, tvAwake;
    const char *rectArg = "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16";
    BOOL ok = mb_hook(bgC, @selector(layout), "v16@0:8", ^(NSView *me) { ((void (*)(id, SEL))bgLayout)(me, @selector(layout)); mb_help_band_layout(me); }, &bgLayout);
    ok &= mb_hook(bgC, @selector(drawRect:), rectArg, ^(NSView *me, NSRect r) { mb_help_band_draw(me); }, NULL);
    ok &= mb_hook(mgrC, @selector(tableView:heightOfRow:), "d32@0:8@16q24", ^double(id me, NSTableView *tv, NSInteger row) { return mb_help_height(me, row); }, &hRow);
    ok &= mb_hook(mgrC, @selector(tableView:viewForTableColumn:row:), "@40@0:8@16@24q32", ^id(id me, NSTableView *tv, NSTableColumn *col, NSInteger row) {
        id v = ((id (*)(id, SEL, id, id, NSInteger))vRow)(me, @selector(tableView:viewForTableColumn:row:), tv, col, row);
        mb_help_cell(v, me, tv, row);
        return v;
    }, &vRow);
    ok &= mb_hook(cellC, @selector(layout), "v16@0:8", ^(NSTableCellView *me) {         // a net under the hand-out pass: the same frames from where the cell really sits
        ((void (*)(id, SEL))cellLayout)(me, @selector(layout));
        if ([me.superview isKindOfClass:NSTableRowView.class]) mb_help_place(me, NSMinX(me.frame), NSWidth(me.superview.bounds));
    }, &cellLayout);
    ok &= mb_hook(cellC, @selector(setBackgroundStyle:), "v24@0:8q16", ^(NSTableCellView *me, NSInteger st) {
        ((void (*)(id, SEL, NSInteger))cellStyle)(me, @selector(setBackgroundStyle:), st);
        mb_help_ink(me, st == NSBackgroundStyleEmphasized);
    }, &cellStyle);
    Class fcC = NSClassFromString(@"SCTSearchFieldCell");
    static IMP textRect;
    ok &= mb_hook(fcC, @selector(drawWithFrame:inView:), "v56@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16@48", ^(NSCell *me, NSRect f, NSView *v) { [me drawInteriorWithFrame:f inView:v]; }, NULL);
    ok &= mb_hook(fcC, @selector(drawingRectForBounds:), "{CGRect={CGPoint=dd}{CGSize=dd}}48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^NSRect(NSCell *me, NSRect b) {
        NSRect r = ((NSRect (*)(id, SEL, NSRect))textRect)(me, @selector(drawingRectForBounds:), b);
        CGFloat dx = (NSMinX(b) + 13) - NSMinX(r);                                       // SL: the text 13 in from the capsule's edge
        if (dx > 0) { r.origin.x += dx; r.size.width -= dx; }
        return r;
    }, &textRect);
    ok &= mb_hook(tvC, @selector(awakeFromNib), "v16@0:8", ^(NSTableView *me) {         // the nib's source-list style = AppKit's blurred pill and no drawSelectionInRect: (not from a delegate call: tile re-enters)
        ((void (*)(id, SEL))tvAwake)(me, @selector(awakeFromNib)); me.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular; }, &tvAwake);
    static IMP update;
    ok &= mb_hook(mgrC, @selector(updateSearchView), "v16@0:8", ^(id me) {               // before each reload: no table padding of its own (5 over and under the rows, cells 14 in); a style set in awakeFromNib is lost again
        NSTableView *tv = [me respondsToSelector:@selector(resultsTable)] ? ((id (*)(id, SEL))objc_msgSend)(me, @selector(resultsTable)) : nil;
        if ([tv isKindOfClass:NSTableView.class] && tv.style != NSTableViewStylePlain) { tv.style = NSTableViewStylePlain; tv.intercellSpacing = NSZeroSize; }
        ((void (*)(id, SEL))update)(me, @selector(updateSearchView));
    }, &update);
    ok &= mb_hook(rowC, @selector(drawSelectionInRect:), rectArg, ^(NSTableRowView *me, NSRect r) { mb_help_row_selection(me); }, NULL);
    ok &= mb_hook(rowC, @selector(drawBackgroundInRect:), rectArg, ^(NSTableRowView *me, NSRect r) { mb_help_row_bg(me); }, NULL);
    ok &= mb_hook(tvC, @selector(drawBackgroundInClipRect:), rectArg, ^(NSTableView *me, NSRect clip) {}, NULL);   // nothing: plain-style AppKit draws it from a view that lands over the band here
    Class flat[] = { mvC, tvC, rowC };                                                   // flat on SL's white, not Sequoia's vibrancy
    for (int i = 0; i < 3; i++) ok &= mb_hook(flat[i], @selector(allowsVibrancy), "B16@0:8", ^BOOL(id me) { return NO; }, NULL);
    return ok;
}

// Control Center owns the bar's right end. SL's: ⏏ then the clock ("Sat 12:00 PM") then the magnifier last. CC pins its own
// items by priority (clock INT_MAX-10, its icon INT_MAX-30; nothing from another process passes them), so the eject and the
// magnifier are items of CC's own here; the magnifier talks to Spotlight.app (ours) over distributed notifications.
static NSStatusItem *mb_cc_item(NSInteger priority, NSString *name) {
    NSStatusItem *it = ((id (*)(id, SEL, id, CGFloat, NSInteger, NSInteger))objc_msgSend)(NSStatusItem.class, NSSelectorFromString(@"_itemInStatusBar:withLength:withPriority:systemInsertOrder:"),
                                                                                          NSStatusBar.systemStatusBar, NSVariableStatusItemLength, priority, -1);
    if ([it isKindOfClass:NSStatusItem.class]) it.autosaveName = name;
    return [it isKindOfClass:NSStatusItem.class] ? it : nil;
}
@class TPSMenuExtras;
// SL's right end as ONE item of ours: Time Machine, eject, AirPort, battery, "Sat 1:57 PM" (Lucida Grande 14) and the magnifier,
// 14 px apart, 19 to the screen's edge (SL's bar: eject→text 11, text→glyph 12, the glyphs' own margins making the rest). CC pads
// every item window 8 a side, so separate items could never sit that close. Each part lights SL's blue tab while its menu (or
// Spotlight) is down. The data: CoreWLAN for the fan, IOPowerSources for the battery, both re-read every 10 s.
static const CGFloat kCkPad = 2, kCkGap = 14, kCkTM = 19, kCkEject = 11, kCkWifi = 22, kCkBatt = 22, kCkGlass = 17, kCkTail = 11;
typedef NS_ENUM(int, TPSExtra) { TPSExtraNone = -1, TPSExtraTM, TPSExtraEject, TPSExtraWifi, TPSExtraBattery, TPSExtraClock, TPSExtraGlass };
@interface TPSClockView : NSView
@property (weak) TPSMenuExtras *owner;
@property TPSExtra lit;
@property BOOL glassLit;
@property NSString *text;
@property int wifiLevel;                                                                 // -1 off, 0 not joined, 1…4 bars
@property BOOL battPresent, battCharging, battOnAC, battCharged;
@property double battPercent;
@property (readonly) CGFloat textWidth;
- (NSRect)glassRect;
@end
@interface TPSMenuExtras : NSObject <NSMenuDelegate>
@property NSStatusItem *bar;
@property NSMutableArray<NSStatusItem *> *hidden;
@property NSMenu *tmMenu, *ejectMenu, *wifiMenu, *batteryMenu, *clockMenu;
@property TPSClockView *face;
+ (NSImage *)timeMachineGlyph;
- (void)toggleSpotlight:(id)sender;
- (void)postAnchor;
@end
@implementation TPSClockView
- (NSDictionary *)attrs { return @{NSFontAttributeName: [NSFont fontWithName:@"LucidaGrande" size:14] ?: [NSFont menuBarFontOfSize:14], NSForegroundColorAttributeName: NSColor.blackColor}; }
- (CGFloat)textWidth { return ceil([self.text ?: @"" sizeWithAttributes:self.attrs].width); }
- (CGFloat)xTM { return kCkPad; }
- (CGFloat)xEject { return self.xTM + kCkTM + kCkGap; }
- (CGFloat)xWifi { return self.xEject + kCkEject + kCkGap; }
- (CGFloat)xBatt { return self.xWifi + kCkWifi + kCkGap; }
- (CGFloat)xText { return self.xBatt + kCkBatt + kCkGap; }
- (CGFloat)xGlass { return self.xText + self.textWidth + kCkGap; }
- (CGFloat)length { return self.xGlass + kCkGlass + kCkTail; }
- (NSRect)tabFor:(TPSExtra)e {                                                           // SL's tabs: 28 wide on a glyph, the text's 5 past its ends
    CGFloat H = NSHeight(self.bounds);
    switch (e) {
        case TPSExtraTM:      return NSMakeRect(self.xTM + kCkTM / 2 - 14, 0, 28, H);
        case TPSExtraEject:   return NSMakeRect(self.xEject + kCkEject / 2 - 14, 0, 28, H);
        case TPSExtraWifi:    return NSMakeRect(self.xWifi + kCkWifi / 2 - 14, 0, 28, H);
        case TPSExtraBattery: return NSMakeRect(self.xBatt + kCkBatt / 2 - 14, 0, 28, H);
        case TPSExtraClock:   return NSMakeRect(self.xText - 5, 0, self.textWidth + 10, H);
        case TPSExtraGlass:   return NSMakeRect(self.xGlass + kCkGlass / 2 - 14, 0, 28, H);
        default: return NSZeroRect;
    }
}
- (NSRect)glassRect { return [self tabFor:TPSExtraGlass]; }
- (TPSExtra)extraAt:(CGFloat)x {
    if (x < (self.xTM + kCkTM + self.xEject) / 2) return TPSExtraTM;
    if (x < (self.xEject + kCkEject + self.xWifi) / 2) return TPSExtraEject;
    if (x < (self.xWifi + kCkWifi + self.xBatt) / 2) return TPSExtraWifi;
    if (x < (self.xBatt + kCkBatt + self.xText) / 2) return TPSExtraBattery;
    if (x < (self.xText + self.textWidth + self.xGlass) / 2) return TPSExtraClock;
    return TPSExtraGlass;
}
- (void)tab:(NSRect)r {
    for (int i = 0; i < (int)NSHeight(r); i++) {
        const uint8_t *c = kSLMenuSel[MIN(17, (int)round(i * 17.0 / MAX(1, NSHeight(r) - 1)))];
        [[NSColor colorWithSRGBRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1] setFill];
        NSRectFill(NSMakeRect(NSMinX(r), NSMaxY(r) - 1 - i, NSWidth(r), 1));
    }
}
- (NSImage *)white:(NSImage *)g { NSImage *w = [g copy]; w.template = NO; [w lockFocus]; [NSColor.whiteColor set]; NSRectFillUsingOperation(NSMakeRect(0, 0, w.size.width, w.size.height), NSCompositingOperationSourceAtop); [w unlockFocus]; return w; }
- (void)glyph:(NSImage *)g at:(NSRect)r lit:(BOOL)lit { if (g) [(lit ? [self white:g] : g) drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1]; }
- (void)battery:(NSRect)r lit:(BOOL)lit {                                                // SL's: head + stretch + end, the level in black (red when low) 6 high inside
    if (self.battCharging || (self.battOnAC && self.battCharged)) { [self glyph:mb_art(self.battCharging ? @"menubar-battery-charging" : @"menubar-battery-charged") at:r lit:lit]; return; }
    CGFloat x = NSMinX(r), y = NSMinY(r);
    [self glyph:mb_art(@"menubar-battery-head") at:NSMakeRect(x, y, 5, 12) lit:lit];
    [self glyph:mb_art(@"menubar-battery-stretch") at:NSMakeRect(x + 5, y, 13, 12) lit:lit];
    [self glyph:mb_art(@"menubar-battery-end") at:NSMakeRect(x + 18, y, 4, 12) lit:lit];
    int w = (int)MAX(1, round(15 * MIN(1, MAX(0, self.battPercent / 100))));
    NSString *cap = self.battPercent <= 20 ? @"menubar-battery-capr-" : @"menubar-battery-capb-";
    [self glyph:mb_art([cap stringByAppendingString:@"l"]) at:NSMakeRect(x + 2, y + 3, 1, 6) lit:lit];
    if (w > 2) [self glyph:mb_art([cap stringByAppendingString:@"m"]) at:NSMakeRect(x + 3, y + 3, w - 2, 6) lit:lit];
    if (w > 1) [self glyph:mb_art([cap stringByAppendingString:@"r"]) at:NSMakeRect(x + 1 + w, y + 3, 1, 6) lit:lit];
}
- (void)drawRect:(NSRect)dirty {
    CGFloat H = NSHeight(self.bounds);
    if (self.lit != TPSExtraNone) [self tab:[self tabFor:self.lit]];
    if (self.glassLit) [self tab:[self tabFor:TPSExtraGlass]];
    [self glyph:[TPSMenuExtras timeMachineGlyph] at:NSMakeRect(self.xTM, round((H - kCkTM) / 2), kCkTM, kCkTM) lit:self.lit == TPSExtraTM];
    [self glyph:mb_art(@"menubar-eject") at:NSMakeRect(self.xEject, round((H - 12) / 2), kCkEject, 12) lit:self.lit == TPSExtraEject];
    NSString *fan = self.wifiLevel < 0 ? @"menubar-airport-off" : [NSString stringWithFormat:@"menubar-airport%d", MIN(4, self.wifiLevel)];
    [self glyph:mb_art(fan) at:NSMakeRect(self.xWifi, round((H - 16) / 2), kCkWifi, 16) lit:self.lit == TPSExtraWifi];
    if (self.battPresent) [self battery:NSMakeRect(self.xBatt, round((H - 12) / 2), kCkBatt, 12) lit:self.lit == TPSExtraBattery];
    NSMutableDictionary *a = [self.attrs mutableCopy]; if (self.lit == TPSExtraClock) a[NSForegroundColorAttributeName] = NSColor.whiteColor;
    NSSize sz = [self.text ?: @"" sizeWithAttributes:a];
    [self.text ?: @"" drawAtPoint:NSMakePoint(self.xText, round((H - sz.height) / 2)) withAttributes:a];
    [self glyph:mb_art(@"menubar-spotlight") at:NSMakeRect(self.xGlass - 2.5, round((H - 22) / 2), 22, 22) lit:self.glassLit];   // the 22-pt art holds a 17-px glyph
}
- (void)mouseDown:(NSEvent *)e {
    TPSExtra x = [self extraAt:[self convertPoint:e.locationInWindow fromView:nil].x];
    if (x == TPSExtraGlass) { [self.owner toggleSpotlight:self]; return; }
    NSMenu *m = x == TPSExtraTM ? self.owner.tmMenu : x == TPSExtraEject ? self.owner.ejectMenu : x == TPSExtraWifi ? self.owner.wifiMenu : x == TPSExtraBattery ? self.owner.batteryMenu : self.owner.clockMenu;
    self.lit = x; self.needsDisplay = YES; [self displayIfNeeded];
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX([self tabFor:x]), -(kSLMenuPad + 1)) inView:self];   // its window's top on the bar's bottom, as SL
    self.lit = TPSExtraNone; self.needsDisplay = YES;
}
- (void)setText:(NSString *)t { if ([t isEqualToString:_text]) return; _text = [t copy]; [self.owner.bar setLength:self.length]; self.needsDisplay = YES; [self.owner postAnchor]; }
- (void)setGlassLit:(BOOL)on { _glassLit = on; self.needsDisplay = YES; }
@end
@implementation TPSMenuExtras
- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    if ([menu.title isEqualToString:@"Clock"]) [self clockMenuNeedsUpdate:menu];
    else if ([menu.title isEqualToString:@"TimeMachine"]) [self tmMenuNeedsUpdate:menu];
    else if ([menu.title isEqualToString:@"AirPort"]) [self wifiMenuNeedsUpdate:menu];
    else if ([menu.title isEqualToString:@"Battery"]) [self batteryMenuNeedsUpdate:menu];
    else [self ejectMenuNeedsUpdate:menu];
}
- (void)ejectMenuNeedsUpdate:(NSMenu *)menu {                                            // ⏏: every removable or ejectable volume
    NSArray *keys = @[NSURLVolumeIsEjectableKey, NSURLVolumeIsRemovableKey, NSURLVolumeLocalizedNameKey];
    for (NSURL *u in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:keys options:NSVolumeEnumerationSkipHiddenVolumes]) {
        NSDictionary *v = [u resourceValuesForKeys:keys error:NULL];
        if (![v[NSURLVolumeIsEjectableKey] boolValue] && ![v[NSURLVolumeIsRemovableKey] boolValue]) continue;
        NSMenuItem *mi = [menu addItemWithTitle:[NSString stringWithFormat:@"Eject “%@”", v[NSURLVolumeLocalizedNameKey] ?: u.lastPathComponent] action:@selector(ejectVolume:) keyEquivalent:@""];
        mi.target = self; mi.representedObject = u;
    }
    if (!menu.numberOfItems) [menu addItemWithTitle:@"No Drives" action:NULL keyEquivalent:@""].enabled = NO;
}
- (void)ejectVolume:(NSMenuItem *)mi { NSError *e; if (![NSWorkspace.sharedWorkspace unmountAndEjectDeviceAtURL:mi.representedObject error:&e]) mb_log([NSString stringWithFormat:@"eject %@: %@", mi.representedObject, e]); }
- (NSDictionary *)anchor {                                                               // the magnifier's tab in screen space: Spotlight's menu hangs from its right edge
    NSRect r = [self.face.window convertRectToScreen:[self.face convertRect:self.face.glassRect toView:nil]];
    return @{@"x": @(NSMinX(r)), @"y": @(NSMinY(r)), @"w": @(NSWidth(r)), @"h": @(NSHeight(r))};
}
- (void)postAnchor { if (self.face.window) [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"com.tenpointsix.spotlight.anchor" object:nil userInfo:self.anchor deliverImmediately:YES]; }
- (void)toggleSpotlight:(id)sender { [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"com.tenpointsix.spotlight.toggle" object:nil userInfo:self.anchor deliverImmediately:YES]; }
- (void)spotlightState:(NSNotification *)n { self.face.glassLit = [n.userInfo[@"shown"] boolValue]; }
- (void)tick {                                                                           // SL's "Sat 1:57 PM", re-read on the minute
    static NSDateFormatter *f; if (!f) { f = [NSDateFormatter new]; f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]; f.dateFormat = @"EEE h:mm a"; }
    self.face.text = [f stringFromDate:NSDate.date];
    NSTimeInterval now = NSDate.date.timeIntervalSinceReferenceDate, next = floor(now / 60) * 60 + 60.2;
    [self performSelector:@selector(tick) withObject:nil afterDelay:next - now];
}
- (NSDictionary *)power {                                                                // the internal battery's description, if any
    CFTypeRef info = IOPSCopyPowerSourcesInfo(); NSArray *list = CFBridgingRelease(IOPSCopyPowerSourcesList(info)); NSDictionary *found = nil;
    for (id ps in list) { NSDictionary *d = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(info, (__bridge CFTypeRef)ps); if ([d[@kIOPSTypeKey] isEqual:@kIOPSInternalBatteryType]) { found = [d copy]; break; } }
    if (info) CFRelease(info);
    return found;
}
- (void)poll {                                                                           // the fan and the battery, every 10 s
    CWInterface *i = CWWiFiClient.sharedWiFiClient.interface;
    int level = -1;
    if (i.powerOn) { NSInteger rssi = i.rssiValue; level = !i.wlanChannel ? 0 : rssi == 0 ? 4 : rssi >= -55 ? 4 : rssi >= -65 ? 3 : rssi >= -75 ? 2 : 1; }
    NSDictionary *b = self.power;
    double pct = b ? [b[@kIOPSCurrentCapacityKey] doubleValue] * 100 / MAX(1, [b[@kIOPSMaxCapacityKey] doubleValue]) : 0;
    BOOL changed = level != self.face.wifiLevel || (b != nil) != self.face.battPresent || fabs(pct - self.face.battPercent) >= 1 ||
                   [b[@kIOPSIsChargingKey] boolValue] != self.face.battCharging || [b[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue] != self.face.battOnAC || [b[@kIOPSIsChargedKey] boolValue] != self.face.battCharged;
    self.face.wifiLevel = level; self.face.battPresent = b != nil; self.face.battPercent = pct; self.face.battCharging = [b[@kIOPSIsChargingKey] boolValue];
    self.face.battOnAC = [b[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue]; self.face.battCharged = [b[@kIOPSIsChargedKey] boolValue];
    if (changed) self.face.needsDisplay = YES;
    [self performSelector:@selector(poll) withObject:nil afterDelay:10];
}
- (void)wifiMenuNeedsUpdate:(NSMenu *)menu {                                             // SL's AirPort menu, as far as Sequoia lets a process see
    CWInterface *i = CWWiFiClient.sharedWiFiClient.interface; BOOL on = i.powerOn;
    [menu addItemWithTitle:on ? @"AirPort: On" : @"AirPort: Off" action:NULL keyEquivalent:@""].enabled = NO;
    [menu addItemWithTitle:on ? @"Turn AirPort Off" : @"Turn AirPort On" action:@selector(toggleWifi:) keyEquivalent:@""].target = self;
    [menu addItem:NSMenuItem.separatorItem];
    if (on) {
        NSMutableDictionary<NSString *, CWNetwork *> *nets = [NSMutableDictionary dictionary];
        for (CWNetwork *n in i.cachedScanResults) if (n.ssid.length && (!nets[n.ssid] || n.rssiValue > nets[n.ssid].rssiValue)) nets[n.ssid] = n;
        for (NSString *name in [nets.allKeys sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
            NSMenuItem *mi = [menu addItemWithTitle:name action:@selector(joinNetwork:) keyEquivalent:@""]; mi.target = self; mi.representedObject = nets[name];
            mi.state = [name isEqualToString:i.ssid]; mi.image = mb_art([NSString stringWithFormat:@"menubar-airport%d", MIN(4, MAX(1, (int)((nets[name].rssiValue + 95) / 10)))]);
        }
        if (!nets.count) [menu addItemWithTitle:i.ssid ? i.ssid : @"No network selected" action:NULL keyEquivalent:@""].enabled = NO;
        [menu addItem:NSMenuItem.separatorItem];
    }
    [menu addItemWithTitle:@"Join Other Network…" action:@selector(openNetwork:) keyEquivalent:@""].target = self;
    [menu addItemWithTitle:@"Open Network Preferences…" action:@selector(openNetwork:) keyEquivalent:@""].target = self;
}
- (void)toggleWifi:(id)sender { CWInterface *i = CWWiFiClient.sharedWiFiClient.interface; NSError *e; if (![i setPower:!i.powerOn error:&e]) mb_log([NSString stringWithFormat:@"airport power: %@", e]); [self poll]; }
- (void)joinNetwork:(NSMenuItem *)mi { NSError *e; if (![CWWiFiClient.sharedWiFiClient.interface associateToNetwork:mi.representedObject password:nil error:&e]) [self openNetwork:nil]; }
- (void)openNetwork:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.wifi-settings-extension"]]; }
- (void)batteryMenuNeedsUpdate:(NSMenu *)menu {                                          // SL's: what's left or until full, the source, the preferences
    NSDictionary *b = self.power; NSString *line = nil;
    NSInteger toEmpty = [b[@kIOPSTimeToEmptyKey] integerValue], toFull = [b[@kIOPSTimeToFullChargeKey] integerValue];
    if (!b) line = @"No Battery Available";
    else if ([b[@kIOPSIsChargedKey] boolValue]) line = @"Battery Is Charged";
    else if ([b[@kIOPSIsChargingKey] boolValue]) line = toFull > 0 ? [NSString stringWithFormat:@"(%ld:%02ld) Until Full", (long)toFull / 60, (long)toFull % 60] : @"Calculating Time Until Full…";
    else line = toEmpty > 0 ? [NSString stringWithFormat:@"(%ld:%02ld) Remaining", (long)toEmpty / 60, (long)toEmpty % 60] : [NSString stringWithFormat:@"%.0f%% Remaining", self.face.battPercent];
    [menu addItemWithTitle:line action:NULL keyEquivalent:@""].enabled = NO;
    [menu addItemWithTitle:[@"Power Source: " stringByAppendingString:[b[@kIOPSPowerSourceStateKey] isEqual:@kIOPSACPowerValue] ? @"Power Adapter" : @"Battery"] action:NULL keyEquivalent:@""].enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Open Energy Saver Preferences…" action:@selector(openEnergy:) keyEquivalent:@""].target = self;
}
- (void)openEnergy:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Battery-Settings.extension"]]; }
+ (NSImage *)timeMachineGlyph {                                                          // SL's: its rotating-arrow ring with the hands at 12 and 3 drawn over it
    static NSImage *g; if (g) return g;
    NSImage *ring = mb_art(@"menubar-timemachine-ring");
    g = [NSImage imageWithSize:NSMakeSize(19, 19) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [ring drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
        NSBezierPath *h = [NSBezierPath bezierPath]; h.lineWidth = 1.5; h.lineCapStyle = NSLineCapStyleRound;
        [h moveToPoint:NSMakePoint(9.5, 9.5)]; [h lineToPoint:NSMakePoint(9.5, 14)];
        [h moveToPoint:NSMakePoint(9.5, 9.5)]; [h lineToPoint:NSMakePoint(13, 9.5)];
        [NSColor.blackColor set]; [h stroke];
        return YES;
    }];
    g.template = YES;
    return g;
}
- (NSString *)tm:(NSArray<NSString *> *)args {                                           // tmutil, its output or nil
    NSTask *t = [NSTask new]; t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/tmutil"]; t.arguments = args;
    NSPipe *o = [NSPipe pipe]; t.standardOutput = o; t.standardError = o;
    NSError *e; if (![t launchAndReturnError:&e]) { mb_log([NSString stringWithFormat:@"tmutil %@: %@", args, e]); return nil; }
    NSData *d = [o.fileHandleForReading readDataToEndOfFile]; [t waitUntilExit];
    return t.terminationStatus == 0 ? [[[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : nil;
}
- (void)tmMenuNeedsUpdate:(NSMenu *)menu {                                               // SL's: the latest backup, Back Up Now, Enter Time Machine, the preferences
    NSString *latest = [[self tm:@[@"latestbackup"]] lastPathComponent], *status = @"Latest Backup: None";
    NSDateFormatter *in = [NSDateFormatter new]; in.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]; in.dateFormat = @"yyyy-MM-dd-HHmmss";
    NSDate *when = latest ? [in dateFromString:[latest stringByReplacingOccurrencesOfString:@".backup" withString:@""]] : nil;
    if (when) { NSDateFormatter *out = [NSDateFormatter new]; out.dateStyle = NSDateFormatterMediumStyle; out.timeStyle = NSDateFormatterShortStyle; out.doesRelativeDateFormatting = YES; status = [@"Latest Backup: " stringByAppendingString:[out stringFromDate:when]]; }
    [menu addItemWithTitle:status action:NULL keyEquivalent:@""].enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Back Up Now" action:@selector(backUpNow:) keyEquivalent:@""].target = self;
    [menu addItemWithTitle:@"Enter Time Machine" action:@selector(enterTimeMachine:) keyEquivalent:@""].target = self;
    [menu addItemWithTitle:@"Open Time Machine Preferences…" action:@selector(openTimeMachine:) keyEquivalent:@""].target = self;
}
- (void)backUpNow:(id)sender { [self tm:@[@"startbackup"]]; }
- (void)enterTimeMachine:(id)sender { [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:@"/System/Applications/Time Machine.app"] configuration:NSWorkspaceOpenConfiguration.configuration completionHandler:nil]; }
- (void)openTimeMachine:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"]]; }
- (void)clockMenuNeedsUpdate:(NSMenu *)menu {                                            // SL's clock menu: the date, analog/digital, the preferences
    NSDateFormatter *f = [NSDateFormatter new]; f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]; f.dateFormat = @"EEEE, MMMM d, yyyy";
    [menu addItemWithTitle:[f stringFromDate:NSDate.date] action:NULL keyEquivalent:@""].enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    BOOL analog = [[NSUserDefaults.standardUserDefaults persistentDomainForName:@"com.apple.menuextra.clock"][@"IsAnalog"] boolValue];
    NSMenuItem *a = [menu addItemWithTitle:@"View as Analog" action:@selector(viewAsAnalog:) keyEquivalent:@""]; a.target = self; a.state = analog;
    NSMenuItem *d = [menu addItemWithTitle:@"View as Digital" action:@selector(viewAsDigital:) keyEquivalent:@""]; d.target = self; d.state = !analog;
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Date & Time Preferences…" action:@selector(openDateTime:) keyEquivalent:@""].target = self;
}
- (void)setAnalog:(BOOL)on { CFPreferencesSetAppValue(CFSTR("IsAnalog"), on ? kCFBooleanTrue : kCFBooleanFalse, CFSTR("com.apple.menuextra.clock")); CFPreferencesAppSynchronize(CFSTR("com.apple.menuextra.clock")); }
- (void)viewAsAnalog:(id)sender { [self setAnalog:YES]; }
- (void)viewAsDigital:(id)sender { [self setAnalog:NO]; }
- (void)openDateTime:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Date-Time-Settings.extension"]]; }
@end
static char kCcHidden;                                                                   // CC's own clock, kept out of the bar
static BOOL mb_cc_install(void) {
    static IMP tmplOrig, fmtOrig;
    void (^slAmPm)(NSDateFormatter *f) = ^(NSDateFormatter *f) {                        // SL's clock: "Sat 12:00 PM" (the locale's template, its day period upper-cased, a plain space)
        if ([f.dateFormat rangeOfString:@"a"].location == NSNotFound) return;
        if (![f.AMSymbol isEqualToString:@"AM"]) f.AMSymbol = @"AM";
        if (![f.PMSymbol isEqualToString:@"PM"]) f.PMSymbol = @"PM";
        NSString *spaced = [f.dateFormat stringByReplacingOccurrencesOfString:@" " withString:@" "];
        if (![spaced isEqualToString:f.dateFormat]) ((void (*)(id, SEL, id))fmtOrig)(f, @selector(setDateFormat:), spaced);
    };
    BOOL t = mb_hook(NSDateFormatter.class, @selector(setLocalizedDateFormatFromTemplate:), "v24@0:8@16", ^(NSDateFormatter *me, NSString *tpl) {
        ((void (*)(id, SEL, id))tmplOrig)(me, @selector(setLocalizedDateFormatFromTemplate:), tpl); slAmPm(me); }, &tmplOrig);
    BOOL d = mb_hook(NSDateFormatter.class, @selector(setDateFormat:), "v24@0:8@16", ^(NSDateFormatter *me, NSString *fmt) {
        ((void (*)(id, SEL, id))fmtOrig)(me, @selector(setDateFormat:), fmt); slAmPm(me); }, &fmtOrig);
    static IMP visOrig, lenOrig;                                                         // CC re-shows its clock whenever its settings change: hold it hidden
    BOOL hv = mb_hook(NSStatusItem.class, @selector(setVisible:), "v20@0:8B16", ^(NSStatusItem *me, BOOL on) {
        ((void (*)(id, SEL, BOOL))visOrig)(me, @selector(setVisible:), objc_getAssociatedObject(me, &kCcHidden) ? NO : on); }, &visOrig);
    BOOL hl = mb_hook(NSStatusItem.class, @selector(setLength:), "v24@0:8d16", ^(NSStatusItem *me, CGFloat len) {
        ((void (*)(id, SEL, CGFloat))lenOrig)(me, @selector(setLength:), objc_getAssociatedObject(me, &kCcHidden) ? 0 : len); }, &lenOrig);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{   // after CC has made its own
        static TPSMenuExtras *x; x = [TPSMenuExtras new];
        SEL items = NSSelectorFromString(@"_statusItems"); x.hidden = [NSMutableArray array];
        for (NSStatusItem *it in [NSStatusBar.systemStatusBar respondsToSelector:items] ? ((id (*)(id, SEL))objc_msgSend)(NSStatusBar.systemStatusBar, items) : @[])
            if ([it.className hasSuffix:@"ClockStatusItem"] || [it.autosaveName isEqualToString:@"WiFi"] || [it.autosaveName isEqualToString:@"Battery"]) {
                [x.hidden addObject:it]; objc_setAssociatedObject(it, &kCcHidden, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); it.length = 0; it.visible = NO; }
        x.bar = mb_cc_item(INT_MAX - 5, @"tps-extras");                                    // SL's right end, one item
        x.face = [[TPSClockView alloc] initWithFrame:NSMakeRect(0, 0, 260, 24)]; x.face.owner = x; x.face.lit = TPSExtraNone;
        x.bar.view = x.face;
        x.clockMenu = [[NSMenu alloc] initWithTitle:@"Clock"]; x.clockMenu.delegate = x;
        x.tmMenu = [[NSMenu alloc] initWithTitle:@"TimeMachine"]; x.tmMenu.delegate = x;
        x.ejectMenu = [[NSMenu alloc] initWithTitle:@"Eject"]; x.ejectMenu.delegate = x;
        x.wifiMenu = [[NSMenu alloc] initWithTitle:@"AirPort"]; x.wifiMenu.delegate = x;
        x.batteryMenu = [[NSMenu alloc] initWithTitle:@"Battery"]; x.batteryMenu.delegate = x;
        [x poll]; [x tick];
        [NSDistributedNotificationCenter.defaultCenter addObserver:x selector:@selector(spotlightState:) name:@"com.tenpointsix.spotlight.state" object:nil];
        [NSNotificationCenter.defaultCenter addObserver:x selector:@selector(postAnchor) name:NSApplicationDidChangeScreenParametersNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:x selector:@selector(tick) name:NSSystemClockDidChangeNotification object:nil];
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:x selector:@selector(tick) name:NSWorkspaceDidWakeNotification object:nil];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [x postAnchor];
            mb_log([NSString stringWithFormat:@"cc placed ours %@ (cc items hidden %lu) wifi %d battery %.0f%%", NSStringFromRect(x.face.window.frame), (unsigned long)x.hidden.count, x.face.wifiLevel, x.face.battPercent]); });
    });
    return t && d && hv && hl;
}

// SL has no dark look. AppKit's system appearance (NSApp's when nil, the menu bar's that main-menu menus take, +[NSMenu _menuBarIsDark])
// all comes from _isDarkModeEnabled, answered NO; NSApp set dark gets Aqua, status items Aqua whatever the bar's metrics say. The setting
// is never written; views and windows pinned on purpose (TPS's DarkAqua bits, lit titles, HUDs) keep theirs.
static NSAppearance *mb_light(NSAppearance *a) {                         // HC needs no case: AppKit applies Increase Contrast to Aqua itself
    return [[a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua] ? [NSAppearance appearanceNamed:NSAppearanceNameAqua] : a;
}
void light_install(void) {                                               // TenPointSix.m's loader, before NSApp exists
    NSString *bid = NSBundle.mainBundle.bundleIdentifier;
    BOOL service = [@[@"com.apple.dock.helper", @"com.apple.dock.extra", @"com.apple.quicklook.QuickLookUIService", @"com.apple.appkit.xpc.openAndSavePanelService"] containsObject:bid];
    if ((!service && ![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) || [bid isEqualToString:@"com.apple.dock"] || tps_skip("light")) return;   // the Dock: no AppKit app
    static IMP appOrig, itemOrig;
    BOOL sys = mb_hook(object_getClass(NSClassFromString(@"NSMenuBarPresentationInstance")), NSSelectorFromString(@"_isDarkModeEnabled"), "B16@0:8", ^BOOL(id me) { return NO; }, NULL);
    BOOL app = mb_hook(NSApplication.class, @selector(setAppearance:), "v24@0:8@16", ^(id me, NSAppearance *a) {
        ((void (*)(id, SEL, id))appOrig)(me, @selector(setAppearance:), mb_light(a)); }, &appOrig);
    BOOL items = mb_hook(NSStatusItem.class, @selector(setAppearance:), "v24@0:8@16", ^(id me, NSAppearance *a) {   // -_updateItemForMetrics: hands it DarkAqua
        ((void (*)(id, SEL, id))itemOrig)(me, @selector(setAppearance:), mb_light(a)); }, &itemOrig);
    dispatch_async(dispatch_get_main_queue(), ^{ mb_log([NSString stringWithFormat:@"light: system %d app %d status items %d", sys, app, items]); });   // no NSLog in a constructor
}

// SL's caret: AppKit's legacy one (a 1-pt NSRectFill the line's height, hard on/off), not NSTextInsertionIndicator (2-pt rounded
// accent bar, fades, input-source/caps-lock badges), which every TextKit 2 view and every view not overriding
// -drawInsertionPointInRect:color:turnedOn: takes. SL's default colour is black: text colour (black in Aqua, light on a dark view).
// An app's own insertionPointColor stays.
@interface TPS_NSTextView_caret : NSTextView @end
@implementation TPS_NSTextView_caret
- (BOOL)_useTextInsertionIndicator { return NO; }
- (void)_restartBlinkTimer {                                              // TextKit 2 builds the timer at 0.5 s, TextKit 1 at SL's 0.56: build it as TextKit 1
    static ptrdiff_t off = -1;
    if (off < 0) { Ivar iv = class_getInstanceVariable(NSTextView.class, "_useTextLayoutManager"); off = iv ? ivar_getOffset(iv) : 0; }
    if (!off) { ZKOrig(void); return; }
    BOOL *tk2 = (BOOL *)((uint8_t *)(__bridge void *)self + off), was = *tk2;
    *tk2 = NO;
    ZKOrig(void);
    *tk2 = was;
}
- (void)_updateCaretView {                                                // TextKit 2's caret is a view AppKit parents once: a field editor back in a field (any refocus) left it detached
    ZKOrig(void);
    static Ivar sdIvar, cvIvar;
    if (!sdIvar) { sdIvar = class_getInstanceVariable(NSTextView.class, "_sharedData"); cvIvar = class_getInstanceVariable(objc_getClass("NSTextViewSharedData"), "_blinkingCaretView"); }
    id sd = sdIvar ? object_getIvar(self, sdIvar) : nil;
    NSView *cv = sd && cvIvar ? object_getIvar(sd, cvIvar) : nil;
    NSView *home = self.superview;                                        // where -_reparentInsertionIndicator puts it: beside the enclosing clip view
    while (home && ![home isKindOfClass:NSClipView.class]) home = home.superview;
    home = home.superview ?: self;
    SEL rp = NSSelectorFromString(@"_reparentInsertionIndicator");
    if ([cv isKindOfClass:NSView.class] && ![cv isDescendantOf:home] && [sd respondsToSelector:rp]) ((void (*)(id, SEL))objc_msgSend)(sd, rp);
}
@end
@interface TPS_NSColor_caret : NSColor @end
@implementation TPS_NSColor_caret
+ (NSColor *)textInsertionPointColor { return NSColor.textColor; }
@end
void caret_install(void) {                                                // TenPointSix.m's loader picks the processes
    BOOL tv = ZKSwizzle(TPS_NSTextView_caret, NSTextView), c = ZKSwizzle(TPS_NSColor_caret, NSColor);
    FILE *log = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (log) { fprintf(log, "%ld install: caret NSTextView %s NSColor %s\n", (long)time(NULL), tv ? "OK" : "FAILED", c ? "OK" : "FAILED"); fclose(log); }
}

void spotlight_install(void);
__attribute__((constructor)) static void tpsmenubar_load(void) {
    if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 15) return;
    Dl_info self_info = {0}; dladdr((void *)tpsmenubar_load, &self_info);
    BOOL deployed = self_info.dli_fname && strstr(self_info.dli_fname, "/ammonia/");
    if (deployed && access(tps_file("tenpointsix.off"), F_OK) == 0) return;
    if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.appkit.xpc.openAndSavePanelService"]) {
        if (!tps_skip("menus")) dispatch_async(dispatch_get_main_queue(), ^{ mb_log([NSString stringWithFormat:@"install: panel menus %d pill %d", mb_menus_install(), mb_pill_install()]); });
        return;
    }
    if (![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) return;   // every app; no daemons
    if (tps_skip("menubar")) return;
    if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.Spotlight"]) spotlight_install();   // SL's Spotlight menu (below), before Spotlight makes its item
    BOOL font = !tps_skip("ctfont") && DobbyHook(DobbySymbolResolver(NULL, "CTFontCreateWithFontDescriptor"), (void *)mb_ct, (void **)&ctOrig) == 0;   // before anything is laid out
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.controlcenter"]) mb_log([NSString stringWithFormat:@"cc install %d", mb_cc_install()]);
        mb_off = tps_skip("bar");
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
            for (NSView *o in mb_overlays.allObjects) if (o == me.superview || objc_getAssociatedObject(o, "titles") == me.superview) return;   // the top layers draw the titles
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
        // a menu opening or closing: Sequoia's pill (the selection rect's effect view) out, the item redrawn with SL's tab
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
                SEL ua = NSSelectorFromString(@"_updateAttributesFromItemIncludingFont:includingColor:");   // its title white on the tab
                if ([item respondsToSelector:ua]) ((void (*)(id, SEL, BOOL, BOOL))objc_msgSend)(item, ua, NO, YES);
                item.needsDisplay = YES;
                SEL ia = NSSelectorFromString(@"_isAppleMenu");
                static int logged; if (logged++ < 16) mb_log([NSString stringWithFormat:@"highlight %d %s %@ apple %d", on, object_getClassName(item), NSStringFromRect(item.frame),
                                                                [item respondsToSelector:ia] && ((BOOL (*)(id, SEL))objc_msgSend)(item, ia)]);
                for (NSView *o in mb_overlays.allObjects) {           // the bar's four backing views each hold the items: light the twin the top layer draws from
                    NSView *t = objc_getAssociatedObject(o, "titles");
                    if (t != item.superview) for (NSView *i in t.subviews)
                        if ([NSStringFromClass(i.class) containsString:@"ItemView"]) objc_setAssociatedObject(i, &kLitKey, @(on && NSEqualRects(i.frame, item.frame)), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    mb_overlay(o, t);
                }
            }
        }, &hiOrig);
        BOOL pillHook = mb_pill_install();
        // SL's Apple (SArtFile), at SL's size
        static IMP imageOrig;
        BOOL apple = mb_hook(NSMenuItem.class, @selector(image), "@16@0:8", ^id(NSMenuItem *me) {
            id img = ((id (*)(id, SEL))imageOrig)(me, @selector(image));
            SEL is = NSSelectorFromString(@"_isAppleMenuItem");
            if (![me respondsToSelector:is] || !((BOOL (*)(id, SEL))objc_msgSend)(me, is)) return img;
            // a blank at SL's 22 pt: the bar shows an item's image in its own view, ABOVE our top layer, so a real Apple here
            // stays black on the open tab; the top layer (or the item's drawRect before it exists) draws SL's black / white one
            static NSImage *blank;
            if (!blank) { blank = [NSImage imageWithSize:NSMakeSize(22, 22) flipped:NO drawingHandler:^BOOL(NSRect r) { return YES; }]; blank.template = NO; }
            return blank;
        }, &imageOrig);
        // a strip's status items on SL's bar (what -_updateItemForMetrics: sets from the server's bar_height); the selection AppKit hands the
        // server (the item's height + 1 a side) kept off the bezel; a title, which AppKit pins to the window, on the menu titles' line
        static IMP barHeightOrig, selectedOrig, titleRectOrig;
        BOOL items = mb_hook(NSClassFromString(@"NSStatusBarWindow"), NSSelectorFromString(@"setMenuBarHeight:"), "v24@0:8d16", ^(NSWindow *me, CGFloat h) {
            ((void (*)(id, SEL, CGFloat))barHeightOrig)(me, NSSelectorFromString(@"setMenuBarHeight:"), h);
            mb_item_band(me);
        }, &barHeightOrig);
        BOOL selected = mb_hook(NSStatusItem.class, NSSelectorFromString(@"_setSelectedContentFrame:"), "v48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^(NSStatusItem *me, NSRect r) {
            CGFloat top = mb_window_headroom(((id (*)(id, SEL))objc_msgSend)(me, NSSelectorFromString(@"_window")));
            if (top > 0 && !NSIsEmptyRect(r)) r = NSIntersectionRect(r, NSMakeRect(NSMinX(r), top, NSWidth(r), kSLBar));   // top-left origin
            ((void (*)(id, SEL, NSRect))selectedOrig)(me, NSSelectorFromString(@"_setSelectedContentFrame:"), r);
        }, &selectedOrig);
        BOOL itemTitles = mb_hook(NSClassFromString(@"NSStatusBarButtonCell"), @selector(titleRectForBounds:), "{CGRect={CGPoint=dd}{CGSize=dd}}48@0:8{CGRect={CGPoint=dd}{CGSize=dd}}16", ^NSRect(NSCell *me, NSRect b) {
            NSRect r = ((NSRect (*)(id, SEL, NSRect))titleRectOrig)(me, @selector(titleRectForBounds:), b);
            NSView *v = me.controlView; CGFloat H = NSHeight(v.window.frame), top = mb_headroom(H);
            if (top <= 0) return r;
            NSRect w = [v convertRect:r toView:nil];
            w.origin.y -= top - ceil((H - 24) / 2);                      // AppKit's baseline, ceil((H - 24) / 2) + 16 under the window's top → SL's, 16 under its bar's
            return [v convertRect:w fromView:nil];
        }, &titleRectOrig);
        void (^band)(void) = ^{                                          // items made before the hook, and a mode switch whose safe area lands after the bar height
            SEL si = NSSelectorFromString(@"_statusItems");
            if (items && [NSStatusBar.systemStatusBar respondsToSelector:si]) for (NSStatusItem *it in ((id (*)(id, SEL))objc_msgSend)(NSStatusBar.systemStatusBar, si))
                mb_item_band(((id (*)(id, SEL))objc_msgSend)(it, NSSelectorFromString(@"_window")));
        };
        band();
        mb_off = NO;
        BOOL menus = !tps_skip("menus") && mb_menus_install(), help = !tps_skip("help") && mb_help_install();
        mb_log([NSString stringWithFormat:@"install: bar %d opaque %d titles %d ctfont %d font %d/%d/%d apple %d/%d untitled %d highlight %d pill %d menus %d help %d notch items %d/%d/%d", root, opaque, titles, font, drawFont, measureFont, sized, apple, appleDraw, untitled, hi, pillHook, menus, help, items, selected, itemTitles]);
        SEL is = NSSelectorFromString(@"_menuBarImpl"), es = NSSelectorFromString(@"forEachRepresentationViewDo:");
        id impl = [NSApp.mainMenu respondsToSelector:is] ? ((id (*)(id, SEL))objc_msgSend)(NSApp.mainMenu, is) : nil;
        void (^repaint)(NSString *) = ^(NSString *why) {
            if (!root) return;                                                                  // "bar" skipped or unhooked: nothing of ours to paint
            __block int reps = 0;
            id im = [NSApp.mainMenu respondsToSelector:is] ? ((id (*)(id, SEL))objc_msgSend)(NSApp.mainMenu, is) : nil;   // the impl can be replaced
            if ([im respondsToSelector:es]) ((void (*)(id, SEL, void (^)(id)))objc_msgSend)(im, es, ^(id r) { reps++; if (apple) mb_apple_image(r); mb_paint(r); });
            static int logged; if (logged++ < 12) mb_log([NSString stringWithFormat:@"repaint (%@): %d bar(s)", why, reps]);
        };
        repaint(@"load");                                             // a relaunched app's bar: painted before the first click
        for (int k = 0; k < 8; k++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((k + 1) * 0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ repaint([NSString stringWithFormat:@"%.1fs", (k + 1) * 0.5]); });
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *n) { repaint(@"active"); }];
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidChangeScreenParametersNotification object:nil queue:nil usingBlock:^(NSNotification *n) { band(); repaint(@"screens"); }];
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

#pragma mark - spotlight (Spotlight.app only)

// SL's Spotlight menu, shown by Spotlight.app (com.apple.Spotlight) in place of its panel. SL (VM, 1x): a 339-wide drop-down
// hung from the magnifier's right edge, straight under the menu bar: the same 31-row blue band as Help's with "Spotlight"
// (Lucida Bold 12, white, shadow) right-aligned to 119 and the capsule field from 130 to 6 short of the edge; results on
// 28-pt rows (a 19-pt SL selection centred in each), the group's name (Lucida 11) right-aligned to 119 on its first row,
// a 16-pt icon at 130, the name (Lucida 13) at 150, a divider at 123 with the item column a shade darker: Show All, Top Hit, Definition, the groups, Spotlight Preferences…
// The results are the Metadata store's (MDQuery, the words as "w*" across every attribute), the definition the dictionary's.
static const CGFloat kSpW = 339, kSpBand = 31, kSpLabelRight = 119, kSpFieldX = 130, kSpFieldGap = 6, kSpRow = 28, kSpHilite = 19,
                     kSpIconX = 130, kSpTextX = 150, kSpBottom = 4, kSpCorner = 5, kSpPerGroup = 5, kSpColumn = 123;
static const CGFloat kSpTextIn = 13;
static NSRect sp_capsule(void) { return NSMakeRect(kSpFieldX, 5, kSpW - kSpFieldX - kSpFieldGap, 22); }
static const CFIndex kSpMost = 200;
static NSRect sp_cc_anchor;                                                               // where Control Center's magnifier is, as it tells us
static NSRunningApplication *sp_prevApp;
static NSRect sp_anchor(void);                                                      // of the store's best, per pass
static const uint8_t kSpBandRows[31][3] = {{100,131,248},{100,131,248},{99,130,248},{98,129,248},{96,128,248},{94,127,248},{92,125,248},{90,124,248},{88,122,247},{86,121,247},
    {84,119,247},{81,117,247},{79,115,247},{76,113,247},{73,111,247},{71,109,247},{68,108,246},{65,106,246},{63,104,246},{59,102,246},{57,100,246},{54,98,246},
    {52,96,246},{49,94,246},{46,92,245},{44,91,245},{41,89,245},{40,88,245},{37,87,245},{36,86,245},{15,70,235}};
static const uint8_t kSpSel[18][3] = {{90,122,238},{100,131,248},{96,128,248},{91,124,247},{87,121,247},{81,117,247},{77,114,247},{72,110,247},
    {69,107,247},{63,104,246},{58,101,246},{53,97,246},{49,94,246},{44,91,245},{41,89,245},{38,87,245},{34,85,245},{16,71,236}};

static NSColor *sp_rgb(const uint8_t *c) { return [NSColor colorWithSRGBRed:c[0] / 255.0 green:c[1] / 255.0 blue:c[2] / 255.0 alpha:1]; }
static NSFont *sp_font(NSString *name, CGFloat size) { return [NSFont fontWithName:name size:size] ?: [NSFont systemFontOfSize:size]; }
static NSImage *sp_art(NSString *name) {
    static NSBundle *b;
    if (!b) b = [NSBundle bundleWithPath:@(getenv("TPS_ART_BUNDLE") ?: "/private/var/ammonia/core/tweaks/TenPointSix.bundle")];
    return [b imageForResource:name];
}

typedef NS_ENUM(int, TPSSpKind) { TPSSpShowAll, TPSSpItem, TPSSpDefinition, TPSSpCalc, TPSSpPrefs };
@interface TPSSpRow : NSObject
@property TPSSpKind kind;
@property NSString *title, *category;                                                   // the category only on a group's first row
@property NSImage *icon;
@property NSURL *url;
@property NSString *payload;
@end
@implementation TPSSpRow @end

#pragma mark - the categories (SL's names and order)

static NSArray<NSString *> *sp_order(void) {
    return @[@"Applications", @"System Preferences", @"Documents", @"Folders", @"Mail Messages", @"Contacts", @"Events & To Dos", @"Images",
             @"PDF Documents", @"Webpages", @"Music", @"Movies", @"Fonts", @"Presentations", @"Spreadsheets", @"Developer", @"Messages"];
}
static NSString *sp_category(NSString *type) {                                      // by conformance of the item's own type
    static NSArray *map; static NSMutableDictionary *memo;
    if (!map) map = @[@[@"com.apple.application", @"Applications"], @[@"com.apple.systempreference.prefpane", @"System Preferences"],
                      @[@"com.apple.mail.emlx", @"Mail Messages"], @[@"com.apple.mail.email", @"Mail Messages"], @[@"public.vcard", @"Contacts"],
                      @[@"com.apple.ical.ics", @"Events & To Dos"], @[@"com.adobe.pdf", @"PDF Documents"], @[@"public.image", @"Images"],
                      @[@"public.html", @"Webpages"], @[@"com.apple.webarchive", @"Webpages"], @[@"com.apple.web-internet-location", @"Webpages"],
                      @[@"public.audio", @"Music"], @[@"public.movie", @"Movies"], @[@"public.font", @"Fonts"],
                      @[@"com.apple.iwork.keynote.key", @"Presentations"], @[@"com.microsoft.powerpoint.ppt", @"Presentations"], @[@"org.openxmlformats.presentationml.presentation", @"Presentations"],
                      @[@"com.apple.iwork.numbers.numbers", @"Spreadsheets"], @[@"com.microsoft.excel.xls", @"Spreadsheets"], @[@"org.openxmlformats.spreadsheetml.sheet", @"Spreadsheets"],
                      @[@"public.source-code", @"Developer"], @[@"com.apple.ichat.transcript", @"Messages"], @[@"public.folder", @"Folders"]];
    if (!type) return @"Documents";
    if (!memo) memo = [NSMutableDictionary dictionary];
    NSString *hit = memo[type];
    if (hit) return hit;
    UTType *t = [UTType typeWithIdentifier:type]; hit = @"Documents";
    for (NSArray *m in map) { UTType *u = [UTType typeWithIdentifier:m[0]]; if (u && [t conformsToType:u]) { hit = m[1]; break; } }
    memo[type] = hit;
    return hit;
}

#pragma mark - the field (SL's capsule is the band's; the cell draws only its text and its cancel button)

@interface TPSSpFieldCell : NSSearchFieldCell @end
@implementation TPSSpFieldCell
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v { [self drawInteriorWithFrame:f inView:v]; }
@end
@interface TPSSpField : NSSearchField @end
@implementation TPSSpField
+ (Class)cellClass { return TPSSpFieldCell.class; }
@end

@interface TPSSpPanel : NSPanel @end
@implementation TPSSpPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@class TPSSpotlight;
@interface TPSSpView : NSView
@property (weak) TPSSpotlight *owner;
@end

#pragma mark - the menu

@interface TPSSpotlight : NSObject <NSSearchFieldDelegate, NSWindowDelegate> {
    TPSSpPanel *_panel; TPSSpView *_view; TPSSpField *_field;
    MDQueryRef _query; NSUInteger _generation; NSString *_text;
    NSMutableArray<TPSSpRow *> *_rows; NSInteger _selected;
    BOOL _debug;                                                                         // a harness: shown, never key
    BOOL _stale, _gathering, _settle;                                                    // the rows on show answer the text before this one; a query is still running; typing has paused: the menu may shrink
    CFAbsoluteTime _applied;                                                             // when this text's rows last changed
}
+ (instancetype)shared;
- (void)showAnchoredTo:(NSRect)anchor;
- (void)toggleAnchoredTo:(NSRect)anchor;
- (void)hide;
- (void)clear;
- (BOOL)visible;
@property (readonly) NSArray<TPSSpRow *> *rows;
@property (readonly) NSInteger selected;
@property (readonly) NSSearchField *field;
- (void)select:(NSInteger)row;
- (void)activate:(NSInteger)row;
@end

@implementation TPSSpView {
    NSTrackingArea *_tracking;
}
- (BOOL)isFlipped { return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_tracking];
}
- (NSInteger)rowAt:(NSPoint)p {
    if (p.y < kSpBand) return -1;
    NSInteger i = (NSInteger)floor((p.y - kSpBand) / kSpRow);
    return i < (NSInteger)self.owner.rows.count ? i : -1;
}
- (void)mouseMoved:(NSEvent *)e { NSInteger r = [self rowAt:[self convertPoint:e.locationInWindow fromView:nil]]; if (r >= 0) [self.owner select:r]; }
// The field is one text line tall (its text centred in the 22-pt capsule), so AppKit's own tracking of the ⊗ never starts:
// the button's spot, the capsule's full height, is this view's, and a click there clears the search as SL's does.
- (NSRect)cancelZone {
    NSSearchField *f = self.owner.field;
    if (!f.stringValue.length) return NSZeroRect;
    NSRect b = [f convertRect:[(NSSearchFieldCell *)f.cell cancelButtonRectForBounds:f.bounds] toView:self], cap = sp_capsule();
    return NSMakeRect(NSMinX(b) - 2, NSMinY(cap), NSMaxX(cap) - NSMinX(b) + 2, NSHeight(cap));
}
- (NSView *)hitTest:(NSPoint)p { return NSPointInRect([self convertPoint:p fromView:self.superview], [self cancelZone]) ? self : [super hitTest:p]; }
- (BOOL)cancelLit:(BOOL)on {                                                            // returns whether it was lit
    NSSearchField *f = self.owner.field;
    NSButtonCell *cb = [f.cell isKindOfClass:NSSearchFieldCell.class] ? ((NSSearchFieldCell *)f.cell).cancelButtonCell : nil;
    BOOL was = cb.isHighlighted;
    if (cb && was != on) { cb.highlighted = on; f.needsDisplay = YES; }
    return was;
}
- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    if (NSPointInRect(p, [self cancelZone])) { [self cancelLit:YES]; return; }          // cleared on the way up; SL's pressed ⊗ meanwhile
    if ([self rowAt:p] < 0) [super mouseDown:e];
}
- (void)mouseUp:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    BOOL lit = [self cancelLit:NO];
    if (lit && NSPointInRect(p, [self cancelZone])) { [self.owner clear]; return; }
    NSInteger r = [self rowAt:p]; if (r >= 0) [self.owner activate:r];
}
- (void)drawRect:(NSRect)dirty {
    NSRect b = self.bounds; CGFloat W = NSWidth(b), H = NSHeight(b);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:b xRadius:kSpCorner yRadius:kSpCorner];   // SL's menu: square under the bar, 5-pt corners below
    [shape appendBezierPathWithRect:NSMakeRect(0, 0, W, MIN(H, kSpCorner))];
    [[NSColor colorWithWhite:1 alpha:0.95] setFill]; [shape fill];
    [NSGraphicsContext saveGraphicsState]; [shape addClip];
    for (int i = 0; i < 31 && i < H; i++) { [sp_rgb(kSpBandRows[i]) setFill]; NSRectFill(NSMakeRect(0, i, W, 1)); }
    [[NSColor colorWithWhite:0 alpha:0.02] setFill]; NSRectFillUsingOperation(NSMakeRect(kSpColumn + 1, kSpBand, W - kSpColumn - 1, H - kSpBand), NSCompositingOperationSourceOver);
    [[NSColor colorWithWhite:0 alpha:0.1] setFill]; NSRectFillUsingOperation(NSMakeRect(kSpColumn, kSpBand, 1, H - kSpBand), NSCompositingOperationSourceOver);
    NSRect f = sp_capsule(); CGFloat rad = NSHeight(f) / 2;                              // the capsule: white, grey rim, darker top edge + inner shadow
    NSBezierPath *cap = [NSBezierPath bezierPathWithRoundedRect:f xRadius:rad yRadius:rad];
    [NSColor.whiteColor setFill]; [cap fill];
    [NSGraphicsContext saveGraphicsState]; [cap addClip];
    [[NSColor colorWithWhite:132 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(f), NSMinY(f), NSWidth(f), 1));
    [[NSColor colorWithWhite:216 / 255.0 alpha:1] setFill]; NSRectFill(NSMakeRect(NSMinX(f), NSMinY(f) + 1, NSWidth(f), 1));
    [NSGraphicsContext restoreGraphicsState];
    [[NSColor colorWithSRGBRed:182 / 255.0 green:183 / 255.0 blue:186 / 255.0 alpha:1] setStroke];
    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(f, 0.5, 0.5) xRadius:rad - 0.5 yRadius:rad - 0.5]; rim.lineWidth = 1; [rim stroke];
    NSShadow *emboss = [NSShadow new]; emboss.shadowOffset = NSMakeSize(0, -1); emboss.shadowColor = [NSColor colorWithWhite:0 alpha:0.5];
    NSMutableParagraphStyle *right = [NSMutableParagraphStyle new]; right.alignment = NSTextAlignmentRight; right.lineBreakMode = NSLineBreakByClipping;
    [@"Spotlight" drawInRect:NSMakeRect(0, 8, kSpLabelRight - 2, 17) withAttributes:@{NSFontAttributeName: sp_font(@"LucidaGrande-Bold", 12), NSForegroundColorAttributeName: NSColor.whiteColor, NSShadowAttributeName: emboss, NSParagraphStyleAttributeName: right}];
    NSMutableParagraphStyle *tail = [NSMutableParagraphStyle new]; tail.lineBreakMode = NSLineBreakByTruncatingTail;
    NSArray<TPSSpRow *> *rows = self.owner.rows; NSInteger sel = self.owner.selected;
    for (NSInteger i = 0; i < (NSInteger)rows.count; i++) {
        TPSSpRow *r = rows[i]; CGFloat top = kSpBand + i * kSpRow; BOOL lit = i == sel;
        if (lit) for (int k = 0; k < (int)kSpHilite; k++) { [sp_rgb(kSpSel[MIN(17, (int)round(k * 17.0 / (kSpHilite - 1)))]) setFill]; NSRectFill(NSMakeRect(0, top + 4 + k, W, 1)); }
        NSColor *ink = lit ? NSColor.whiteColor : NSColor.blackColor;
        if (r.category) [r.category drawInRect:NSMakeRect(0, top + 6, kSpLabelRight - 2, 15) withAttributes:@{NSFontAttributeName: sp_font(@"LucidaGrande", 11), NSForegroundColorAttributeName: lit ? NSColor.whiteColor : [NSColor colorWithWhite:0 alpha:0.7], NSParagraphStyleAttributeName: right}];
        if (r.icon) [r.icon drawInRect:NSMakeRect(kSpIconX, top + 6, 16, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        [r.title drawInRect:NSMakeRect(kSpTextX, top + 5, W - kSpTextX - 8, 17) withAttributes:@{NSFontAttributeName: sp_font(@"LucidaGrande", 13), NSForegroundColorAttributeName: ink, NSParagraphStyleAttributeName: tail}];
    }
    [NSGraphicsContext restoreGraphicsState];
}
@end

@implementation TPSSpotlight
+ (instancetype)shared { static TPSSpotlight *s; static dispatch_once_t once; dispatch_once(&once, ^{ s = [TPSSpotlight new]; }); return s; }
- (NSArray<TPSSpRow *> *)rows { return _rows ?: @[]; }
- (NSInteger)selected { return _selected; }
- (NSSearchField *)field { return _field; }

- (void)build {
    if (_panel) return;
    _rows = [NSMutableArray array]; _selected = -1;
    _panel = [[TPSSpPanel alloc] initWithContentRect:NSMakeRect(0, 0, kSpW, kSpBand) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    _panel.level = NSPopUpMenuWindowLevel; _panel.opaque = NO; _panel.backgroundColor = NSColor.clearColor; _panel.hasShadow = YES;
    _panel.hidesOnDeactivate = NO; _panel.becomesKeyOnlyIfNeeded = NO; _panel.acceptsMouseMovedEvents = YES; _panel.animationBehavior = NSWindowAnimationBehaviorNone;
    _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorTransient;
    _panel.delegate = self; _panel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    _view = [[TPSSpView alloc] initWithFrame:_panel.contentView.bounds]; _view.owner = self; _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _panel.contentView = _view;
    NSRect cap = sp_capsule(); NSFont *font = sp_font(@"LucidaGrande", 12); CGFloat lh = ceil(font.ascender - font.descender + font.leading);
    _field = [[TPSSpField alloc] initWithFrame:NSMakeRect(NSMinX(cap) + kSpTextIn - 2, round(NSMidY(cap) - lh / 2), NSWidth(cap) - kSpTextIn + 2, lh)];   // one text line centred on the capsule (a 22-pt field puts its text, editor and caret at the top); the cell pads 2: SL's 13 in
    mb_sl_cancel(_field);
    _field.font = font; _field.focusRingType = NSFocusRingTypeNone; _field.bezeled = NO; _field.drawsBackground = NO;
    _field.placeholderString = @""; _field.delegate = self; _field.sendsSearchStringImmediately = YES; _field.sendsWholeSearchString = NO;
    ((NSSearchFieldCell *)_field.cell).searchButtonCell = nil;
    _field.cell.usesSingleLineMode = YES; _field.cell.scrollable = YES; _field.cell.wraps = NO;   // one centred line: the caret and the editor sit on the text, not the whole 22
    [_view addSubview:_field];
}
- (BOOL)visible { return _panel.isVisible; }
- (void)layoutForRows {
    NSRect f = _panel.frame; CGFloat h = kSpBand + (_rows.count ? _rows.count * kSpRow + kSpBottom : 0), top = NSMaxY(f);
    if (_rows.count && h < NSHeight(f) && !_settle) {                                    // shrinking waits for the answer to be whole and the typing to pause (a third of a second)
        NSUInteger gen = _generation;
        if (!_gathering) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 350 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
            if (gen != self->_generation || self->_gathering) return;
            self->_settle = YES; [self layoutForRows]; self->_settle = NO; });
        h = NSHeight(f);
    }
    NSRect want = NSMakeRect(NSMinX(f), top - h, kSpW, h);
    if (!NSEqualRects(f, want)) [_panel setFrame:want display:NO];                       // one draw per change, below
    _view.needsDisplay = YES;
}
- (void)showAnchoredTo:(NSRect)a {
    [self build];
    CGFloat h = NSHeight(_panel.frame);
    [_panel setFrame:NSMakeRect(NSMaxX(a) - kSpW, NSMinY(a) - h, kSpW, h) display:NO];
    [self layoutForRows];
    if (_debug) { [_panel orderFront:nil]; return; }
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;        // whom the keyboard goes back to (a click on CC's magnifier never made CC front)
    if (front && front.processIdentifier != getpid() && ![front.bundleIdentifier isEqualToString:@"com.apple.controlcenter"]) sp_prevApp = front;
    [_panel makeKeyAndOrderFront:nil];
    SEL steal = NSSelectorFromString(@"_stealKeyFocusWithOptions:");                     // Spotlight's own way to key focus without activating
    if ([NSApp respondsToSelector:steal]) ((int (*)(id, SEL, unsigned))objc_msgSend)(NSApp, steal, 0);
    [_panel makeFirstResponder:_field];
    [_field selectText:nil];
    [self statusItem:YES];
}
- (void)toggleAnchoredTo:(NSRect)a { if (self.visible) [self hide]; else [self showAnchoredTo:a]; }
- (void)hide {
    if (!_panel.isVisible) return;
    [self stopQuery]; _gathering = NO;
    [_panel orderOut:nil];
    [self statusItem:NO];
    SEL back = NSSelectorFromString(@"_releaseKeyFocus");                                 // Spotlight.app's own way to hand the keyboard back to the app that had it
    if ([NSApp respondsToSelector:back]) ((void (*)(id, SEL))objc_msgSend)(NSApp, back);
    if (sp_prevApp && !sp_prevApp.terminated) {                                          // and make sure it is that app, not the process the magnifier's click went to
        if ([NSApp respondsToSelector:@selector(yieldActivationToApplication:)]) [NSApp yieldActivationToApplication:sp_prevApp];
        [sp_prevApp activateWithOptions:0];
    }
}
- (void)clear {                                                                          // the ⊗: an empty field (still being typed in), the menu back to its band
    NSText *ed = _field.currentEditor;
    if (ed) ed.string = @""; else _field.stringValue = @"";
    [self search:@""];
    if (!_debug && _panel.firstResponder != ed) [_panel makeFirstResponder:_field];
    _view.needsDisplay = YES; _field.needsDisplay = YES;
}
- (void)statusItem:(BOOL)lit {                                                           // CC's magnifier lit while the menu is down
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:@"com.tenpointsix.spotlight.state" object:nil userInfo:@{@"shown": @(lit)} deliverImmediately:YES];
}
- (void)windowDidResignKey:(NSNotification *)n { if (!_debug) [self hide]; }

#pragma mark keys

- (void)select:(NSInteger)row { if (row != _selected && row >= -1 && row < (NSInteger)_rows.count) { _selected = row; _view.needsDisplay = YES; } }
- (void)controlTextDidChange:(NSNotification *)n { [self search:_field.stringValue]; }
- (BOOL)control:(NSControl *)c textView:(NSTextView *)tv doCommandBySelector:(SEL)s {
    if (s == @selector(moveDown:)) { [self select:MIN((NSInteger)_rows.count - 1, _selected + 1)]; return YES; }
    if (s == @selector(moveUp:)) { [self select:MAX(0, _selected - 1)]; return YES; }
    if (s == @selector(insertNewline:)) { [self activate:_selected]; return YES; }
    if (s == @selector(cancelOperation:)) { [self hide]; return YES; }
    return NO;
}
- (void)activate:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_rows.count) return;
    TPSSpRow *r = _rows[row]; NSWorkspace *ws = NSWorkspace.sharedWorkspace;
    switch (r.kind) {
        case TPSSpShowAll: [ws showSearchResultsForQueryString:_text ?: @""]; break;
        case TPSSpPrefs: [ws openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.Siri-Settings.extension"]]; break;
        case TPSSpCalc: [NSPasteboard.generalPasteboard clearContents]; [NSPasteboard.generalPasteboard setString:r.payload forType:NSPasteboardTypeString]; break;
        default: if (r.url) [ws openURL:r.url]; break;
    }
    [self hide];
}

#pragma mark the search

- (void)stopQuery { if (_query) { [NSNotificationCenter.defaultCenter removeObserver:self name:nil object:(__bridge id)_query]; MDQueryStop(_query); CFRelease(_query); _query = NULL; } }
- (void)search:(NSString *)text {
    [self stopQuery];
    _generation++; _text = [text copy];
    NSArray *words = [[text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
    _selected = -1;
    if (!words.count) { [_rows removeAllObjects]; _stale = _gathering = NO; [self layoutForRows]; return; }
    // Typing on: the last answer stays up until this text's own rows come (emptied and regrown at every key, the menu
    // flickered between heights); while the store is still answering the menu only grows, and settles when it has finished.
    if (_rows.count) _stale = YES; else [self assemble:@[]];                             // from empty: Show All, the definition, the sum at once
    _gathering = YES;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *w in words) [parts addObject:[NSString stringWithFormat:@"(* = \"%@*\"cdw)", [[w stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""]]];
    NSString *q = [[parts componentsJoinedByString:@" && "] stringByAppendingString:@" && (kMDItemSupportFileType != \"MDSystemFile\")"];   // SL's menu left the system's own files out
    MDQueryRef mq = MDQueryCreate(NULL, (__bridge CFStringRef)q, NULL, (__bridge CFArrayRef)@[(__bridge id)kMDQueryResultContentRelevance, (__bridge id)kMDItemContentType, (__bridge id)kMDItemDisplayName]);   // sort keys ride with the results: no per-item fetch
    if (!mq) { _gathering = NO; [self assemble:@[]]; return; }
    MDQuerySetSearchScope(mq, (__bridge CFArrayRef)@[(__bridge id)kMDQueryScopeComputer], 0);
    MDQuerySetSortOptionFlagsForAttribute(mq, kMDQueryResultContentRelevance, kMDQueryReverseSortOrderFlag);
    MDQuerySetBatchingParameters(mq, (MDQueryBatchingParams){ 40, 80, 100, 250, 200, 500 });   // counts and milliseconds
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(queryProgress:) name:(__bridge NSString *)kMDQueryProgressNotification object:(__bridge id)mq];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(queryProgress:) name:(__bridge NSString *)kMDQueryDidFinishNotification object:(__bridge id)mq];
    _query = mq;
    if (!MDQueryExecute(mq, 0)) { [self stopQuery]; _gathering = NO; [self assemble:@[]]; }
}
static BOOL sp_hidden(NSString *path) {                                                  // the store's copies no one means: cryptexes, caches, temp
    static NSArray *skip;
    if (!skip) skip = @[@"/System/Volumes/Preboot/", @"/System/Cryptexes/", @"/private/var/", @"/System/Volumes/Data/private/var/", @"/Library/Developer/CoreSimulator/",
                        [NSHomeDirectory() stringByAppendingString:@"/Library/Caches/"], [NSHomeDirectory() stringByAppendingString:@"/Library/Containers/"]];
    for (NSString *p in skip) if ([path hasPrefix:p]) return YES;
    return [path containsString:@"/.Trash/"];
}
- (void)queryProgress:(NSNotification *)n {
    if ((__bridge MDQueryRef)n.object != _query) return;
    BOOL finished = [n.name isEqualToString:(__bridge NSString *)kMDQueryDidFinishNotification];
    if (!finished && (MDQueryGetResultCount(_query) == 0 || (!_stale && CFAbsoluteTimeGetCurrent() - _applied < 0.4))) return;   // nothing yet, or this text's rows changed a moment ago
    if (finished) _gathering = NO;
    MDQueryRef mq = _query; MDQueryDisableUpdates(mq);
    CFIndex count = MIN(MDQueryGetResultCount(mq), kSpMost);
    NSMutableArray *found = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (CFIndex i = 0; i < count; i++) {
        MDItemRef it = (MDItemRef)MDQueryGetResultAtIndex(mq, i);
        NSString *path = CFBridgingRelease(MDItemCopyAttribute(it, kMDItemPath));
        if (!path.length || sp_hidden(path)) continue;
        id name = (__bridge id)MDQueryGetAttributeValueOfResultAtIndex(mq, kMDItemDisplayName, i), type = (__bridge id)MDQueryGetAttributeValueOfResultAtIndex(mq, kMDItemContentType, i);
        TPSSpRow *r = [TPSSpRow new]; r.kind = TPSSpItem; r.title = [name isKindOfClass:NSString.class] && [name length] ? name : path.lastPathComponent; r.url = [NSURL fileURLWithPath:path];
        r.payload = sp_category([type isKindOfClass:NSString.class] ? type : nil);
        [found addObject:r];
    }
    MDQueryEnableUpdates(mq);
    [self assemble:found];
}
- (void)assemble:(NSArray<TPSSpRow *> *)found {
    _stale = NO; _applied = CFAbsoluteTimeGetCurrent();
    NSMutableArray *rows = [NSMutableArray array]; NSString *text = _text ?: @"";
    TPSSpRow *all = [TPSSpRow new]; all.kind = TPSSpShowAll; all.title = @"Show All"; all.icon = sp_art(@"spotlight-showall"); [rows addObject:all];
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    for (TPSSpRow *r in found) { NSMutableArray *g = groups[r.payload] ?: (groups[r.payload] = [NSMutableArray array]); if (g.count < kSpPerGroup) [g addObject:r]; }
    TPSSpRow *top = nil;                                                                 // SL's Top Hit: an application named like the words, else the store's best
    for (TPSSpRow *r in groups[@"Applications"]) if ([[r.title lowercaseString] hasPrefix:[text lowercaseString]]) { top = r; break; }
    if (!top) top = groups[@"Applications"].firstObject ?: found.firstObject;
    if (top) { TPSSpRow *t = [TPSSpRow new]; t.kind = TPSSpItem; t.title = top.title; t.url = top.url; t.category = @"Top Hit"; [rows addObject:t]; }
    NSString *def = text.length > 1 ? CFBridgingRelease(DCSCopyTextDefinition(NULL, (__bridge CFStringRef)text, CFRangeMake(0, (CFIndex)text.length))) : nil;
    if (def.length) {
        NSArray *parts = [def componentsSeparatedByString:@" | "];                      // headword | pronunciation | the senses
        NSString *senses = parts.count >= 3 ? [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@" | "] : parts.lastObject;
        TPSSpRow *d = [TPSSpRow new]; d.kind = TPSSpDefinition; d.category = @"Definition"; d.title = [senses stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        d.url = [NSURL URLWithString:[@"dict://" stringByAppendingString:[text stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet] ?: @""]];
        d.icon = [NSWorkspace.sharedWorkspace iconForFile:@"/System/Applications/Dictionary.app"]; [rows addObject:d];
    }
    static NSRegularExpression *arith; if (!arith) arith = [NSRegularExpression regularExpressionWithPattern:@"^[0-9.()\\s]*[0-9.)][\\s]*[-+*/^%][0-9.()\\s+*/^%-]*$" options:0 error:NULL];
    if ([arith numberOfMatchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        @try {
            NSNumber *v = [[NSExpression expressionWithFormat:[text stringByReplacingOccurrencesOfString:@"^" withString:@"**"]] expressionValueWithObject:nil context:nil];
            if ([v isKindOfClass:NSNumber.class]) {
                NSNumberFormatter *nf = [NSNumberFormatter new]; nf.numberStyle = NSNumberFormatterDecimalStyle; nf.maximumFractionDigits = 10; nf.usesGroupingSeparator = NO;
                TPSSpRow *c = [TPSSpRow new]; c.kind = TPSSpCalc; c.category = @"Calculator"; c.payload = [nf stringFromNumber:v]; c.title = [@"= " stringByAppendingString:c.payload];
                c.icon = [NSWorkspace.sharedWorkspace iconForFile:@"/System/Applications/Calculator.app"]; [rows addObject:c];
            }
        } @catch (__unused NSException *e) {}
    }
    for (NSString *cat in sp_order()) {
        BOOL first = YES;
        for (TPSSpRow *r in groups[cat]) { if (first) r.category = cat; first = NO; [rows addObject:r]; }
    }
    NSScreen *scr = _panel.screen ?: NSScreen.mainScreen;                                // no taller than the screen: the last groups go first
    NSUInteger most = (NSUInteger)MAX(3, floor((NSHeight(scr.visibleFrame) - kSpBand - kSpBottom) / kSpRow) - 1);
    if (rows.count > most) [rows removeObjectsInRange:NSMakeRange(most, rows.count - most)];
    TPSSpRow *prefs = [TPSSpRow new]; prefs.kind = TPSSpPrefs; prefs.title = @"Spotlight Preferences…"; [rows addObject:prefs];
    static NSCache<NSString *, NSImage *> *icons; if (!icons) { icons = [NSCache new]; icons.countLimit = 600; }
    for (TPSSpRow *r in rows) if (r.kind == TPSSpItem && !r.icon && r.url.path) {
        NSImage *im = [icons objectForKey:r.url.path] ?: [NSWorkspace.sharedWorkspace iconForFile:r.url.path];
        if (im) { [icons setObject:im forKey:r.url.path]; r.icon = im; }
    }
    _rows = rows;
    if (_selected < 0 || _selected >= (NSInteger)rows.count) _selected = rows.count > 1 ? 1 : 0;
    [self layoutForRows];
}
- (void)setDebug:(BOOL)d { _debug = d; }
@end

#pragma mark - Spotlight.app: its menu is ours

static NSRect sp_anchor(void) {                                                          // CC's magnifier, else Spotlight's own, else the bar's right end
    if (NSWidth(sp_cc_anchor) > 0) return sp_cc_anchor;
    @try {
        id del = NSApp.delegate, mi = [del respondsToSelector:@selector(menuItem)] ? ((id (*)(id, SEL))objc_msgSend)(del, @selector(menuItem)) : nil;
        NSStatusItem *si = [mi respondsToSelector:@selector(statusItem)] ? ((id (*)(id, SEL))objc_msgSend)(mi, @selector(statusItem)) : nil;
        NSRect f = si.button.window.frame;
        if ([si isKindOfClass:NSStatusItem.class] && NSWidth(f) > 0 && NSMinY(f) > 0) return f;
    } @catch (__unused NSException *e) {}
    NSScreen *s = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    return NSMakeRect(NSMaxX(s.frame) - 11 - 28, NSMaxY(s.visibleFrame), 28, NSMaxY(s.frame) - NSMaxY(s.visibleFrame));
}
@interface TPS_SpDelegate : NSObject @end
@implementation TPS_SpDelegate
- (void)toggleSpotlightForScreen:(id)screen { [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
- (void)presentSpotlightWithCompletionHandler:(void (^)(void))done { [TPSSpotlight.shared showAnchoredTo:sp_anchor()]; if (done) done(); }
- (void)dismissSpotlightWithReason:(NSInteger)why { [TPSSpotlight.shared hide]; ZKOrig(void, why); }
- (void)dismissSpotlight { [TPSSpotlight.shared hide]; ZKOrig(void); }
@end
@interface TPS_SpMenuItem : NSObject @end
@implementation TPS_SpMenuItem
- (void)_showWindow:(BOOL)a menu:(BOOL)m { [TPSSpotlight.shared showAnchoredTo:sp_anchor()]; }
- (void)_toggle:(BOOL)a menu:(BOOL)m { [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
- (void)_toggleAfterSwitchingToScreen:(id)s forceShow:(BOOL)force menu:(BOOL)m { if (force) [TPSSpotlight.shared showAnchoredTo:sp_anchor()]; else [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
- (BOOL)isWindowShowing { return TPSSpotlight.shared.visible; }
@end

#pragma mark - the bar: SL's magnifier is Control Center's (right of the clock); Spotlight's own item stays out of the bar

static NSRect sp_anchor(void);                                                               // where CC's magnifier is, as it tells us
static char kSpOwn;                                                                      // Spotlight's own magnifier: kept out of the bar for good
@interface TPS_SpStatusItemClass : NSObject @end
@implementation TPS_SpStatusItemClass
+ (id)_itemInStatusBar:(id)bar withLength:(CGFloat)len withPriority:(NSInteger)pri systemInsertOrder:(NSInteger)order {
    NSStatusItem *it = ZKOrig(id, bar, len, pri, order);
    if ([it isKindOfClass:NSStatusItem.class]) { objc_setAssociatedObject(it, &kSpOwn, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC); it.visible = NO; it.length = 0; }
    return it;
}
- (void)setVisible:(BOOL)on { ZKOrig(void, objc_getAssociatedObject(self, &kSpOwn) ? NO : on); }
- (void)setLength:(CGFloat)len { ZKOrig(void, objc_getAssociatedObject(self, &kSpOwn) ? 0 : len); }
@end
@interface TPSSpBridge : NSObject @end
@implementation TPSSpBridge
- (NSRect)rect:(NSDictionary *)u { return NSMakeRect([u[@"x"] doubleValue], [u[@"y"] doubleValue], [u[@"w"] doubleValue], [u[@"h"] doubleValue]); }
- (void)anchor:(NSNotification *)n { sp_cc_anchor = [self rect:n.userInfo]; }
- (void)toggle:(NSNotification *)n { sp_cc_anchor = [self rect:n.userInfo]; [TPSSpotlight.shared toggleAnchoredTo:sp_anchor()]; }
@end

void spotlight_install(void) {
    if (!objc_getClass("SPAppDelegate") || !objc_getClass("SPSpotlightMenuItem")) { NSLog(@"tpsspotlight: Spotlight's classes missing, not hooking"); return; }
    @try { ZKSwizzle(TPS_SpDelegate, SPAppDelegate); ZKSwizzle(TPS_SpMenuItem, SPSpotlightMenuItem); ZKSwizzle(TPS_SpStatusItemClass, NSStatusItem); }
    @catch (NSException *e) { NSLog(@"tpsspotlight: install threw %@: %@", e.name, e.reason); return; }
    static TPSSpBridge *bridge; bridge = [TPSSpBridge new];
    [NSDistributedNotificationCenter.defaultCenter addObserver:bridge selector:@selector(anchor:) name:@"com.tenpointsix.spotlight.anchor" object:nil];
    [NSDistributedNotificationCenter.defaultCenter addObserver:bridge selector:@selector(toggle:) name:@"com.tenpointsix.spotlight.toggle" object:nil];
    NSLog(@"tpsspotlight: hooked (SL's menu for Spotlight)");
}

// a harness: the menu at the main screen's top right, never key, with a query
void spotlight_debug_show(const char *query) {
    [TPSSpotlight.shared setDebug:YES];
    [TPSSpotlight.shared showAnchoredTo:sp_anchor()];
    TPSSpotlight.shared.field.stringValue = @(query ?: "");
    [TPSSpotlight.shared search:@(query ?: "")];
}
