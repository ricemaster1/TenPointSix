#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "growbox.h"
#import "tpsfinder.h"
#import <stdio.h>
#import <time.h>
const char *tps_file(const char *name);

static const CGFloat kGrip = 15;
static const CGFloat kCorner = 4;        // SL's window corner: a 4-pt arc (VM pixels), not Sequoia's 12-pt squircle
static const CGFloat kQLCorner = 6.5;    // the Quick Look HUD's: its art's arc

static BOOL gb_ours(NSWindow *w) { return tb_kind(w) && (w.styleMask & NSWindowStyleMaskResizable); }
static BOOL gb_ql(NSWindow *w) {                           // the Quick Look HUD, windowed (full screen has no corners to round)
    static Class ql;
    if (!ql) ql = objc_getClass("QLPreviewPanel");
    return ql && [w isKindOfClass:ql] && !(w.styleMask & NSWindowStyleMaskFullScreen);
}
static BOOL gb_grip_only(NSWindow *w) { return gb_ours(w) || gb_ql(w); }   // SL's HUD resizes by its grip alone too

// the grip's square in the frame view (bottom-left origin)
static BOOL gb_in_grip(NSWindow *w, NSPoint p) {
    NSRect f = w.contentView.superview.bounds;
    return NSPointInRect(p, NSMakeRect(NSMaxX(f) - kGrip, NSMinY(f), kGrip, kGrip));
}

// what's in the window's bottom-right corner sets SL's grow box: a bottom bar → the bar draws the grip 4 in; a scroll view showing a
// scroller → SL's 15x15 corner box (the scroller stops above/left of it); bare content → the grip 1 in
typedef NS_ENUM(NSInteger, TPSGrowStyle) { TPSGrowBar, TPSGrowBare, TPSGrowCorner };

static BOOL gb_showing(NSScrollView *sv, BOOL vertical) {
    NSScroller *s = vertical ? sv.verticalScroller : sv.horizontalScroller;
    return (vertical ? sv.hasVerticalScroller : sv.hasHorizontalScroller) && s && !s.hidden && sv.scrollerStyle == NSScrollerStyleLegacy;
}
// what's under the corner, front to back, stopping at the first bar or scroll view (never into a scroll view's content: a grid's
// hundreds of icon views made AppKit's hitTest: the slow part of every tile while the icon-size slider moves)
static TPSGrowStyle gb_under(NSView *v, NSPoint p, Class bar, Class path, BOOL *found) {
    for (NSView *s in v.subviews.reverseObjectEnumerator) {
        if (s.hidden || s.alphaValue <= 0 || [s isKindOfClass:objc_getClass("TPSGrowBox")]) continue;
        NSPoint q = [s convertPoint:p fromView:v];
        if (!NSPointInRect(q, s.bounds)) continue;
        if ((bar && [s isKindOfClass:bar]) || (path && [s.nextResponder isKindOfClass:path])) { *found = YES; return TPSGrowBar; }
        if ([s isKindOfClass:NSScrollView.class]) {
            *found = YES;
            return gb_showing((NSScrollView *)s, YES) || gb_showing((NSScrollView *)s, NO) ? TPSGrowCorner : TPSGrowBare;
        }
        TPSGrowStyle st = gb_under(s, q, bar, path, found);
        if (*found) return st;
    }
    return TPSGrowBare;
}
static TPSGrowStyle gb_style(NSWindow *w) {
    NSView *c = w.contentView, *fv = c.superview;
    static Class bar, path;
    if (!bar) { bar = objc_getClass("TStatusBar"); path = objc_getClass("TPathBarController"); }
    NSPoint p = [c convertPoint:NSMakePoint(NSMaxX(fv.bounds) - 7, fv.isFlipped ? NSMaxY(fv.bounds) - 7 : 7) fromView:fv];
    BOOL found = NO;
    return gb_under(c, p, bar, path, &found);
}

