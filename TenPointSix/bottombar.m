#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "infowindow.h"
#import "bottombar.h"
#import "growbox.h"
#import <stdio.h>
#import <time.h>

// TenPointSix: SL's path bar and status bar in Finder's browser windows (VM pixels). Path bar: a 1-px line over the
// source list's tint (#dee4ea key, #ededed otherwise), 16-pt icons, Lucida names, SL's ▸, middle names sharing the room
// and fading out when it runs short. Status bar: SL's gradient under a 1-px line, Lucida text embossed, centred.

static id bb_kv(id o, NSString *k) { @try { return [o valueForKey:k]; } @catch (__unused NSException *e) { return nil; } }   // Finder's ivars, if still there
static BOOL bb_ours(NSWindow *w) { return [tb_kind(w) isEqualToString:@"unified"]; }
static BOOL bb_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }
static NSFont *bb_font(void) { return [NSFont fontWithName:@"LucidaGrande" size:11]; }

// a bar's background: SL's 1-px column art across, its last row below if the bar runs taller
@interface TPSBarBackground : NSView
@property (copy) NSString *art;
@end
@implementation TPSBarBackground
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)viewDidMoveToWindow {
    NSArray *names = @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification];
    for (NSString *n in names) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSApplicationDidResignActiveNotification object:nil];
    if (!self.window) return;
    for (NSString *n in names) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stateChanged) name:n object:self.window];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stateChanged) name:NSApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(stateChanged) name:NSApplicationDidResignActiveNotification object:nil];
}
- (void)stateChanged {
    self.needsDisplay = YES;
    for (NSView *v in self.superview.subviews) if (v != self) [v setNeedsDisplay:YES];
    [[NSNotificationCenter defaultCenter] postNotificationName:@"TPSBarStateChanged" object:self];
}
- (void)drawRect:(NSRect)r {
    NSImage *img = [TPSCarousel pixelArt:[NSString stringWithFormat:@"%@-%@", self.art, bb_active(self.window) ? @"active" : @"inactive"]];
    if (!img) return;
    CGFloat h = img.size.height, W = NSWidth(self.bounds);
    NSDictionary *hints = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    [img drawInRect:NSMakeRect(0, 0, W, h) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:hints];
    if (NSHeight(self.bounds) > h)
        [img drawInRect:NSMakeRect(0, h, W, NSHeight(self.bounds) - h) fromRect:NSMakeRect(0, 0, 1, 1) operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:hints];
    NSView *c = self.window.contentView;                  // the window's bottom bar carries SL's grip, 4 in from the corner
    NSRect f = [self convertRect:self.bounds toView:nil], cb = [c convertRect:c.bounds toView:nil];
    if (c && NSMaxX(f) >= NSMaxX(cb) - 1 && NSMinY(f) <= NSMinY(cb) + 1)
        [[TPSCarousel pixelArt:@"growbox"] drawInRect:NSMakeRect(W - 4 - 11, NSHeight(self.bounds) - 4 - 11, 11, 11) fromRect:NSZeroRect
                                           operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:hints];
}
@end

static TPSBarBackground *bb_background(NSView *host, NSString *art) {
    TPSBarBackground *bg = nil;
    for (NSView *v in host.subviews) if ([v isKindOfClass:TPSBarBackground.class]) bg = (TPSBarBackground *)v;
    if (!bg) {
        bg = [[TPSBarBackground alloc] initWithFrame:host.bounds];
        bg.art = art;
        bg.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        [host addSubview:bg positioned:NSWindowBelow relativeTo:nil];
    }
    if (!NSEqualRects(bg.frame, host.bounds)) bg.frame = host.bounds;
    return bg;
}

// ---- status bar ----

static const CGFloat kStatusBarHeight = 24, kStatusBarTopHeight = 20, kPathBarHeight = 23;
static char kDumpedKey;

static void bb_status_text(NSTextField *t) {
    if (!t) return;
    BOOL active = bb_active(t.window);
    NSShadow *emboss = [NSShadow new];
    emboss.shadowOffset = NSMakeSize(0, -1); emboss.shadowBlurRadius = 0; emboss.shadowColor = [NSColor colorWithWhite:1 alpha:0.33];
    if (![t.font.fontName isEqualToString:@"LucidaGrande"]) t.font = bb_font();
    t.textColor = active ? NSColor.blackColor : [NSColor colorWithWhite:0 alpha:0.54];
    t.shadow = emboss;
}

