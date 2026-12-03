#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "tpsfinder.h"
#import <stdio.h>
#import <time.h>
const char *tps_file(const char *name);

static void tb_log(NSString *s) {
    FILE *f = fopen(tps_file("tenpointsix-debug.log"), "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}

static NSString *tb_app_kind(NSWindow *w) {
    if (!w || w.sheetParent) return nil;
    NSWindowStyleMask m = w.styleMask;
    if (!(m & NSWindowStyleMaskTitled) || (m & (NSWindowStyleMaskFullSizeContentView | NSWindowStyleMaskFullScreen | NSWindowStyleMaskUtilityWindow | NSWindowStyleMaskHUDWindow | NSWindowStyleMaskDocModalWindow))) return nil;
    if (w.titlebarAppearsTransparent || strstr(object_getClassName(w), ".ViewBridge.")) return nil;
    static Class ql;
    if (!ql) ql = objc_getClass("QLPreviewPanel");
    if (ql && [w isKindOfClass:ql]) return nil;
    return w.toolbar.isVisible ? @"app-toolbar" : @"app";
}
NSString *tb_kind(NSWindow *w) {
    static Class browser, info;
    if (!browser) { browser = objc_getClass("TBrowserWindow"); info = objc_getClass("TInfoWindow"); }
    if (browser && [w isKindOfClass:browser]) return @"unified";
    if (info && [w isKindOfClass:info]) return @"plain";
    if (iw_criteria_sheet(w)) return @"plain";
    return tb_app_kind(w);
}
BOOL tb_finder(NSWindow *w) { NSString *k = tb_kind(w); return [k isEqualToString:@"unified"] || [k isEqualToString:@"plain"]; }
static BOOL tb_sl_rows(NSWindow *w) {
    NSString *k = tb_kind(w);
    return k && ![k isEqualToString:@"app-toolbar"] && !iw_criteria_sheet(w);
}
static const CGFloat kTitleRow = 22, kToolbarRow = 32, kLightsTop = 4, kLightsX = 8, kLightsPitch = 21;

static BOOL tb_hover(NSView *button) {
    for (NSView *v = button.superview; v; v = v.superview)
        if ([v respondsToSelector:@selector(_mouseInGroup:)]) return ((BOOL (*)(id, SEL, id))objc_msgSend)(v, @selector(_mouseInGroup:), button);
    return NO;
}

static BOOL tb_key_look(NSWindow *w) {
    SEL fw = NSSelectorFromString(@"_windowForToolbar"), sk = NSSelectorFromString(@"_sharesParentKeyState");
    Class fs = objc_getClass("NSToolbarFullScreenWindow");
    if (fs && [w isKindOfClass:fs] && [w respondsToSelector:fw]) w = ((id (*)(id, SEL))objc_msgSend)(w, fw);
    if (!w) return NO;
    if (w.isKeyWindow || (w.attachedSheet && tb_key_look(w.attachedSheet))) return YES;
    for (NSWindow *c in w.childWindows) if ([c respondsToSelector:sk] && ((BOOL (*)(id, SEL))objc_msgSend)(c, sk) && tb_key_look(c)) return YES;
    return NO;
}

static NSString *tb_art(NSButtonCell *cell, NSView *view) {
    long long b = ((long long (*)(id, SEL))objc_msgSend)(cell, @selector(buttonID));
    NSString *kind = b == 25 ? @"close" : b == 26 ? @"minimize" : b == 27 ? @"zoom" : nil;
    if (!kind) return nil;
    if (b == 25 && [cell respondsToSelector:@selector(isEdited)] && ((BOOL (*)(id, SEL))objc_msgSend)(cell, @selector(isEdited)))
        kind = @"closedirty";
    NSWindow *w = view.window;
    BOOL live = cell.isEnabled || (b == 25 && iw_criteria_sheet(w.attachedSheet));
    NSString *state = !live ? @"disabled" : cell.isHighlighted ? @"pressed" : tb_hover(view) ? @"rollover"
                    : NSApp.isActive && tb_key_look(w) ? @"active" : @"inactive";
    return [NSString stringWithFormat:@"tl-%@-%@", kind, state];
}

@interface TPS__NSThemeWidgetCell : NSButtonCell @end
@implementation TPS__NSThemeWidgetCell
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return tb_art(self, v) ? NO : ZKOrig(BOOL, v); }
- (BOOL)_needRedrawOnWindowChangedKeyState { return YES; }
- (int)_vibrancyBlendModeForControlView:(NSView *)v { return tb_art(self, v) ? 0 : ZKOrig(int, v); }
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
    if (b < 25 || b > 27 || !bar || !tb_sl_rows(w.window)) return p;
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
- (double)customTitlebarHeight { return tb_sl_rows(self.window) ? kTitleRow : ZKOrig(double); }
- (BOOL)_hasCustomTitlebarHeight { return tb_sl_rows(self.window) ? YES : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    if (tb_sl_rows(self.window) && [self respondsToSelector:@selector(setCustomTitlebarHeight:)])
        ((void (*)(id, SEL, double))objc_msgSend)(self, @selector(setCustomTitlebarHeight:), kTitleRow);
}
- (NSRect)_calculateToolbarFrameAndUpdateSize:(BOOL)u {
    NSRect r = ZKOrig(NSRect, u);
    if ([tb_kind(self.window) isEqualToString:@"unified"] && NSHeight(r) > 0 && NSHeight(r) != kToolbarRow) { r.origin.y += NSHeight(r) - kToolbarRow; r.size.height = kToolbarRow; }
    return r;
}
@end

static void tb_title(NSView *bar);
@interface TPSTitlebarBackground : NSView @end
@implementation TPSTitlebarBackground
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {
    NSArray *names = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    for (NSString *n in names) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window) for (NSString *n in names) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowStateChanged:) name:n object:self.window];
}
- (void)windowStateChanged:(NSNotification *)n { self.needsDisplay = YES; tb_title(self.superview); }
- (void)drawRect:(NSRect)r {
    NSString *k = tb_kind(self.window), *kind = [k isEqualToString:@"unified"] || [k isEqualToString:@"app-toolbar"] ? @"unified" : @"plain";
    BOOL active = NSApp.isActive && (self.window.isMainWindow || self.window.isKeyWindow);
    NSImage *img = [TPSCarousel pixelArt:[NSString stringWithFormat:@"titlebar-%@-%@", kind, active ? @"active" : @"inactive"]];
    [img drawInRect:self.bounds fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES
              hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

static NSColor *tb_title_ink(NSWindow *w) {
    return NSApp.isActive && (w.isMainWindow || w.isKeyWindow) ? NSColor.blackColor : [NSColor colorWithWhite:0 alpha:0.59];
}
static NSTextField *tb_title_field(NSView *bar) {
    for (NSView *v in bar.subviews) if ([v isKindOfClass:objc_getClass("TPSTitleField")]) return (NSTextField *)v;
    return nil;
}
static NSView *tb_doc(NSView *bar) {
    for (NSView *v in bar.subviews) if ([NSStringFromClass(v.class) isEqualToString:@"NSThemeDocumentButton"] && !v.hidden) return v;
    return nil;
}
static CGFloat tb_title_pad(NSTextField *t, CGFloat width) {
    return t.alignment == NSTextAlignmentCenter ? floor((width - ceil([t.attributedStringValue size].width)) / 2) : 2;
}
static CGFloat tb_title_room(NSTextField *t, CGFloat *lo) {
    NSView *bar = t.superview, *doc = tb_doc(bar);
    *lo = kLightsX + 2 * kLightsPitch + 14 + 10;
    CGFloat hi = NSWidth(bar.bounds) - ([tb_kind(t.window) isEqualToString:@"unified"] ? 30 : 11);
    return MAX(0, hi - *lo - (doc ? NSWidth(doc.frame) + 4 : 0));
}
static NSPoint tb_title_origin(NSTextField *t, NSPoint p, NSSize sz) {
    NSView *bar = t.superview, *doc = bar ? tb_doc(bar) : nil;
    if (!bar || !tb_sl_rows(t.window) || !t.font) return p;
    CGFloat lo, room = tb_title_room(t, &lo);
    CGFloat text = MIN(ceil([t.attributedStringValue size].width), room), dw = doc ? NSWidth(doc.frame) + 4 : 0;
    CGFloat x = MAX(lo, round((NSWidth(bar.bounds) - dw - text) / 2));
    CGFloat top = round(2 * (6 - (t.font.ascender - t.font.capHeight) - 0.5)) / 2;
    return NSMakePoint(x + dw - tb_title_pad(t, sz.width), bar.isFlipped ? top : NSHeight(bar.bounds) - top - sz.height);
}
static NSPoint tb_doc_origin(NSView *doc, NSPoint p, NSSize sz) {
    NSTextField *t = doc.superview ? tb_title_field(doc.superview) : nil;
    if (!t) return p;
    return NSMakePoint(NSMinX(t.frame) + tb_title_pad(t, NSWidth(t.frame)) - 4 - sz.width, round(NSMidY(t.frame) - sz.height / 2));
}
@interface TPS_NSThemeDocumentButton : NSButton @end
@implementation TPS_NSThemeDocumentButton
- (void)setFrameOrigin:(NSPoint)p { ZKOrig(void, tb_doc_origin(self, p, self.frame.size)); }
- (void)setFrame:(NSRect)f { f.origin = tb_doc_origin(self, f.origin, f.size); ZKOrig(void, f); }
@end
@interface TPSTitleField : NSTextField @end
@implementation TPSTitleField
- (void)tps_follow { NSView *doc = self.superview ? tb_doc(self.superview) : nil; if (doc) [doc setFrameOrigin:doc.frame.origin]; }
- (NSSize)tps_size {
    if (!self.font) return self.frame.size;
    CGFloat w = ceil([self.cell cellSizeForBounds:NSMakeRect(0, 0, CGFLOAT_MAX, CGFLOAT_MAX)].width), lo;
    if (self.superview && tb_kind(self.window)) w = MIN(w, tb_title_room(self, &lo) + 4);
    return NSMakeSize(w, ceil(self.font.ascender - self.font.descender) + 1);
}
- (void)setFrameSize:(NSSize)sz { [super setFrameSize:[self tps_size]]; }
- (void)setFrameOrigin:(NSPoint)p { [super setFrameOrigin:tb_title_origin(self, p, self.frame.size)]; [self tps_follow]; }
- (void)setFrame:(NSRect)f { f.size = [self tps_size]; f.origin = tb_title_origin(self, f.origin, f.size); [super setFrame:f]; [self tps_follow]; }
- (void)setTextColor:(NSColor *)c { [super setTextColor:tb_title_ink(self.window)]; }
- (void)viewWillDraw { [super viewWillDraw]; NSColor *ink = tb_title_ink(self.window); if (![self.textColor isEqual:ink]) [super setTextColor:ink]; }
@end
static void tb_title(NSView *bar) {
    NSWindow *w = bar.window;
    if (!tb_kind(w) || !w.title.length) return;
    NSTextField *t = nil;
    for (NSView *v in bar.subviews) if ([v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue isEqualToString:w.title]) t = (NSTextField *)v;
    if (!t) return;
    if (t.class == NSTextField.class) object_setClass(t, TPSTitleField.class);
    NSAppearance *aqua = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    if (![t.appearance.name isEqualToString:aqua.name]) t.appearance = aqua;
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:13];
    if (f && ![t.font isEqual:f]) t.font = f;
    if (t.cell.lineBreakMode != NSLineBreakByTruncatingTail) t.cell.lineBreakMode = NSLineBreakByTruncatingTail;
    t.textColor = nil;
    if (!t.shadow || t.shadow.shadowOffset.height != -1) {
        NSShadow *sh = [NSShadow new]; sh.shadowOffset = NSMakeSize(0, -1); sh.shadowBlurRadius = 0; sh.shadowColor = [NSColor colorWithWhite:1 alpha:0.4];
        t.shadow = sh;
    }
    [t setFrameSize:t.frame.size];
    [t setFrameOrigin:t.frame.origin];
}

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
- (void)layout { ZKOrig(void); tb_background(self); tb_title(self); }
@end

@interface TPS_NSSheetEffectDimmingView : NSView @end
@implementation TPS_NSSheetEffectDimmingView
- (void)viewDidMoveToWindow { ZKOrig(void); if (tb_kind(self.window) || ss_save_sheet(self.window)) self.hidden = YES; }
- (void)setHidden:(BOOL)h { ZKOrig(void, h || tb_kind(self.window) != nil || ss_save_sheet(self.window)); }
@end

void titlebar_install(void) {
    struct { const char *name; BOOL ok; } r[7] = {
        {"NSSheetEffectDimmingView", objc_getClass("NSSheetEffectDimmingView") && ZKSwizzle(TPS_NSSheetEffectDimmingView, NSSheetEffectDimmingView)},
        {"NSThemeDocumentButton", objc_getClass("NSThemeDocumentButton") && ZKSwizzle(TPS_NSThemeDocumentButton, NSThemeDocumentButton)},
        {"_NSThemeWidgetCell", objc_getClass("_NSThemeWidgetCell") && ZKSwizzle(TPS__NSThemeWidgetCell, _NSThemeWidgetCell)},
        {"_NSThemeWidget", objc_getClass("_NSThemeWidget") && ZKSwizzle(TPS__NSThemeWidget, _NSThemeWidget)},
        {"TBrowserWindow", objc_getClass("TBrowserWindow") && ZKSwizzle(TPS_TBrowserWindow, TBrowserWindow)},
        {"NSThemeFrame", objc_getClass("NSThemeFrame") && ZKSwizzle(TPS_NSThemeFrame, NSThemeFrame)},
        {"NSTitlebarView", objc_getClass("NSTitlebarView") && ZKSwizzle(TPS_NSTitlebarView, NSTitlebarView)}};
    NSMutableString *m = [NSMutableString stringWithString:@"install: titlebar"];
    for (int i = 0; i < 7; i++) [m appendFormat:@" %s %@", r[i].name, r[i].ok ? @"OK" : @"FAILED"];
    tb_log(m);
}