@interface TPSGrowBox : NSView @property TPSGrowStyle style; @end
@implementation TPSGrowBox
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    if (self.style == TPSGrowBar) return;                 // the bar draws it (a view over Finder's status bar never showed)
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    if (self.style == TPSGrowCorner) {
        [[TPSCarousel pixelArt:@"growbox-corner"] drawInRect:NSMakeRect(0, 0, kGrip, kGrip) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
        return;
    }
    NSRect art = self.isFlipped ? NSMakeRect(kGrip - 1 - 11, kGrip - 1 - 11, 11, 11) : NSMakeRect(kGrip - 1 - 11, 1, 11, 11);
    [[TPSCarousel pixelArt:@"growbox"] drawInRect:art fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
}
@end

// keep the grip on top of the window's content (its own layer: Finder's bars are layer-backed), in the corner
static void gb_place(NSWindow *w) {
    NSView *c = w.contentView;
    if (!c || !gb_ours(w)) return;
    TPSGrowBox *g = nil;
    for (NSView *v in c.subviews) if ([v isKindOfClass:TPSGrowBox.class]) g = (TPSGrowBox *)v;
    if (!g) {
        g = [[TPSGrowBox alloc] initWithFrame:NSZeroRect];
        g.wantsLayer = YES;
        g.autoresizingMask = NSViewMinXMargin | (c.isFlipped ? NSViewMinYMargin : NSViewMaxYMargin);
    }
    NSRect want = NSMakeRect(NSMaxX(c.bounds) - kGrip, c.isFlipped ? NSMaxY(c.bounds) - kGrip : NSMinY(c.bounds), kGrip, kGrip);
    if (!NSEqualRects(g.frame, want)) g.frame = want;
    if (c.subviews.lastObject != g) [c addSubview:g positioned:NSWindowAbove relativeTo:nil];
    TPSGrowStyle st = gb_style(w);
    if (g.style != st) { g.style = st; g.needsDisplay = YES; }
}
void growbox_refresh(NSWindow *w) { gb_place(w); }
// no bottom bar: the corner's scroll view leaves SL's box free - a lone scroller stops 15 short of the corner
@interface TPS_NSScrollView_growbox : NSScrollView @end
// any app's window: SL's scroll bar in place of AppKit's stock one. Adopt unless it's ours. The gate can't read
// sv.window at tile time (a scroll view tiles BEFORE it's in a window, so sv.window is nil and the gate always
// failed - that's why no app got the bar). Adopt on the swap; the window-kind check happens at draw/place time.
BOOL tps_skip(const char *module);                          // TenPointSix.m: /tmp/tenpointsix.skip
static void gb_adopt(NSScrollView *sv) {
    static Class sl;
    static int off = -1;
    if (off < 0) off = tps_skip("scrollers");
    if (off) return;
    if (!sl) sl = NSClassFromString(@"_TtC11TenPointSix17TPSLegacyScroller");
    if (!sl) return;
    NSScroller *v = sv.verticalScroller, *h = sv.horizontalScroller;
    if ([v isKindOfClass:sl] || [h isKindOfClass:sl]) return;      // already SL's
    if ((v && v.class != NSScroller.class) || (h && h.class != NSScroller.class)) return;   // an app's own scroller stays (iTerm2 messages its PTYScroller)
    sv.verticalScroller = [sl new];
    sv.horizontalScroller = [sl new];
    sv.scrollerStyle = NSScrollerStyleLegacy;
}

@implementation TPS_NSScrollView_growbox
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (self.window) gb_adopt(self);     // adopt once the scroll view is actually in a window (tile runs too early)
}
- (void)tile {
    gb_adopt(self);
    ZKOrig(void);
    NSWindow *w = self.window;
    NSString *k = tb_kind(w);
    if (!([k isEqualToString:@"unified"] || [k hasPrefix:@"app"]) || !gb_ours(w)) return;   // Info windows shorten their own
    NSRect f = [self convertRect:self.bounds toView:nil], cb = [w.contentView convertRect:w.contentView.bounds toView:nil];
    if (NSMaxX(f) < NSMaxX(cb) - 1 || NSMinY(f) > NSMinY(cb) + 1 || gb_style(w) == TPSGrowBar) return gb_place(w);
    BOOL v = gb_showing(self, YES), h = gb_showing(self, NO);
    if (v != h) {
        NSScroller *s = v ? self.verticalScroller : self.horizontalScroller;
        NSRect sf = s.frame;
        if (v && NSHeight(sf) > kGrip) { if (!self.isFlipped) sf.origin.y += kGrip; sf.size.height -= kGrip; }
        if (h && NSWidth(sf) > kGrip) sf.size.width -= kGrip;
        s.frame = sf;
    }
    gb_place(w);
}
@end

@interface TPS_NSWindow_growbox : NSWindow @end
@implementation TPS_NSWindow_growbox
- (long long)_resizeDirectionForMouseLocation:(NSPoint)p {
    if (!gb_grip_only(self)) return ZKOrig(long long, p);
    return gb_in_grip(self, p) ? 7 : -1;    // AppKit's directions: 7 = bottom-right corner, -1 = none
}
- (BOOL)_allowsExteriorResizing { return gb_grip_only(self) ? NO : ZKOrig(BOOL); }
- (BOOL)_shouldShowResizeCursor { return gb_grip_only(self) ? NO : ZKOrig(BOOL); }   // SL keeps the arrow over the grip
@end

