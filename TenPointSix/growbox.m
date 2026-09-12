#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "growbox.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL's grow box. The grip in the bottom-right corner is the only way to resize Finder's browser and Info
// windows (no edges, no outside margin), as in SL; the art is SL's (VM pixels).

static const CGFloat kGrip = 15;

static BOOL gb_ours(NSWindow *w) { return tb_kind(w) && (w.styleMask & NSWindowStyleMaskResizable); }
static CGFloat gb_margin(NSWindow *w) { return [tb_kind(w) isEqualToString:@"plain"] ? 1 : 4; }

// the grip's square in the frame view (bottom-left origin)
static BOOL gb_in_grip(NSWindow *w, NSPoint p) {
    NSRect f = w.contentView.superview.bounds;
    return NSPointInRect(p, NSMakeRect(NSMaxX(f) - kGrip, NSMinY(f), kGrip, kGrip));
}

@interface TPSGrowBox : NSView @end
@implementation TPSGrowBox
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)r {
    CGFloat m = gb_margin(self.window);
    NSRect art = self.isFlipped ? NSMakeRect(kGrip - m - 11, kGrip - m - 11, 11, 11) : NSMakeRect(kGrip - m - 11, m, 11, 11);
    [[TPSCarousel pixelArt:@"growbox"] drawInRect:art fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
                                   respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

// keep the grip on top of the window's content, in the corner
static void gb_place(NSWindow *w) {
    NSView *c = w.contentView;
    if (!c || !gb_ours(w)) return;
    TPSGrowBox *g = nil;
    for (NSView *v in c.subviews) if ([v isKindOfClass:TPSGrowBox.class]) g = (TPSGrowBox *)v;
    if (!g) {
        g = [[TPSGrowBox alloc] initWithFrame:NSZeroRect];
        g.autoresizingMask = NSViewMinXMargin | (c.isFlipped ? NSViewMinYMargin : NSViewMaxYMargin);
    }
    NSRect want = NSMakeRect(NSMaxX(c.bounds) - kGrip, c.isFlipped ? NSMaxY(c.bounds) - kGrip : NSMinY(c.bounds), kGrip, kGrip);
    if (!NSEqualRects(g.frame, want)) g.frame = want;
    if (c.subviews.lastObject != g) [c addSubview:g positioned:NSWindowAbove relativeTo:nil];
}

@interface TPS_NSWindow_growbox : NSWindow @end
@implementation TPS_NSWindow_growbox
- (long long)_resizeDirectionForMouseLocation:(NSPoint)p {
    if (!gb_ours(self)) return ZKOrig(long long, p);
    return gb_in_grip(self, p) ? 7 : -1;    // AppKit's directions: 7 = bottom-right corner, -1 = none
}
- (BOOL)_allowsExteriorResizing { return gb_ours(self) ? NO : ZKOrig(BOOL); }
- (BOOL)_shouldShowResizeCursor { return gb_ours(self) ? NO : ZKOrig(BOOL); }   // SL keeps the arrow over the grip
@end

@interface TPS_NSThemeFrame_growbox : NSView @end
@implementation TPS_NSThemeFrame_growbox
- (BOOL)_isInResizeRegion:(NSPoint)p { return gb_ours(self.window) ? gb_in_grip(self.window, p) : ZKOrig(BOOL, p); }
- (void)layout { ZKOrig(void); gb_place(self.window); }
@end

void growbox_install(void) {
    BOOL w = ZKSwizzle(TPS_NSWindow_growbox, NSWindow), f = objc_getClass("NSThemeFrame") && ZKSwizzle(TPS_NSThemeFrame_growbox, NSThemeFrame);
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: growbox NSWindow %s NSThemeFrame %s\n", (long)time(NULL), w ? "OK" : "FAILED", f ? "OK" : "FAILED"); fclose(log); }
}
