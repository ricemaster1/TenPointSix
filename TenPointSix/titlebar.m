#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL window chrome (Finder's windows) — traffic lights first. Art: SL's CoreUI ArtFile titlebarcontrols.

static void tb_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

// AppKit's own hover for the button group (SL shows ×/−/+ on all three while the pointer is over any)
static BOOL tb_hover(NSView *button) {
    for (NSView *v = button.superview; v; v = v.superview)
        if ([v respondsToSelector:@selector(_mouseInGroup:)]) return ((BOOL (*)(id, SEL, id))objc_msgSend)(v, @selector(_mouseInGroup:), button);
    return NO;
}

static NSString *tb_art(NSButtonCell *cell, NSView *view) {
    long long b = ((long long (*)(id, SEL))objc_msgSend)(cell, @selector(buttonID));      // CoreUI widget ids: 25 close, 26 minimize, 27 zoom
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
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return tb_art(self, v) ? NO : ZKOrig(BOOL, v); }   // draw, so the art is ours
- (BOOL)_needRedrawOnWindowChangedKeyState { return YES; }
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    NSString *art = tb_art(self, v);
    NSImage *img = art ? [TPSCarousel pixelArt:art] : nil;
    if (!img) return ZKOrig(void, f, v);
    [img drawInRect:NSMakeRect(NSMinX(f), NSMinY(f), 14, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
     respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

void titlebar_install(void) {
    BOOL ok = objc_getClass("_NSThemeWidgetCell") && ZKSwizzle(TPS__NSThemeWidgetCell, _NSThemeWidgetCell);
    tb_log([NSString stringWithFormat:@"install: titlebar traffic lights %@", ok ? @"OK" : @"FAILED"]);
}