@interface TPS_NSThemeFrame_growbox : NSView @end
@implementation TPS_NSThemeFrame_growbox
- (id)_cornerMask {                                   // SL's corners: a 4-pt arc, and square at the bottom on plain windows
    NSImage *m = ZKOrig(id);                          // nil in full screen: SL's arc goes with it
    NSString *k = tb_kind(self.window) ?: ss_service_sheet(self.window) ? @"plain" : nil;   // the panel's Other… sheet: its frame is Finder's (QL's is NSNextStepFrame: no _cornerMask)
    if (!m || !k) return m;
    CGFloat rad = kCorner;
    BOOL roundBottom = [k isEqualToString:@"unified"] || [k isEqualToString:@"app-toolbar"];   // SL arcs all four on the windows wearing the unified gradient; Info, dialogs and panels stay square below
    static NSMutableDictionary<NSString *, NSImage *> *masks;                            // by size: AppKit hands out a fresh mask per frame (an association on it never hit, only leaked)
    if (!masks) masks = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@ %d %.0f", NSStringFromSize(m.size), roundBottom, rad];
    NSImage *sl = masks[key];
    if (!sl) {
        sl = [NSImage imageWithSize:m.size flipped:NO drawingHandler:^BOOL(NSRect r) {
            [NSColor.blackColor setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:rad yRadius:rad] fill];          // Sequoia's own mask is a 12-pt squircle: ours instead
            if (!roundBottom) NSRectFill(NSMakeRect(0, 0, NSWidth(r), floor(NSHeight(r) / 2)));
            return YES;
        }];
        sl.capInsets = m.capInsets;                   // 12 all round: the arc sits inside the corner tile, which the server never resamples
        sl.resizingMode = m.resizingMode;
        masks[key] = sl;
    }
    return sl;
}
- (BOOL)_isInResizeRegion:(NSPoint)p { return gb_ours(self.window) ? gb_in_grip(self.window, p) : ZKOrig(BOOL, p); }
- (void)layout { ZKOrig(void); gb_place(self.window); }
@end

// Quick Look's panel is not a themed window: QLPreviewPanel's contentView is a QLPreviewBackgroundView
// (NSPopoverFrame : NSVisualEffectView) and its frame view is a bare NSNextStepFrame with no _cornerMask,
// so the NSThemeFrame hook above never sees it. -_cornerRadius looks like the lever and is NOT: a
// call-counting probe over a full show + resize recorded ZERO calls to it, zero to _copyFrameMaskPathInRect:
// and zero to drawBackgroundInRect:, but seven each to _cornerMask / _maskImage / _cornerPath (the shape is
// CoreUI widget art; nothing reads the radius). Forcing the radius to 0, 6 and 12 gave byte-identical pixels.
// _cornerMask IS the lever, and the window shadow follows it. Radius = the HUD art's own arc (qlhud: 6.5 pt, fitted):
// a tighter mask left a sliver inside the shape where the art is clear, so the backdrop showed there unshadowed - a
// white arc on every corner over a light window (kCorner, 4, did that).
@interface TPS_NSPopoverFrame_growbox : NSView @end
@implementation TPS_NSPopoverFrame_growbox
- (id)_cornerMask {
    NSImage *m = ZKOrig(id);
    static Class ql;
    if (!ql) ql = objc_getClass("QLPreviewBackgroundView");
    if (!m || !ql || ![self isKindOfClass:ql]) return m;
    static NSMutableDictionary<NSString *, NSImage *> *masks;
    if (!masks) masks = [NSMutableDictionary dictionary];
    NSString *key = NSStringFromSize(m.size);
    NSImage *sl = masks[key];
    if (!sl) {
        sl = [NSImage imageWithSize:m.size flipped:NO drawingHandler:^BOOL(NSRect r) {
            [NSColor.blackColor setFill];
            [[NSBezierPath bezierPathWithRoundedRect:r xRadius:kQLCorner yRadius:kQLCorner] fill];
            return YES;
        }];
        sl.capInsets = m.capInsets;
        sl.resizingMode = m.resizingMode;
        masks[key] = sl;
    }
    return sl;
}
@end

void growbox_install(void) {
    BOOL w = ZKSwizzle(TPS_NSWindow_growbox, NSWindow), f = objc_getClass("NSThemeFrame") && ZKSwizzle(TPS_NSThemeFrame_growbox, NSThemeFrame);
    BOOL s = ZKSwizzle(TPS_NSScrollView_growbox, NSScrollView);
    BOOL p = objc_getClass("NSPopoverFrame") && ZKSwizzle(TPS_NSPopoverFrame_growbox, NSPopoverFrame);
    FILE *log = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (log) { fprintf(log, "%ld install: growbox NSWindow %s NSThemeFrame %s scroll-corner %s ql-corner %s\n", (long)time(NULL), w ? "OK" : "FAILED", f ? "OK" : "FAILED", s ? "OK" : "FAILED", p ? "OK" : "FAILED"); fclose(log); }
}

void growbox_scrollers_install(void) {                                  // Quick Look's UI service: SL's scroller in remote previews (PDFs, panel + full screen)
    BOOL s = ZKSwizzle(TPS_NSScrollView_growbox, NSScrollView);
    NSLog(@"tpsgrowbox: QuickLookUIService scrollers %@", s ? @"OK" : @"FAILED");   // sandboxed: no /tmp log
}
