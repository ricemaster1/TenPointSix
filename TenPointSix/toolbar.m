#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "TenPointSix-Swift.h"
#import "ZKSwizzle.h"
#import "titlebar.h"
#import "tpsfinder.h"
#import <stdio.h>
#import <time.h>

static void tl_log(NSString *s) {
    FILE *f = fopen("/tmp/tenpointsix-debug.log", "a");
    if (!f) return;
    fprintf(f, "%ld %s\n", (long)time(NULL), s.UTF8String ?: "(null)");
    fclose(f);
}
static BOOL tl_is(id o, const char *cls) { Class c = objc_getClass(cls); return c && [o isKindOfClass:c]; }
static BOOL tl_active(NSWindow *w) { return NSApp.isActive && (w.isMainWindow || w.isKeyWindow); }

static NSImage *tl_px(NSString *n) { return [TPSCarousel pixelArt:n]; }
static void tl_slice(NSString *n, NSRect r) {
    [tl_px(n) drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
static NSString *tl_art(BOOL active, NSString *part) {
    NSString *n = [NSString stringWithFormat:@"tb-%@-%@", active ? @"active" : @"inactive", part];
    return tl_px(n) ? n : [@"tb-active-" stringByAppendingString:part];
}
static void tl_bezel(NSRect r, BOOL capL, BOOL capR, NSString *state, BOOL active, NSString *sep) {
    tl_slice(tl_art(active, [state stringByAppendingString:@"-fill"]), r);
    if (capL) tl_slice(tl_art(active, [state stringByAppendingString:@"-left"]), NSMakeRect(NSMinX(r), NSMinY(r), 5, 23));
    if (capR) tl_slice(tl_art(active, [state stringByAppendingString:@"-right"]), NSMakeRect(NSMaxX(r) - 5, NSMinY(r), 5, 23));
    if (sep) tl_slice(tl_art(active, sep), NSMakeRect(NSMinX(r), NSMinY(r), 1, 23));
}
static NSImage *tl_glyph_image(NSString *name) {
    static NSMutableDictionary *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    if (!cache[name]) {
        NSImage *img = [TPSCarousel vector:[@"glyph-" stringByAppendingString:name]];
        if (img) cache[name] = img;
    }
    return cache[name];
}
static NSImage *tl_tinted(NSImage *mask, void (^fill)(NSRect)) {
    NSSize sz = mask.size;
    return [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect r) {
        [mask drawInRect:r]; fill(r);
        return YES;
    }];
}
static void tl_glyph(NSString *name, NSRect r, NSString *style, BOOL flipped) {
    NSImage *m = tl_glyph_image(name);
    if (!m) return;
    NSSize sz = m.size;
    NSRect g = NSMakeRect(round(NSMidX(r) - sz.width / 2), round(NSMidY(r) - sz.height / 2), sz.width, sz.height);
    BOOL on = [style isEqualToString:@"on"], off = [style isEqualToString:@"disabled"];
    NSImage *shade = tl_tinted(m, ^(NSRect q) { [(on ? [NSColor colorWithWhite:0 alpha:0.5] : [NSColor colorWithWhite:1 alpha:0.4]) set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); });
    NSImage *ink = tl_tinted(m, ^(NSRect q) {
        if (on) { [NSColor.whiteColor set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); }
        else if (off) { [[NSColor colorWithWhite:146 / 255.0 alpha:1] set]; NSRectFillUsingOperation(q, NSCompositingOperationSourceIn); }
        else {
            [NSGraphicsContext.currentContext saveGraphicsState];
            NSGraphicsContext.currentContext.compositingOperation = NSCompositingOperationSourceIn;
            [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithWhite:0 alpha:1] endingColor:[NSColor colorWithWhite:75 / 255.0 alpha:1]] drawInRect:q angle:-90];
            [NSGraphicsContext.currentContext restoreGraphicsState];
        }
    });
    [shade drawInRect:NSOffsetRect(g, 0, flipped ? 1 : -1) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    [ink drawInRect:g fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}

@interface TPSToolbarArtButton : NSButton
@property (copy) NSString *art;
@property (weak) NSToolbarItem *menuItem;
@property (strong) NSPopUpButton *popup;
@property BOOL pressed;
@end
@implementation TPSToolbarArtButton
- (NSSize)intrinsicContentSize { return NSMakeSize(40, 23); }
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return NO; }
- (void)viewDidMoveToWindow {
    for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window)
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:n object:self.window];
}
- (void)refresh { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    NSRect f = NSMakeRect(floor((NSWidth(self.bounds) - 40) / 2), floor((NSHeight(self.bounds) - 23) / 2), 40, 23);
    tl_bezel(f, YES, YES, self.pressed ? @"pressed" : @"normal", tl_active(self.window), nil);
    NSString *style = self.isEnabled ? @"normal" : @"disabled";
    if ([self.art isEqualToString:@"gear"]) {
        tl_glyph(@"gear", NSMakeRect(NSMinX(f) + 6, NSMinY(f), 17, 22), style, YES);
        tl_glyph(@"menuarrow", NSMakeRect(NSMinX(f) + 24, NSMinY(f), 10, 22), style, YES);
    } else tl_glyph(self.art, NSMakeRect(NSMinX(f), NSMinY(f), 40, 22), style, YES);
}
- (void)mouseDown:(NSEvent *)e {
    if (!self.isEnabled) return;
    self.pressed = YES; [self display];
    if (self.popup) {
        [self.popup.cell performClickWithFrame:self.bounds inView:self];
    } else if ([self.menuItem respondsToSelector:@selector(menu)] && [(id)self.menuItem menu]) {
        [[(id)self.menuItem menu] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, NSHeight(self.bounds) + 2) inView:self];
    } else {
        BOOL inside = YES;
        for (NSEvent *ev = e; ev.type != NSEventTypeLeftMouseUp; ) {
            ev = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
            inside = NSPointInRect([self convertPoint:ev.locationInWindow fromView:nil], self.bounds);
            if (inside != self.pressed) { self.pressed = inside; [self display]; }
            if (ev.type == NSEventTypeLeftMouseUp) break;
        }
        self.pressed = NO; [self display];
        if (inside) [self sendAction:self.action to:self.target];
        return;
    }
    self.pressed = NO; [self display];
}
@end