// SL's status bar runs under the sidebar too: the sidebar's rows and scroller stop above it
static CGFloat bb_bottom_bar(NSWindow *w) {
    for (NSView *v in w.contentView.subviews)
        if ([NSStringFromClass(v.class) isEqualToString:@"TStatusBar"] && !v.hiddenOrHasHiddenAncestor && NSMinY([v convertRect:v.bounds toView:nil]) < 1) return NSHeight(v.frame);
    return 0;
}
static char kAppKitInsetsKey;
static NSScrollView *bb_sidebar_scroll(NSView *v) {
    if ([NSStringFromClass(v.class) isEqualToString:@"TSidebarScrollView"]) return (NSScrollView *)v;
    for (NSView *s in v.subviews) { NSScrollView *f = bb_sidebar_scroll(s); if (f) return f; }
    return nil;
}
static void bb_sidebar_inset(NSWindow *w) {
    NSScrollView *sv = bb_ours(w) ? bb_sidebar_scroll(w.contentView) : nil;
    NSValue *v = sv ? objc_getAssociatedObject(sv, &kAppKitInsetsKey) : nil;
    if (sv) [sv setContentInsets:v ? v.edgeInsetsValue : sv.contentInsets];
}

// ---- icon view: SL's icon-size slider on the status bar (small NSSlider on the textured bar; VM pixels per window state) ----

static const CGFloat kSliderTrack = 78, kSliderKnob = 11, kSliderArt = 12, kSliderTop = 7, kSliderRight = 24;

@interface TPSStatusSliderCell : NSSliderCell @end
@implementation TPSStatusSliderCell
// the track: 78 wide ending 24 from the bar's right edge, its art 7 under the bar's top (kept inside the control)
- (NSRect)tps_track {
    NSView *c = self.controlView, *bar = c;
    while (bar && ![NSStringFromClass(bar.class) isEqualToString:@"TStatusBar"]) bar = bar.superview;
    NSRect b = c.bounds;
    CGFloat right = NSMaxX(b) - 3, top = floor((NSHeight(b) - kSliderArt) / 2);
    if (bar) {
        NSPoint p = [c convertPoint:NSMakePoint(NSWidth(bar.bounds) - kSliderRight, bar.isFlipped ? kSliderTop : NSHeight(bar.bounds) - kSliderTop) fromView:bar];
        right = MIN(NSMaxX(b), MAX(kSliderTrack, p.x));
        top = MIN(MAX(0, c.isFlipped ? p.y : NSHeight(b) - p.y), NSHeight(b) - kSliderArt);
    }
    return NSMakeRect(right - kSliderTrack, c.isFlipped ? top : NSHeight(b) - top - kSliderArt, kSliderTrack, kSliderArt);
}
- (CGFloat)knobThickness { return kSliderKnob; }
- (NSRect)barRectFlipped:(BOOL)f { return [self tps_track]; }
- (NSRect)knobRectFlipped:(BOOL)f {
    NSRect t = [self tps_track];
    double range = self.maxValue - self.minValue, q = range > 0 ? (self.doubleValue - self.minValue) / range : 0;
    return NSMakeRect(round(NSMinX(t) + q * (NSWidth(t) - kSliderKnob)), NSMinY(t), kSliderKnob, kSliderArt);
}
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    NSString *st = bb_active(v.window) ? @"active" : @"inactive";
    NSRect t = [self tps_track], k = [self knobRectFlipped:v.isFlipped];
    NSDictionary *nn = @{NSImageHintInterpolation: @(NSImageInterpolationNone)};
    void (^piece)(NSString *, NSRect) = ^(NSString *n, NSRect r) {
        [[TPSCarousel pixelArt:[NSString stringWithFormat:@"statusslider-%@-%@", st, n]] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nn];
    };
    piece(@"fill", NSInsetRect(t, 6, 0));
    piece(@"left", NSMakeRect(NSMinX(t), NSMinY(t), 6, kSliderArt));
    piece(@"right", NSMakeRect(NSMaxX(t) - 6, NSMinY(t), 6, kSliderArt));
    piece(@"knob", k);
}
@end

