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

// which windows: Finder's browser (title row + toolbar row) and Info windows (plain titlebar); in every app, titled windows
// that keep AppKit's titlebar - "app" (no toolbar: SL's 22-pt bar) and "app-toolbar" (SL's gradient, Sequoia's geometry).
// Windows drawing their own titlebar (full-size content, transparent bar), utility/HUD panels, sheets and Quick Look: untouched.
// So are ViewBridge's remote-view hosts: our 22-pt row breaks AppKit's frame/content round trip, which ViewBridge asserts on
// (Touch ID prompts never appear).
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
    if (iw_criteria_sheet(w)) return @"plain";   // tb_app_kind refuses every sheet (sheetParent + DocModal), but this one is ours: SL's 4-pt top arc, square below, and the grow box
    return tb_app_kind(w);
}
BOOL tb_finder(NSWindow *w) { NSString *k = tb_kind(w); return [k isEqualToString:@"unified"] || [k isEqualToString:@"plain"]; }
static BOOL tb_sl_rows(NSWindow *w) {               // SL's 22-pt title row + lights; a sheet has neither (the Other… sheet is "plain" only for its corners and grow box)
    NSString *k = tb_kind(w);
    return k && ![k isEqualToString:@"app-toolbar"] && !iw_criteria_sheet(w);
}
static const CGFloat kTitleRow = 22, kToolbarRow = 32, kLightsTop = 4, kLightsX = 8, kLightsPitch = 21;   // x: SL -[NSThemeFrame _minXTitlebarWidgetInset] = 8.0

// AppKit's own hover for the button group (SL shows ×/−/+ on all three while the pointer is over any)
static BOOL tb_hover(NSView *button) {
    for (NSView *v = button.superview; v; v = v.superview)
        if ([v respondsToSelector:@selector(_mouseInGroup:)]) return ((BOOL (*)(id, SEL, id))objc_msgSend)(v, @selector(_mouseInGroup:), button);
    return NO;
}

// SL's -[NSWindow _hasKeyAppearance]: key, or its sheet is; a main window under a key panel is not (sl-vm-ql-open)
static BOOL tb_key_look(NSWindow *w) {                              // full screen: the toolbar window stands for its owner; child windows that share key state count
    SEL fw = NSSelectorFromString(@"_windowForToolbar"), sk = NSSelectorFromString(@"_sharesParentKeyState");
    Class fs = objc_getClass("NSToolbarFullScreenWindow");
    if (fs && [w isKindOfClass:fs] && [w respondsToSelector:fw]) w = ((id (*)(id, SEL))objc_msgSend)(w, fw);
    if (!w) return NO;
    if (w.isKeyWindow || (w.attachedSheet && tb_key_look(w.attachedSheet))) return YES;
    for (NSWindow *c in w.childWindows) if ([c respondsToSelector:sk] && ((BOOL (*)(id, SEL))objc_msgSend)(c, sk) && tb_key_look(c)) return YES;
    return NO;
}

// SL's -[_NSThemeWidgetCell coreUIState]: disabled, pressed, rollover, else active/inactive by key look (no "main" state)
static NSString *tb_art(NSButtonCell *cell, NSView *view) {
    long long b = ((long long (*)(id, SEL))objc_msgSend)(cell, @selector(buttonID));      // CoreUI widget ids: 25 close, 26 minimize, 27 zoom
    NSString *kind = b == 25 ? @"close" : b == 26 ? @"minimize" : b == 27 ? @"zoom" : nil;
    if (!kind) return nil;
    if (b == 25 && [cell respondsToSelector:@selector(isEdited)] && ((BOOL (*)(id, SEL))objc_msgSend)(cell, @selector(isEdited)))
        kind = @"closedirty";
    NSWindow *w = view.window;
    BOOL live = cell.isEnabled || (b == 25 && iw_criteria_sheet(w.attachedSheet));       // SL Finder kept close live under its Other… sheet
    NSString *state = !live ? @"disabled" : cell.isHighlighted ? @"pressed" : tb_hover(view) ? @"rollover"
                    : NSApp.isActive && tb_key_look(w) ? @"active" : @"inactive";
    return [NSString stringWithFormat:@"tl-%@-%@", kind, state];
}