static NSArray<NSView *> *tl_segments(NSView *control) {
    NSMutableArray *a = [NSMutableArray array];
    for (NSView *v in control.subviews) if (tl_is(v, "NSSegmentItemView")) [a addObject:v];
    [a sortUsingComparator:^NSComparisonResult(NSView *x, NSView *y) { return [@(NSMinX(x.frame)) compare:@(NSMinX(y.frame))]; }];
    return a;
}
static BOOL tl_bool(id o, NSString *k) { @try { return [[o valueForKey:k] boolValue]; } @catch (__unused NSException *e) { return NO; } }
static NSView *tl_toolbar_view(NSView *v) { for (; v; v = v.superview) if (tl_is(v, "NSToolbarView")) return v; return nil; }
static BOOL tl_seg_ours(NSView *bezel) {
    return [tb_kind(bezel.window) isEqualToString:@"unified"] && tl_toolbar_view(bezel) && tl_is(bezel.superview, "NSSegmentItemView");
}

@interface TPS_NSSegmentItemBezelView : NSView @end
@implementation TPS_NSSegmentItemBezelView
- (BOOL)wantsUpdateLayer { return tl_seg_ours(self) ? NO : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (self.window && [tb_kind(self.window) isEqualToString:@"unified"])
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tps_refresh) name:n object:self.window];
}
- (void)tps_refresh { self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    if (!tl_seg_ours(self)) return ZKOrig(void, r);
    NSView *item = self.superview, *control = item.superview;
    NSArray *segs = tl_segments(control);
    NSUInteger i = [segs indexOfObjectIdenticalTo:item], n = segs.count;
    if (i == NSNotFound) return;
    for (NSView *v in item.subviews) if (tl_is(v, "NSSegmentItemImageView") && v.alphaValue > 0) v.alphaValue = 0;
    BOOL sel = tl_bool(item, @"selected"), hi = tl_bool(item, @"highlighted"), en = tl_bool(item, @"enabled");
    BOOL prevSel = i > 0 && tl_bool(segs[i - 1], @"selected");
    NSString *state = hi ? @"pressed" : sel ? @"on" : @"normal";
    NSString *sep = i == 0 ? nil : sel ? @"sep-onright" : prevSel ? @"sep-onleft" : @"sep";
    CGFloat top = floor((NSHeight(self.bounds) - 23) / 2);
    NSRect art = NSMakeRect(0, self.isFlipped ? top : NSHeight(self.bounds) - top - 23, NSWidth(self.bounds), 23);
    tl_bezel(art, i == 0, i == n - 1, state, tl_active(self.window), sep);
    NSArray *names = n == 2 ? @[@"back", @"forward"] : n == 4 ? @[@"icon", @"list", @"column", @"coverflow"] : nil;
    NSRect gr = NSMakeRect(NSMinX(art) + (i == 0 ? 1 : 0), self.isFlipped ? NSMinY(art) : NSMinY(art) + 1, NSWidth(art), 22);
    if (names) tl_glyph(names[i], gr, !en ? @"disabled" : sel ? @"on" : @"normal", self.isFlipped);
}
@end