// SL's drawing on Finder's own cell class (TNotifyingSliderCell posts the will/did-change notifications that put the icon
// view into its live-resize mode while the knob's dragged): a runtime subclass of whatever cell Finder made
static Class bb_slider_class(Class base) {
    if ([base instancesRespondToSelector:@selector(tps_track)]) return base;
    NSString *name = [@"TPSStatusSlider_" stringByAppendingString:NSStringFromClass(base)];
    Class c = NSClassFromString(name);
    if (c) return c;
    c = objc_allocateClassPair(base, name.UTF8String, 0);
    for (NSString *sel in @[@"tps_track", @"knobThickness", @"barRectFlipped:", @"knobRectFlipped:", @"drawWithFrame:inView:"]) {
        Method m = class_getInstanceMethod(TPSStatusSliderCell.class, NSSelectorFromString(sel));
        class_addMethod(c, method_getName(m), method_getImplementation(m), method_getTypeEncoding(m));
    }
    objc_registerClassPair(c);
    return c;
}

// Finder's own slider keeps its target/action and value; only its cell is SL's (a custom cell = AppKit's cell drawing path),
// and it sits where SL's does once Finder's stack has laid it out (its 78-pt track 3 in from its right edge). SL shows it only
// on the bottom bar: hidden while the toolbar is (the status bar's then under the title)
static void bb_status_slider(NSView *v, NSView *bar, id controller, BOOL top) {
    if ([v isKindOfClass:NSSlider.class]) {
        NSSlider *sl = (NSSlider *)v; NSSliderCell *o = sl.cell;
        BOOL show = !top && [bb_kv(controller, @"showIconSizeSlider") boolValue];
        if (sl.hidden == show) sl.hidden = !show;
        if (![o respondsToSelector:@selector(tps_track)]) {
            NSSliderCell *n = [bb_slider_class(o.class) new];
            n.controlSize = o.controlSize; n.sliderType = o.sliderType; n.minValue = o.minValue; n.maxValue = o.maxValue; n.doubleValue = o.doubleValue;
            n.altIncrementValue = o.altIncrementValue; n.continuous = o.isContinuous; n.enabled = o.isEnabled; n.tag = o.tag;
            n.target = o.target; n.action = o.action;
            sl.cell = n;
        }
        if (sl.hiddenOrHasHiddenAncestor || !sl.superview) return;
        NSRect f = sl.frame;
        CGFloat want = [sl.superview convertPoint:NSMakePoint(NSWidth(bar.bounds) - kSliderRight + 3, 0) fromView:bar].x;
        if (fabs(NSMaxX(f) - want) > 0.25 && NSWidth(f) >= kSliderTrack + 3) { f.origin.x = want - NSWidth(f); sl.frame = f; }
        return;
    }
    for (NSView *s in v.subviews) bb_status_slider(s, bar, controller, top);
}

@interface TPS_TStatusBarController : NSViewController @end
@implementation TPS_TStatusBarController
- (void)viewDidLayout {
    ZKOrig(void);
    NSWindow *w = self.view.window;
    if (!bb_ours(w)) return;
    NSView *fx = bb_kv(self, @"visualEffectView"), *sep = bb_kv(self, @"topSeparatorView");
    if (sep && !sep.hidden) sep.hidden = YES;
    BOOL top = w.toolbar && !w.toolbar.isVisible;                   // toolbar hidden: SL puts it under the title, flat
    TPSBarBackground *bg = bb_background(fx ?: self.view, top ? @"statusbartop" : @"statusbar");
    if (![bg.art isEqualToString:top ? @"statusbartop" : @"statusbar"]) { bg.art = top ? @"statusbartop" : @"statusbar"; bg.needsDisplay = YES; }
    NSTextField *text = bb_kv(bb_kv(self, @"statusTextFldController"), @"view");
    if ([text isKindOfClass:NSTextField.class]) {
        bb_status_text(text);
        [[NSNotificationCenter defaultCenter] removeObserver:self name:@"TPSBarStateChanged" object:nil];
        __weak NSTextField *wt = text;
        [[NSNotificationCenter defaultCenter] addObserverForName:@"TPSBarStateChanged" object:bg queue:nil usingBlock:^(NSNotification *n) { bb_status_text(wt); }];
        for (NSView *v in text.superview.subviews)            // Sequoia's read-only pencil: not part of SL's bar
            if ([NSStringFromClass(v.class) isEqualToString:@"TImageView"] && v.alphaValue > 0) v.alphaValue = 0;
    }
    NSLayoutConstraint *h = bb_kv(self, @"statusBarHeightConstraint");
    CGFloat want = top ? kStatusBarTopHeight : kStatusBarHeight;
    if (h && h.constant != want) h.constant = want;
    bb_sidebar_inset(w);
    bb_status_slider(self.view, self.view, self, top);
    growbox_refresh(w);
    if (!objc_getAssociatedObject(w, &kDumpedKey)) {
        objc_setAssociatedObject(w, &kDumpedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak NSWindow *ww = w;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ if (ww) tps_dump_window(ww); });
    }
}
@end