@interface TPS__NSThemeWidgetCell : NSButtonCell @end
@implementation TPS__NSThemeWidgetCell
- (BOOL)wantsUpdateLayerInView:(NSView *)v { return tb_art(self, v) ? NO : ZKOrig(BOOL, v); }   // draw, so the art is ours
- (BOOL)_needRedrawOnWindowChangedKeyState { return YES; }
- (int)_vibrancyBlendModeForControlView:(NSView *)v { return tb_art(self, v) ? 0 : ZKOrig(int, v); }   // AppKit's plus-darker (26) darkened the art
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    NSString *art = tb_art(self, v);
    NSImage *img = art ? [TPSCarousel pixelArt:art] : nil;
    if (!img) return ZKOrig(void, f, v);
    [img drawInRect:NSMakeRect(NSMinX(f), NSMinY(f), 14, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1
     respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
@end

// the lights at SL's spots: x 8 / 29 / 50, 4 pt under the top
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

// the browser window: Sequoia's expanded toolbar style is SL's structure (title row above the toolbar row)
@interface TPS_TBrowserWindow : NSWindow @end
@implementation TPS_TBrowserWindow
- (void)setToolbarStyle:(NSWindowToolbarStyle)s { ZKOrig(void, NSWindowToolbarStyleExpanded); }
- (NSWindowToolbarStyle)toolbarStyle { return NSWindowToolbarStyleExpanded; }
- (void)setToolbar:(NSToolbar *)t { ZKOrig(void, t); [self setToolbarStyle:NSWindowToolbarStyleExpanded]; }
@end

// the frame: SL's 22-pt title row, and (browser) the toolbar row trimmed to SL's 32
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
    if ([tb_kind(self.window) isEqualToString:@"unified"] && NSHeight(r) > 0 && NSHeight(r) != kToolbarRow) { r.origin.y += NSHeight(r) - kToolbarRow; r.size.height = kToolbarRow; }   // SL's 32, whatever Sequoia picked (Finder: 29)
    return r;
}
@end

// SL's titlebar background: its 1-px gradient column (highlight, gradient, bottom line) across, under the lights,
// title and toolbar; Sequoia's material and separator put away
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

// SL's engraved title: Lucida 13, black (59% when the window's behind), a white 0.4 emboss a point under; the proxy icon,
// 5 pt, then the text, centred as one across the window, caps 6 under its top
static NSColor *tb_title_ink(NSWindow *w) {
    return NSApp.isActive && (w.isMainWindow || w.isKeyWindow) ? NSColor.blackColor : [NSColor colorWithWhite:0 alpha:0.59];
}
// where SL puts the title (AppKit re-places it and the proxy icon after layout, so their own origin setters do): the icon,
// 4 pt to the text's origin, the text - centred as one, caps 6 under the window's top (half-point top: baseline snapping)
static NSTextField *tb_title_field(NSView *bar) {
    for (NSView *v in bar.subviews) if ([v isKindOfClass:objc_getClass("TPSTitleField")]) return (NSTextField *)v;
    return nil;
}
static NSView *tb_doc(NSView *bar) {
    for (NSView *v in bar.subviews) if ([NSStringFromClass(v.class) isEqualToString:@"NSThemeDocumentButton"] && !v.hidden) return v;
    return nil;
}
static CGFloat tb_title_pad(NSTextField *t, CGFloat width) {          // where the text starts in the field: its 2-pt inset, or centred
    return t.alignment == NSTextAlignmentCenter ? floor((width - ceil([t.attributedStringValue size].width)) / 2) : 2;
}
// room for icon + text: from 10 after the zoom button (74) to 11 before the edge (30 in a browser: its toolbar button); a longer
// title starts there and truncates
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
@interface TPSTitleField : NSTextField @end             // the window's own title field: SL's colour and spot always
@implementation TPSTitleField
- (void)tps_follow { NSView *doc = self.superview ? tb_doc(self.superview) : nil; if (doc) [doc setFrameOrigin:doc.frame.origin]; }   // the icon follows the text
// SL's size too: AppKit re-sizes the title for its own font when the window's key state changes (Quick Look opening) → "Plug…"
- (NSSize)tps_size {                                         // the label cell's own fit (its insets), at SL's line height, within the room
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
    if (![t.appearance.name isEqualToString:aqua.name]) t.appearance = aqua;               // the titlebar's vibrancy would blend SL's ink
    NSFont *f = [NSFont fontWithName:@"LucidaGrande" size:13];
    if (f && ![t.font isEqual:f]) t.font = f;
    if (t.cell.lineBreakMode != NSLineBreakByTruncatingTail) t.cell.lineBreakMode = NSLineBreakByTruncatingTail;
    t.textColor = nil;                                                                      // TPSTitleField puts SL's ink in
    if (!t.shadow || t.shadow.shadowOffset.height != -1) {
        NSShadow *sh = [NSShadow new]; sh.shadowOffset = NSMakeSize(0, -1); sh.shadowBlurRadius = 0; sh.shadowColor = [NSColor colorWithWhite:1 alpha:0.4];
        t.shadow = sh;
    }
    [t setFrameSize:t.frame.size];                                                          // TPSTitleField sizes it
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

// SL dimmed nothing under a sheet (sl-vm-searchbar-other-sheet, sl-vm-savesheet-a): Sequoia's veil over the window and its lights goes
@interface TPS_NSSheetEffectDimmingView : NSView @end
@implementation TPS_NSSheetEffectDimmingView
- (void)viewDidMoveToWindow { ZKOrig(void); if (tb_kind(self.window) || ss_save_sheet(self.window)) self.hidden = YES; }   // and Finder's Save Search panel under its Other… sheet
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