static const CGFloat kSearchTextX = 21.5, kSearchTextY = 4;
static BOOL tl_search_ours(NSView *v) { return [v isKindOfClass:NSSearchField.class] && [tb_kind(v.window) isEqualToString:@"unified"] && tl_toolbar_view(v); }
static BOOL tl_editing(NSControl *c) { id fr = c.window.firstResponder; return [fr isKindOfClass:NSText.class] && [(NSText *)fr delegate] == (id)c; }
static char kSearchStyledKey;
static void tl_search_setup(NSSearchField *f) {
    if (objc_getAssociatedObject(f, &kSearchStyledKey) || !tl_search_ours(f)) return;
    objc_setAssociatedObject(f, &kSearchStyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSSearchFieldCell *c = f.cell;
    f.focusRingType = NSFocusRingTypeNone;
    f.placeholderString = @"";
    c.searchButtonCell.image = [[NSImage alloc] initWithSize:NSMakeSize(16, 16)];
    c.searchButtonCell.alternateImage = c.searchButtonCell.image;
    NSImage *x = tl_px(@"search-cancel");
    if (x) { c.cancelButtonCell.image = x; c.cancelButtonCell.alternateImage = x; }
    f.font = [NSFont fontWithName:@"LucidaGrande" size:12];
}

@interface TPS_NSSearchField_tl : NSSearchField @end
@implementation TPS_NSSearchField_tl
- (BOOL)wantsUpdateLayer { return tl_search_ours(self) ? NO : ZKOrig(BOOL); }
- (void)viewDidMoveToWindow {
    ZKOrig(void);
    tl_search_setup(self);
    for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification, NSWindowDidUpdateNotification])
        [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
    if (tl_search_ours(self))
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(tps_refresh) name:n object:self.window];
}
- (void)tps_refresh { self.needsDisplay = YES; }
- (BOOL)becomeFirstResponder { BOOL ok = ZKOrig(BOOL); if (tl_search_ours(self)) self.needsDisplay = YES; return ok; }
- (void)textDidEndEditing:(NSNotification *)n { ZKOrig(void, n); if (tl_search_ours(self)) self.needsDisplay = YES; }
@end