// ---- path bar ----

@interface TPS_TPathBarController : NSViewController @end
@implementation TPS_TPathBarController
+ (double)defaultPathBarHeight { return kPathBarHeight; }
- (void)viewDidLayout {
    ZKOrig(void);
    if (!bb_ours(self.view.window)) return;
    NSView *pc = bb_kv(self, @"pathControl");
    for (NSView *v in self.view.subviews)
        if (v != pc && ![v isKindOfClass:TPSBarBackground.class] && ([v isKindOfClass:NSVisualEffectView.class] || [v isKindOfClass:NSBox.class]
            || [NSStringFromClass(v.class) containsString:@"Separator"]) && !v.hidden) v.hidden = YES;
    bb_background(self.view, @"pathbar");
    [pc setNeedsDisplay:YES];
    growbox_refresh(self.view.window);
}
@end

static BOOL bb_path_cell(NSPathCell *c, NSView *v) { return [v isKindOfClass:NSPathControl.class] && bb_ours(v.window); }

// SL's layout: [icon 16][5][name][6][▸ 5][6]…, starting 12 pt in; middle names share what room is left, equally
typedef struct { CGFloat icon, text, textW, sep; BOOL cut; } BBItem;
static NSArray<NSPathComponentCell *> *bb_cells(NSPathCell *c) { return c.pathComponentCells ?: @[]; }
static void bb_layout(NSPathCell *c, NSRect f, NSView *v, BBItem *out, NSUInteger n) {
    NSView *bar = v.superview ?: v;
    CGFloat x = NSMinX(f) + MAX(0, 12 - [v convertPoint:NSZeroPoint toView:bar].x);      // 12 pt from the bar's edge
    NSDictionary *at = @{NSFontAttributeName: bb_font()};
    NSArray *cells = bb_cells(c);
    CGFloat nat[n], total = 0;
    for (NSUInteger i = 0; i < n; i++) {
        nat[i] = ceil([((NSPathComponentCell *)cells[i]).title sizeWithAttributes:at].width);
        total += 16 + 5 + nat[i] + (i + 1 < n ? 6 + 5 + 6 : 0);
    }
    CGFloat room = NSMaxX(f) - 8 - x, cap = CGFLOAT_MAX;
    if (total > room && n > 2) {          // water-fill the middle names down to a common cap
        CGFloat fixed = total;
        for (NSUInteger i = 1; i + 1 < n; i++) fixed -= nat[i];
        CGFloat avail = MAX(0, room - fixed);
        NSUInteger m = n - 2;
        CGFloat sorted[m];
        for (NSUInteger i = 0; i < m; i++) sorted[i] = nat[i + 1];
        for (NSUInteger i = 0; i < m; i++) for (NSUInteger j = i + 1; j < m; j++) if (sorted[j] < sorted[i]) { CGFloat t = sorted[i]; sorted[i] = sorted[j]; sorted[j] = t; }
        CGFloat used = 0;
        cap = 0;
        for (NSUInteger i = 0; i < m; i++) {
            CGFloat c2 = (avail - used) / (m - i);
            if (sorted[i] > c2) { cap = floor(c2); break; }
            used += sorted[i]; cap = sorted[i];
        }
    }
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat w = (i > 0 && i + 1 < n) ? MIN(nat[i], cap) : nat[i];
        out[i].icon = x; out[i].text = x + 16 + 5; out[i].textW = MAX(0, w); out[i].cut = w < nat[i];
        out[i].sep = out[i].text + out[i].textW + 6;
        x = out[i].sep + 5 + 6;
    }
}

