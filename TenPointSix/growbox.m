#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "growbox.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL's grow box. The grip in the bottom-right corner is the only way to resize a window (Finder's and every
// app's titled ones: no edges, no outside margin), as in SL; the art is SL's (VM pixels). Every app's scroll views get SL's scroll bar.

static const CGFloat kGrip = 15;

static BOOL gb_ours(NSWindow *w) { return tb_kind(w) && (w.styleMask & NSWindowStyleMaskResizable); }
static BOOL gb_grip_only(NSWindow *w) {                    // ours, and Quick Look's panel (SL's HUD resizes by its grip alone)
    static Class ql;
    if (!ql) ql = objc_getClass("QLPreviewPanel");
    return gb_ours(w) || (ql && [w isKindOfClass:ql] && !(w.styleMask & NSWindowStyleMaskFullScreen));
}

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
// no bottom bar: the corner's scroll view leaves SL's box free — a lone scroller stops 15 short of the corner
@interface TPS_NSScrollView_growbox : NSScrollView @end
// any app's window: SL's scroll bar in place of AppKit's stock one. Adopt unless it's ours. The gate can't read
// sv.window at tile time (a scroll view tiles BEFORE it's in a window, so sv.window is nil and the gate always
// failed — that's why no app got the bar). Adopt on the swap; the window-kind check happens at draw/place time.
static void gb_adopt(NSScrollView *sv) {
    static Class sl;
    if (!sl) sl = NSClassFromString(@"_TtC11TenPointSix17TPSLegacyScroller");
    if (!sl) return;
    NSScroller *v = sv.verticalScroller, *h = sv.horizontalScroller;
    if ([v isKindOfClass:sl] || [h isKindOfClass:sl]) return;      // already SL's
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
- (id)_cornerMask {                                   // SL's windows: rounded on top, square at the bottom (the grip sits in the corner)
    NSImage *m = ZKOrig(id);
    if (!m || !tb_kind(self.window)) return m;
    static NSMutableDictionary<NSString *, NSImage *> *masks;                            // by size: AppKit hands out a fresh mask per frame (an association on it never hit, only leaked)
    if (!masks) masks = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@ %lu", NSStringFromSize(m.size), (unsigned long)self.window.styleMask];
    NSImage *sq = masks[key];
    if (!sq) {
        sq = [NSImage imageWithSize:m.size flipped:NO drawingHandler:^BOOL(NSRect r) {
            [m drawInRect:r];
            [NSColor.blackColor setFill];
            NSRectFill(NSMakeRect(0, 0, NSWidth(r), floor(NSHeight(r) / 2)));
            return YES;
        }];
        sq.capInsets = m.capInsets;
        sq.resizingMode = m.resizingMode;
        masks[key] = sq;
    }
    return sq;
}
- (BOOL)_isInResizeRegion:(NSPoint)p { return gb_ours(self.window) ? gb_in_grip(self.window, p) : ZKOrig(BOOL, p); }
- (void)layout { ZKOrig(void); gb_place(self.window); }
@end

void growbox_install(void) {
    BOOL w = ZKSwizzle(TPS_NSWindow_growbox, NSWindow), f = objc_getClass("NSThemeFrame") && ZKSwizzle(TPS_NSThemeFrame_growbox, NSThemeFrame);
    BOOL s = ZKSwizzle(TPS_NSScrollView_growbox, NSScrollView);
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: growbox NSWindow %s NSThemeFrame %s scroll-corner %s\n", (long)time(NULL), w ? "OK" : "FAILED", f ? "OK" : "FAILED", s ? "OK" : "FAILED"); fclose(log); }
}