@interface TPS_NSSearchFieldCell_tl : NSSearchFieldCell @end
@implementation TPS_NSSearchFieldCell_tl
- (void)drawWithFrame:(NSRect)f inView:(NSView *)v {
    if (!tl_search_ours(v)) return ZKOrig(void, f, v);
    tl_search_setup((NSSearchField *)v);
    if (self.placeholderString.length || self.placeholderAttributedString.length) { self.placeholderString = @""; self.placeholderAttributedString = nil; }
    NSString *tag = tl_editing((NSControl *)v) && NSApp.isActive && v.window.isKeyWindow ? @"focus" : tl_active(v.window) ? @"active" : @"inactive";
    NSRect art = NSMakeRect(NSMinX(f), NSMinY(f) + floor((NSHeight(f) - 25) / 2), NSWidth(f), 25);
    tl_slice([NSString stringWithFormat:@"search-%@-fill", tag], NSInsetRect(art, 10, 0));
    tl_slice([NSString stringWithFormat:@"search-%@-left", tag], NSMakeRect(NSMinX(art), NSMinY(art), 26, 25));
    tl_slice([NSString stringWithFormat:@"search-%@-right", tag], NSMakeRect(NSMaxX(art) - 10, NSMinY(art), 10, 25));
    [self drawInteriorWithFrame:f inView:v];
}
- (NSRect)searchTextRectForBounds:(NSRect)b {
    if (!tl_search_ours(self.controlView)) return ZKOrig(NSRect, b);
    return NSMakeRect(NSMinX(b) + kSearchTextX, NSMinY(b) + kSearchTextY, NSWidth(b) - kSearchTextX - 22, 17);
}
- (NSRect)cancelButtonRectForBounds:(NSRect)b {
    if (!tl_search_ours(self.controlView)) return ZKOrig(NSRect, b);
    return NSMakeRect(NSMaxX(b) - 21, NSMinY(b) + 4, 16, 16);
}
@end

@interface TPS_SGTSearchFieldCell : NSSearchFieldCell @end
@implementation TPS_SGTSearchFieldCell
- (NSString *)placeholderString { return tl_search_ours(self.controlView) ? @"" : ZKOrig(NSString *); }
- (NSAttributedString *)placeholderAttributedString { return tl_search_ours(self.controlView) ? nil : ZKOrig(NSAttributedString *); }
@end