@interface TPS_NSPathCell : NSPathCell @end
@implementation TPS_NSPathCell
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!bb_path_cell(self, v)) return ZKOrig(void, f, v);
    NSArray *cells = bb_cells(self);
    NSUInteger n = cells.count;
    if (!n) return;
    BBItem it[n];
    bb_layout(self, f, v, it, n);
    NSView *bar = v.superview ?: v;
    CGFloat top = NSMinY([v convertRect:bar.bounds fromView:bar]);          // the bar's line row, in the control's (flipped) space
    if (!v.isFlipped) top = NSMaxY([v convertRect:bar.bounds fromView:bar]);
    CGFloat iconY = v.isFlipped ? top + 4 : top - 4 - 16, capTop = v.isFlipped ? top + 7 : top - 7;
    NSFont *font = bb_font();
    NSColor *tint = bb_active(v.window) ? [NSColor colorWithSRGBRed:0xde / 255.0 green:0xe4 / 255.0 blue:0xea / 255.0 alpha:1] : [NSColor colorWithWhite:237 / 255.0 alpha:1];
    NSDictionary *at = @{NSFontAttributeName: font, NSForegroundColorAttributeName: NSColor.blackColor};
    NSDictionary *hints = @{NSImageHintInterpolation: @(NSImageInterpolationHigh)};
    for (NSUInteger i = 0; i < n; i++) {
        NSPathComponentCell *pc = cells[i];
        [pc.image drawInRect:NSMakeRect(it[i].icon, iconY, 16, 16) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:hints];
        CGFloat base = v.isFlipped ? capTop + font.capHeight : capTop - font.capHeight;
        NSRect tr = NSMakeRect(it[i].text, v.isFlipped ? base - font.ascender : base + font.descender, it[i].textW, font.ascender - font.descender);
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(tr);
        [pc.title drawWithRect:NSMakeRect(NSMinX(tr), NSMinY(tr), it[i].textW + 200, NSHeight(tr)) options:NSStringDrawingUsesLineFragmentOrigin attributes:at context:nil];
        [NSGraphicsContext restoreGraphicsState];
        if (it[i].cut) {      // SL fades a shortened name out over its last 10 pt
            NSGradient *g = [[NSGradient alloc] initWithStartingColor:[tint colorWithAlphaComponent:0] endingColor:tint];
            [g drawInRect:NSMakeRect(NSMaxX(tr) - 10, NSMinY(tr), 10, NSHeight(tr)) angle:0];
        }
        if (i + 1 < n) [[TPSCarousel pixelArt:@"pathbar-separator"] drawInRect:NSMakeRect(it[i].sep, v.isFlipped ? capTop + 2 : capTop - 2 - 6, 5, 6) fromRect:NSZeroRect
                                                                      operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
    }
}
- (void)drawInteriorWithFrame:(NSRect)f inView:(NSView *)v { if (!bb_path_cell(self, v)) ZKOrig(void, f, v); }
- (NSPathComponentCell *)pathComponentCellAtPoint:(NSPoint)p withFrame:(NSRect)f inView:(NSView *)v {
    if (!bb_path_cell(self, v)) return ZKOrig(NSPathComponentCell *, p, f, v);
    NSArray *cells = bb_cells(self);
    NSUInteger n = cells.count;
    if (!n) return nil;
    BBItem it[n];
    bb_layout(self, f, v, it, n);
    for (NSUInteger i = 0; i < n; i++) if (p.x >= it[i].icon - 3 && p.x < it[i].sep + 3) return cells[i];
    return nil;
}
- (NSRect)rectOfPathComponentCell:(NSPathComponentCell *)c withFrame:(NSRect)f inView:(NSView *)v {
    if (!bb_path_cell(self, v)) return ZKOrig(NSRect, c, f, v);
    NSArray *cells = bb_cells(self);
    NSUInteger n = cells.count, i = [cells indexOfObjectIdenticalTo:c];
    if (i == NSNotFound) return NSZeroRect;
    BBItem it[n];
    bb_layout(self, f, v, it, n);
    return NSMakeRect(it[i].icon, NSMinY(f), it[i].text + it[i].textW - it[i].icon, NSHeight(f));
}
@end

@interface TPS_NSPathControl : NSPathControl @end
@implementation TPS_NSPathControl
- (BOOL)wantsUpdateLayer { return bb_ours(self.window) ? NO : ZKOrig(BOOL); }
@end

@interface TPS_TBrowserContentViewController : NSViewController @end
@implementation TPS_TBrowserContentViewController
- (NSLayoutConstraint *)makeStatusBarLeadingConstraint {       // SL: the status bar spans the window, sidebar included
    NSLayoutConstraint *c = ZKOrig(NSLayoutConstraint *);
    return [c.firstAnchor isKindOfClass:NSLayoutXAxisAnchor.class] ? [(NSLayoutXAxisAnchor *)c.firstAnchor constraintEqualToAnchor:self.view.leadingAnchor] : c;
}
@end

