#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import <stdio.h>
#import <time.h>

static void tb_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

NSString *tb_kind(NSWindow *w) {
    static Class browser, info;
    if (!browser) { browser = objc_getClass("TBrowserWindow"); info = objc_getClass("TInfoWindow"); }
    if (browser && [w isKindOfClass:browser]) return @"unified";
    if (info && [w isKindOfClass:info]) return @"plain";
    return nil;
}
static const CGFloat kTitleRow = 22, kToolbarRow = 32, kLightsTop = 4, kLightsX = 7, kLightsPitch = 21;

static BOOL tb_hover(NSView *button) {
    for (NSView *v = button.superview; v; v = v.superview)
        if ([v respondsToSelector:@selector(_mouseInGroup:)]) return ((BOOL (*)(id, SEL, id))objc_msgSend)(v, @selector(_mouseInGroup:), button);
    return NO;
}

static NSString *tb_art(NSButtonCell *cell, NSView *view) {
    long long b = ((long long (*)(id, SEL))objc_msgSend)(cell, @selector(buttonID));
    NSString *kind = b == 25 ? @"close" : b == 26 ? @"minimize" : b == 27 ? @"zoom" : nil;
    if (!kind) return nil;
    if (b == 25 && [cell respondsToSelector:@selector(isEdited)] && ((BOOL (*)(id, SEL))objc_msgSend)(cell, @selector(isEdited)))
        kind = @"closedirty";
    NSWindow *w = view.window;
    BOOL appActive = NSApp.isActive;
    NSString *state = !cell.isEnabled ? @"disabled" : cell.isHighlighted ? @"pressed" : tb_hover(view) ? @"rollover"
                    : appActive && w.isKeyWindow ? @"active" : appActive && w.isMainWindow ? @"activenokey" : @"inactive";
    return [NSString stringWithFormat:@"tl-%@-%@", kind, state];
}

@interface TPS__NSThemeWidgetCell : NSButtonCell @end
@implementation TPS__NSThemeWidgetCell
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return tb_art(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return YES; }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    NSString *art = tb_art(self, v);
    NSImage *img = art ? [TPSCarousel pixelArt:art] : nil;
    if (!img) return ZKOrig(void, f, v);
    [img drawInRect:NSMakeRect(NSMinX(f), NSMinY(f), 14, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
     respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

static NSPoint tb_light_origin(NSButton *w, NSPoint p) {
    long long b = [w.cell respondsToSelector:@selector(buttonID)] ? ((long long (*)(id, SEL))objc_msgSend)(w.cell, @selector(buttonID)) : 0;
    NSView *bar = w.superview;
    if (b < 25 || b > 27 || !bar || !tb_kind(w.window)) return p;
    return NSMakePoint(kLightsX + kLightsPitch * (b - 25), bar.isFlipped ? kLightsTop : NSHeight(bar.bounds) - kLightsTop - 16);
}
@interface TPS__NSThemeWidget : NSButton @end
@implementation TPS__NSThemeWidget
- (void)setFrameOrigin:(NSPoint)p { ZKOrig(void, tb_light_origin(self, p)); }
- (void)setFrameOrigin:(NSPoint)p ignoreRentry:(BOOL)i { ZKOrig(void, tb_light_origin(self, p), i); }
@end

@interface TPS_TBrowserWindow : NSWindow @end
@implementation TPS_TBrowserWindow
- (void)setToolbarStyle:(NSWindowToolbarStyle)s { ZKOrig(void, NSWindowToolbarStyleExpanded); }
- (NSWindowToolbarStyle)toolbarStyle { return NSWindowToolbarStyleExpanded; }
- (void)setToolbar:(NSToolbar *)t { ZKOrig(void, t); [self setToolbarStyle:NSWindowToolbarStyleExpanded]; }
@end

@interface TPS_NSThemeFrame : NSView @end
@implementation TPS_NSThemeFrame
- (double)customTitlebarHeight { return tb_kind(self.window) ? kTitleRow : ZKOrig(double); }
- (BOOL)_hasCustomTitlebarHeight { return tb_kind(self.window) ? YES : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (tb_kind(self.window) && [self respondsToSelector:@selector(setCustomTitlebarHeight:)])
        ((void (*)(id, SEL, double))objc_msgSend)(self, @selector(setCustomTitlebarHeight:), kTitleRow);
}
- (NSRect)_calculateToolbarFrameAndUpdateSize:(BOOL)u {
    NSRect r = ZKOrig(NSRect, u);
    if ([tb_kind(self.window) isEqualToString:@"unified"] && NSHeight(r) > 0 && NSHeight(r) != kToolbarRow) { r.origin.y += NSHeight(r) - kToolbarRow; r.size.height = kToolbarRow; }
    return r;
}
@end

@interface TPSTitlebarBackground : NSView @end
@implementation TPSTitlebarBackground
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {
    NSArray *names = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    for (NSString *n in names) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window) for (NSString *n in names) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowStateChanged:) name:n object:self.window];
}
- (void)windowStateChanged:(NSNotification *)n { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    NSString *kind = tb_kind(self.window);
    BOOL active = NSApp.isActive && (self.window.isMainWindow || self.window.isKeyWindow);
    NSImage *img = [TPSCarousel pixelArt:[NSString stringWithFormat:@"titlebar-%@-%@", kind, active ? @"active" : @"inactive"]];
    [img drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES
              hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

static void tb_background(NSView *bar) {
    if (!tb_kind(bar.window)) return;
    TPSTitlebarBackground *bg = nil;
    for (NSView *v in bar.subviews) {
        if ([v isKindOfClass:TPSTitlebarBackground.class]) bg = (TPSTitlebarBackground *)v;
        else if ([v isKindOfClass:NSVisualEffectView.class]) v.hidden = YES;
    }
    if (!bg) {
        bg = [[TPSTitlebarBackground alloc] initWithFrame:bar.bounds];
        bg.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [bar addSubview:bg positioned:NSWindowBelow relativeTo:nil];
    }
    if (!NSEqualRects(bg.frame, bar.bounds)) bg.frame = bar.bounds;
    for (NSView *v in bar.superview.subviews)
        if ([NSStringFromClass(v.class) isEqualToString:@"_NSTitlebarDecorationView"]) v.hidden = YES;
}
@interface TPS_NSTitlebarView : NSView @end
@implementation TPS_NSTitlebarView
- (void)layout { ZKOrig(void); tb_background(self); }
@end

void titlebar_install(void) {
    struct { const char *name; BOOL ok; } r[5] = {
        {"_NSThemeWidgetCell", objc_getClass("_NSThemeWidgetCell") && ZKSwizzle(TPS__NSThemeWidgetCell, _NSThemeWidgetCell)},
        {"_NSThemeWidget", objc_getClass("_NSThemeWidget") && ZKSwizzle(TPS__NSThemeWidget, _NSThemeWidget)},
        {"TBrowserWindow", objc_getClass("TBrowserWindow") && ZKSwizzle(TPS_TBrowserWindow, TBrowserWindow)},
        {"NSThemeFrame", objc_getClass("NSThemeFrame") && ZKSwizzle(TPS_NSThemeFrame, NSThemeFrame)},
        {"NSTitlebarView", objc_getClass("NSTitlebarView") && ZKSwizzle(TPS_NSTitlebarView, NSTitlebarView)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: titlebar"];
    for (int i = 0; i < 5; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    tb_log(m);
}