static const CGFloat kSearchArt = 256;
static char kSegTriesKey, kSearchWidthKey;
static void tl_seg_widths(NSSegmentedControl *s, NSArray<NSNumber *> *want) {
    NSArray<NSView *> *segs = tl_segments(s);
    if (s.segmentCount != (NSInteger)want.count || segs.count != want.count) return;
    if (s.segmentDistribution != NSSegmentDistributionFit) s.segmentDistribution = NSSegmentDistributionFit;
    NSInteger tries = [objc_getAssociatedObject(s, &kSegTriesKey) integerValue];
    if (tries >= 4) return;
    BOOL changed = NO;
    for (NSInteger i = 0; i < s.segmentCount; i++) {
        CGFloat have = NSWidth(segs[i].frame), d = want[i].doubleValue - have, cur = [s widthForSegment:i];
        if (have <= 0 || d == 0) continue;
        [s setWidth:(cur > 0 ? cur : have - 5) + d forSegment:i]; changed = YES;
    }
    if (!changed) return;
    objc_setAssociatedObject(s, &kSegTriesKey, @(tries + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [s invalidateIntrinsicContentSize]; [s.superview invalidateIntrinsicContentSize];
}
static CGFloat tl_top(NSView *tv, NSView *c) {
    NSRect cf = [c convertRect:c.bounds toView:tv];
    return tv.isFlipped ? NSMinY(cf) : NSHeight(tv.bounds) - NSMaxY(cf);
}
static void tl_move(NSView *tv, NSView *viewer, NSView *c, CGFloat x, CGFloat top) {
    NSRect vf = viewer.frame;
    vf.origin.x += x - NSMinX([c convertRect:c.bounds toView:tv]);
    CGFloat t = tl_top(tv, c);
    vf.origin.y += tv.isFlipped ? top - t : t - top;
    if (!NSEqualRects(vf, viewer.frame)) viewer.frame = vf;
}
static CGFloat tl_extent(NSView *tv, NSView *c) {
    NSRect cf = [c convertRect:c.bounds toView:tv];
    __block CGFloat right = -1; __block void (^walk)(NSView *) = nil;
    void (^w)(NSView *) = ^(NSView *v) { if (tl_is(v, "NSSegmentItemView")) right = MAX(right, NSMaxX([v convertRect:v.bounds toView:tv])); else for (NSView *s in v.subviews) walk(s); };
    walk = w; walk(c);
    return right > 0 ? right - NSMinX(cf) : NSWidth(cf);
}
static NSSearchField *tl_search_in(NSView *v) {
    if ([v isKindOfClass:NSSearchField.class]) return (NSSearchField *)v;
    for (NSView *s in v.subviews) { NSSearchField *f = tl_search_in(s); if (f) return f; }
    return nil;
}

@interface TPS_NSToolbarView_tl : NSView @end
@implementation TPS_NSToolbarView_tl
- (void)layout {
    ZKOrig(void);
    if (![tb_kind(self.window) isEqualToString:@"unified"]) return;
    NSAppearance *aqua = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
    if (![self.appearance.name isEqualToString:aqua.name]) self.appearance = aqua;
    NSArray *viewers = [self.subviews sortedArrayUsingComparator:^NSComparisonResult(NSView *a, NSView *b) { return [@(NSMinX(a.frame)) compare:@(NSMinX(b.frame))]; }];
    NSView *back = nil, *search = nil;
    for (NSView *viewer in viewers) {
        NSView *c = viewer.subviews.firstObject;
        if ([c isMemberOfClass:NSSegmentedControl.class] && ((NSSegmentedControl *)c).segmentCount == 2) { back = viewer; tl_seg_widths((NSSegmentedControl *)c, @[@26, @27]); }
        else if ([c isKindOfClass:NSSegmentedControl.class]) tl_seg_widths((NSSegmentedControl *)c, @[@28, @27, @27, @29]);
        else if (tl_is(c, "NSToolbarItemGroupPickerView")) for (NSView *s in c.subviews) if ([s isKindOfClass:NSSegmentedControl.class]) tl_seg_widths((NSSegmentedControl *)s, @[@28, @27, @27, @29]);
        if (tl_search_in(viewer)) search = viewer;
    }
    NSView *bc = back.subviews.firstObject;
    CGFloat x = bc ? NSMinX([bc convertRect:bc.bounds toView:self]) : 0;
    if (bc) { tl_move(self, back, bc, 8, 2 - floor((NSHeight(bc.frame) - 23) / 2)); x = MAX(x, 8 + tl_extent(self, bc) + 8); }
    for (NSView *viewer in viewers) {
        NSView *c = viewer.subviews.firstObject;
        if (viewer == back || viewer == search || !c) continue;
        if (tl_is(c, "_NSToolbarSpace")) { if (bc) x += 26 + 8; continue; }
        if (tl_is(c, "_NSToolbarFlexibleSpace") || NSHeight(c.frame) < 20) continue;
        CGFloat top = 2 - floor((NSHeight(c.frame) - 23) / 2);
        if (bc) { tl_move(self, viewer, c, x, top); x += tl_extent(self, c) + 8; }
        else tl_move(self, viewer, c, NSMinX([c convertRect:c.bounds toView:self]), top);
    }
    NSSearchField *f = tl_search_in(search);
    NSView *item = f.superview;
    if (f && item != search && NSWidth(item.bounds) > 0 && !objc_getAssociatedObject(item, &kSearchWidthKey)) {
        NSLayoutConstraint *c = [item.widthAnchor constraintLessThanOrEqualToConstant:kSearchArt - (NSWidth(f.frame) - NSWidth(item.bounds))];
        c.active = YES;
        objc_setAssociatedObject(item, &kSearchWidthKey, c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (f) tl_move(self, search, f, NSWidth(self.bounds) - 4 - NSWidth(f.frame), 1);
}
@end

static void tl_button(NSToolbarItem *it, NSString *art, BOOL menu) {
    if ([it.view isKindOfClass:TPSToolbarArtButton.class]) return;
    TPSToolbarArtButton *b = [[TPSToolbarArtButton alloc] initWithFrame:NSMakeRect(0, 0, 40, 23)];
    b.art = art; b.bordered = NO; b.title = @"";
    b.target = it.target; b.action = it.action;
    if (menu) { b.menuItem = it; if ([it.view isKindOfClass:NSPopUpButton.class]) b.popup = (NSPopUpButton *)it.view; }
    b.toolTip = it.toolTip;
    it.view = b;
}

static NSString *tl_ql_identifier(id controller, NSToolbar *tb) {
    static NSString *found;
    if (found) return found;
    NSArray *allowed = [controller respondsToSelector:@selector(toolbarAllowedItemIdentifiers:)] ? [controller toolbarAllowedItemIdentifiers:tb] : nil;
    SEL plain = @selector(toolbar:itemForItemIdentifier:willBeInsertedIntoToolbar:), plist = NSSelectorFromString(@"toolbar:itemForItemIdentifier:withPropertyListRepresentation:willBeInsertedIntoToolbar:");
    for (NSString *ident in allowed) {
        id item = nil;
        @try {
            if ([controller respondsToSelector:plain]) item = ((id (*)(id, SEL, id, id, BOOL))objc_msgSend)(controller, plain, tb, ident, NO);
            else if ([controller respondsToSelector:plist]) item = ((id (*)(id, SEL, id, id, id, BOOL))objc_msgSend)(controller, plist, tb, ident, nil, NO);
        } @catch (__unused NSException *e) {}
        if (tl_is(item, "TQuickLookToolbarItem")) { found = ident; break; }
    }
    tl_log([NSString stringWithFormat:@"toolbar: quick look identifier %@ (of %lu allowed)", found, (unsigned long)allowed.count]);
    return found;
}

static void tl_insert_quicklook(id controller, NSToolbar *tb) {
    for (NSToolbarItem *i in tb.items) if (tl_is(i, "TQuickLookToolbarItem")) return;
    NSString *ql = tl_ql_identifier(controller, tb);
    NSUInteger at = NSNotFound;
    for (NSUInteger k = 0; k < tb.items.count; k++) if (tl_is(tb.items[k], "TArrangementToolbarItem")) at = k;
    if (!ql || at == NSNotFound) return;
    [tb insertItemWithItemIdentifier:ql atIndex:at];
}

static void tl_style_item(NSToolbarItem *it) {
    if (tl_is(it, "TArrangementToolbarItem") || tl_is(it, "TShareToolbarItem") || tl_is(it, "TTagsToolbarItem")) {
        if ([it respondsToSelector:@selector(setHidden:)] && !it.hidden) it.hidden = YES;
    } else if (tl_is(it, "TQuickLookToolbarItem")) {
        if (!it.action) it.action = NSSelectorFromString(@"cmdQuickLookFromToolbar:");
        tl_button(it, @"eye", NO);
    } else if (tl_is(it, "TActionToolbarItem")) tl_button(it, @"gear", YES);
}

@interface TPS_TToolbarController : NSObject @end
@implementation TPS_TToolbarController
- (void)toolbarWillAddItem:(NSNotification *)n {
    ZKOrig(void, n);
    NSToolbarItem *it = n.userInfo[@"item"];
    NSToolbar *tb = n.object;
    if (![tb isKindOfClass:NSToolbar.class] || !tl_is(tb, "TToolbar")) return;
    tl_style_item(it);
    if (tl_is(it, "TArrangementToolbarItem")) {
        __weak id c = self; __weak NSToolbar *wt = tb;
        dispatch_async(dispatch_get_main_queue(), ^{ if (c && wt) tl_insert_quicklook(c, wt); });
    }
}
@end

@interface TPSToolbarPill : NSButton @end
@implementation TPSToolbarPill {
    BOOL _hover;
    NSTrackingArea *_track;
}
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return NO; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil];
    [self addTrackingArea:_track];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)r {
    NSWindow *w = self.window;
    NSString *state = self.isHighlighted ? @"pressed" : _hover ? @"rollover" : NSApp.isActive && w.isKeyWindow ? @"active" : NSApp.isActive && w.isMainWindow ? @"activenokey" : @"inactive";
    [[TPSCarousel pixelArt:[@"tl-toolbar-" stringByAppendingString:state]] drawInRect:NSMakeRect(0, 0, 20, 13) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                                                                              fraction:1 respectFlipped:YES hints:@{NSImageHintInterpolation: @(NSImageInterpolationNone)}];
}
- (void)toggle:(id)sender { [self.window toggleToolbarShown:sender]; }
- (void)refresh { self.needsDisplay = YES; }
@end

static void tl_pill(NSView *bar) {
    NSWindow *w = bar.window;
    if (![tb_kind(w) isEqualToString:@"unified"] || !w.toolbar) return;
    TPSToolbarPill *p = nil;
    for (NSView *v in bar.subviews) if ([v isKindOfClass:TPSToolbarPill.class]) p = (TPSToolbarPill *)v;
    if (!p) {
        p = [[TPSToolbarPill alloc] initWithFrame:NSMakeRect(0, 0, 20, 13)];
        p.bordered = NO; p.title = @""; p.target = p; p.action = @selector(toggle:);
        [p setButtonType:NSButtonTypeMomentaryChange];
        [bar addSubview:p];
        for (NSString *n in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification, NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification])
            [NSNotificationCenter.defaultCenter addObserver:p selector:@selector(refresh) name:n object:w];
    }
    NSRect f = NSMakeRect(NSWidth(bar.bounds) - 28, bar.isFlipped ? 6 : NSHeight(bar.bounds) - 6 - 13, 20, 13);
    if (!NSEqualRects(p.frame, f)) p.frame = f;
}
@interface TPS_NSTitlebarView_toolbar : NSView @end
@implementation TPS_NSTitlebarView_toolbar
- (void)layout { ZKOrig(void); tl_pill(self); }
@end

void toolbar_install(void) {
    BOOL c = objc_getClass("TToolbarController") && ZKSwizzle(TPS_TToolbarController, TToolbarController);
    BOOL p = objc_getClass("NSTitlebarView") && ZKSwizzle(TPS_NSTitlebarView_toolbar, NSTitlebarView);
    BOOL g = objc_getClass("NSSegmentItemBezelView") && ZKSwizzle(TPS_NSSegmentItemBezelView, NSSegmentItemBezelView);
    BOOL v = objc_getClass("NSToolbarView") && ZKSwizzle(TPS_NSToolbarView_tl, NSToolbarView);
    BOOL sf = ZKSwizzle(TPS_NSSearchField_tl, NSSearchField) && ZKSwizzle(TPS_NSSearchFieldCell_tl, NSSearchFieldCell)
        && (!objc_getClass("SGTSearchFieldCell") || ZKSwizzle(TPS_SGTSearchFieldCell, SGTSearchFieldCell));
    tl_log([NSString stringWithFormat:@"install: toolbar TToolbarController %@ NSTitlebarView(pill) %@ segments %@ toolbar-row %@ search %@", c ? @"OK" : @"FAILED", p ? @"OK" : @"FAILED",
            g ? @"OK" : @"FAILED", v ? @"OK" : @"FAILED", sf ? @"OK" : @"FAILED"]);
}