@interface TPS_TSidebarScrollView_bars : NSScrollView @end
@implementation TPS_TSidebarScrollView_bars
- (void)setContentInsets:(NSEdgeInsets)i {
    if (!bb_ours(self.window)) return ZKOrig(void, i);
    objc_setAssociatedObject(self, &kAppKitInsetsKey, [NSValue valueWithEdgeInsets:i], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CGFloat b = bb_bottom_bar(self.window);
    i.bottom += b;
    ZKOrig(void, i);
}
@end

// the path bar's banner at SL's 23 pt, the height Finder lays the files out for
@interface TPS_NSBannerView : NSView @end
@implementation TPS_NSBannerView
- (NSSize)intrinsicContentSize {
    NSSize s = ZKOrig(NSSize);
    if (bb_ours(self.window) && [NSStringFromClass(self.nextResponder.class) containsString:@"TPathBarController"]) s.height = kPathBarHeight;
    return s;
}
@end

// SL: with the toolbar showing the status bar can't be hidden (its menu item is off); with the toolbar hidden it can,
// and bringing the toolbar back brings the status bar with it
static BOOL bb_call_bool(id o, const char *sel) { SEL s = sel_registerName(sel); return [o respondsToSelector:s] && ((BOOL (*)(id, SEL))objc_msgSend)(o, s); }
static BOOL bb_status_logic(void) {
    Class wc = objc_getClass("TBrowserWindowController"), bw = objc_getClass("TBrowserWindow");
    SEL vs = sel_registerName("validateToggleStatusBar:"), ts = @selector(toggleToolbarShown:), cs = sel_registerName("cmdToggleStatusBar:");
    Method vm = wc ? class_getInstanceMethod(wc, vs) : NULL, tm = bw ? class_getInstanceMethod(bw, ts) : NULL;
    if (!vm || !tm || vm == class_getInstanceMethod(class_getSuperclass(wc), vs) || tm == class_getInstanceMethod(class_getSuperclass(bw), ts)) return NO;   // Finder's own, never NSWindow's
    IMP vo = method_getImplementation(vm), to = method_getImplementation(tm);
    method_setImplementation(vm, imp_implementationWithBlock(^BOOL(id me, id item) {
        NSWindow *w = [me window];
        return ((BOOL (*)(id, SEL, id))vo)(me, vs, item) && !(bb_ours(w) && w.toolbar.isVisible && bb_call_bool(me, "isStatusBarVisible"));
    }));
    method_setImplementation(tm, imp_implementationWithBlock(^(NSWindow *me, id sender) {
        ((void (*)(id, SEL, id))to)(me, ts, sender);
        id c = me.windowController;
        if (bb_ours(me) && me.toolbar.isVisible && [c respondsToSelector:cs] && !bb_call_bool(c, "isStatusBarVisible")) ((void (*)(id, SEL, id))objc_msgSend)(c, cs, nil);
    }));
    return YES;
}

void bottombar_install(void) {
    BOOL s = objc_getClass("TStatusBarController") && ZKSwizzle(TPS_TStatusBarController, TStatusBarController);
    BOOL p = objc_getClass("TPathBarController") && ZKSwizzle(TPS_TPathBarController, TPathBarController);
    BOOL c = ZKSwizzle(TPS_NSPathCell, NSPathCell) && ZKSwizzle(TPS_NSPathControl, NSPathControl);
    BOOL l = objc_getClass("TBrowserContentViewController") && ZKSwizzle(TPS_TBrowserContentViewController, TBrowserContentViewController);
    BOOL i = objc_getClass("TSidebarScrollView") && ZKSwizzle(TPS_TSidebarScrollView_bars, TSidebarScrollView);
    BOOL b = objc_getClass("NSBannerView") && ZKSwizzle(TPS_NSBannerView, NSBannerView);
    BOOL t = bb_status_logic();
    FILE *log = fopen("/tmp/tenpointsix-debug.log", "a");
    if (log) { fprintf(log, "%ld install: bottombar TStatusBarController %s TPathBarController %s NSPathCell %s statusbar-leading %s sidebar-inset %s banner %s statusbar-with-toolbar %s\n", (long)time(NULL), s ? "OK" : "FAILED", p ? "OK" : "FAILED", c ? "OK" : "FAILED",
                       l ? "OK" : "FAILED", i ? "OK" : "FAILED", b ? "OK" : "FAILED", t ? "OK" : "FAILED"); fclose(log); }
}
